import SwiftUI

extension BulbReasons {
    /// What VoiceOver says of a status line, if anything. Not a moment's progress, which an outcome
    /// follows ("Connecting to the bulb…", "Syncing…"; a problem being tried again, "…; trying
    /// again…", is said), nor a routine answer the controls show already ("setPilot ok", "Bulb
    /// confirmed"), nor nothing.
    static func announcement(_ status: String) -> String? {
        let text = status.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !progress(text), !routine(text) else { return nil }
        return text
    }

    /// A moment's progress, which an outcome follows: "…" at the end, and no problem named before
    /// it (": " or "; " outside “…”: a MAC's colons, or a name's, aren't one).
    static func progress(_ status: String) -> Bool {
        status.hasSuffix("…") && !namesProblem(status)
    }

    /// Whether a line joins a problem to what follows (": " or "; ", outside “…”).
    private static func namesProblem(_ status: String) -> Bool {
        let chars = Array(status)
        var depth = 0
        for (i, c) in chars.enumerated() {
            if c == "“" {
                depth += 1
            } else if c == "”" {
                depth = max(depth - 1, 0)
            } else if c == ":" || c == ";", depth == 0, i + 1 < chars.count, chars[i + 1] == " " {
                return true
            }
        }
        return false
    }

    /// A routine answer: the change went (or the state was read), as the controls show.
    static func routine(_ status: String) -> Bool {
        status.hasSuffix(" ok") || ["Synced", "Bulb confirmed", "Switched on", "Switched off",
                                    "Up to date"].contains(status)
    }
}

/// A status line's events, for VoiceOver (announcesStatus). The line is set as the result of an
/// action or an answer; each setting that's news is an event, numbered, with its line kept. Not
/// news: nothing, a moment's progress, or the same line as the last event for the same action
/// (an answer saying again what its change said, a retry's line each round). The same line for
/// the person's next action is news (the same failure again is that action's). Each event is
/// said once, by whichever view showing the line gets it first, and not by a view opened after it.
struct StatusAnnouncements {
    /// The latest event's number (0: none yet).
    private(set) var event = 0
    /// The person's actions counted so far (a change started, Sync asked for, a tap that sent
    /// nothing): the same line for a later one is news.
    private(set) var actions = 0
    /// The latest event's line, and the action it was set for.
    private var line = ""
    private var action = 0
    /// The latest event said (by any view).
    private var said = 0

    /// Counts one of the person's actions.
    mutating func countAction() { actions += 1 }

    /// For the outcome of an action begun when `actions` was `mark` (a script run, a link): if
    /// nothing was counted since, nothing went (it was refused at once), so it's counted now and
    /// its line is news even if it's the one shown. If a change went, it was counted, and its
    /// answer has said the line already.
    mutating func countIfNothingSince(_ mark: Int) {
        if actions == mark { actions += 1 }
    }

    /// The line is now `line`, set for (or after) the latest action counted. Returns whether
    /// that's an event.
    @discardableResult
    mutating func set(_ line: String) -> Bool { set(line, action: actions) }

    /// The line is now `line`, set for (or after) the person's action numbered `action`. Returns
    /// whether that's an event.
    @discardableResult
    mutating func set(_ line: String, action: Int) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !BulbReasons.progress(text) else { return false }
        guard text != self.line || action != self.action else { return false }
        self.line = text
        self.action = action
        event += 1
        return true
    }

    /// What a view that appeared at event `since` says now, if anything: the latest event,
    /// once it's newer than both that and the last one said (by this view or another), unless
    /// it's a routine answer.
    mutating func announcement(since: Int) -> String? {
        guard event > since, event > said else { return nil }
        said = event
        return BulbReasons.announcement(line)
    }
}

/// Where a status line's events come from (Model, and the watch's PhoneLink).
@MainActor protocol StatusEventSource: AnyObject {
    /// statusAnnouncements.event, observed: views say each as it comes.
    var statusEvent: Int { get }
    /// Not observed (saying an event doesn't change what's shown).
    var statusAnnouncements: StatusAnnouncements { get set }
}

extension View {
    /// Says `source`'s status events to VoiceOver as they come (otherwise a line is only read when
    /// reached), as StatusAnnouncements has it. Not one from before this view appeared, so opening
    /// a screen doesn't say an old one again; or from before event `since`, if given (for a line
    /// shown only while there's something to say, made with its event: its row's). `initial`: said
    /// as the view appears too (that line). Several views can show the same source's line (the
    /// Mac's menu bar panel and main window, the watch's screens): each event is said once.
    func announcesStatus(of source: some StatusEventSource, since: Int? = nil,
                         initial: Bool = false) -> some View {
        modifier(StatusAnnouncer(source: source, since: since, initial: initial))
    }
}

@MainActor private struct StatusAnnouncer<Source: StatusEventSource>: ViewModifier {
    let source: Source
    let since: Int?
    let initial: Bool
    /// The latest event when this view appeared: not said by it.
    @State private var appeared: Int

    init(source: Source, since: Int?, initial: Bool) {
        self.source = source
        self.since = since
        self.initial = initial
        _appeared = State(initialValue: source.statusEvent)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: source.statusEvent, initial: initial) {
                guard let text = source.statusAnnouncements.announcement(since: since ?? appeared)
                else { return }
                AccessibilityNotification.Announcement(AttributedString(text)).post()
            }
    }
}
