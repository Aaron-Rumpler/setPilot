import SwiftUI

extension BulbReasons {
    /// What VoiceOver says when a status line changes to `status`, if anything. Not a moment's
    /// progress, which an outcome follows ("Connecting to the bulb…", "Syncing…"; a problem being
    /// tried again, "…; trying again…", is said), nor a routine answer the controls show already
    /// ("setPilot ok", "Bulb confirmed"), nor nothing.
    static func announcement(_ status: String) -> String? {
        let text = status.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.hasSuffix("…"), !text.contains(";"), !text.contains(":") { return nil }
        if routine(text) { return nil }
        return text
    }

    /// A routine answer: the change went (or the state was read), as the controls show.
    static func routine(_ status: String) -> Bool {
        status.hasSuffix(" ok") || ["Synced", "Bulb confirmed", "Switched on", "Switched off", "Up to date"].contains(status)
    }
}

/// Which of a status line's changes are said (BulbReasons.announcement), and not the same text
/// twice running: a status set again to it, or back to it after a moment's progress, isn't said
/// again until something else is, a routine answer comes between, or the person starts another
/// change (the same failure again is then news: it's that change's).
struct StatusAnnouncements {
    private var said: String?

    /// A change of the person's own started.
    mutating func changeStarted() { said = nil }

    /// What to say now the line is `status`, if anything.
    mutating func next(_ status: String) -> String? {
        if BulbReasons.routine(status.trimmingCharacters(in: .whitespaces)) {
            said = nil // it went: the same problem again later is news
            return nil
        }
        guard let text = BulbReasons.announcement(status), text != said else { return nil }
        said = text
        return text
    }
}

extension View {
    /// Says a status line's changes to VoiceOver as they happen (otherwise it's only read when
    /// reached), as StatusAnnouncements has it. `busy`: whether a change of the person's own is
    /// waiting (Model.pending); each one starting makes the same text news again. `initial`: said
    /// as the view appears too (a line shown only while there's something to say). `enabled`:
    /// false while another view says the same line (nothing's said, or noted as said).
    func announcesStatus(_ status: String, busy: Bool = false, initial: Bool = false, enabled: Bool = true) -> some View {
        modifier(StatusAnnouncer(status: status, busy: busy, initial: initial, enabled: enabled))
    }
}

private struct StatusAnnouncer: ViewModifier {
    let status: String
    let busy: Bool
    let initial: Bool
    let enabled: Bool
    @State private var announcements = StatusAnnouncements()

    func body(content: Content) -> some View {
        content
            .onChange(of: busy) { _, now in if now { announcements.changeStarted() } }
            .onChange(of: status, initial: initial) { _, new in
                guard enabled, let text = announcements.next(new) else { return }
                AccessibilityNotification.Announcement(AttributedString(text)).post()
            }
    }
}
