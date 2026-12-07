import Foundation
import WatchConnectivity
import WidgetKit

/// The watch end of the link: sends commands to setPilot on the iPhone, which talks to
/// the bulb, and keeps the iPhone's presets, custom scene names and state (cached for when
/// it's out of reach).
@MainActor @Observable
final class PhoneLink: NSObject {
    static let shared = PhoneLink()

    private(set) var snapshot: LightSnapshot?
    private(set) var presets: [Preset] = []
    private(set) var scenes: [CustomSceneSummary] = []
    /// The iPhone's presets are a newer build's it can't read: none are saved or edited from here.
    private(set) var presetsLocked = false
    private(set) var reachable = false
    /// Activated, and the iPhone in reach: a command can go now.
    var ready: Bool {
        WCSession.default.activationState == .activated && WCSession.default.isReachable
    }
    /// A command is waiting for the iPhone's reply (of however many are).
    var busy: Bool { waiting > 0 }
    private var waiting = 0
    /// Why the last command didn't work, if it didn't (a sentence, for Shortcuts too).
    var error: String? {
        didSet {
            // Each one is a command's: said to VoiceOver, even the same as the last. (Every
            // setting is an event: there's no quiet way to set one.)
            guard let error else { return }
            statusAnnouncements.countAction()
            if statusAnnouncements.set(BulbReasons.statusLine(error)) {
                statusEvent = statusAnnouncements.event
            }
        }
    }
    /// The error row's events, for VoiceOver (ErrorRow, announcesStatus).
    private(set) var statusEvent = 0
    @ObservationIgnored var statusAnnouncements = StatusAnnouncements()
    /// The bulb's reads, from the last device info request.
    private(set) var deviceInfo: [DeviceInfoEntry] = []

    private let defaults = UserDefaults.standard

    override init() {
        super.init()
        let decoder = JSONDecoder()
        if let d = defaults.data(forKey: WatchKey.presets) {
            presets = (try? decoder.decode([Preset].self, from: d)) ?? []
        }
        if let d = defaults.data(forKey: WatchKey.customScenes) {
            scenes = (try? decoder.decode([CustomSceneSummary].self, from: d)) ?? []
        }
        if let d = defaults.data(forKey: WatchKey.snapshot) {
            snapshot = try? decoder.decode(LightSnapshot.self, from: d)
        }
        presetsLocked = defaults.bool(forKey: WatchKey.presetsLocked)
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Live changes

    /// A live change (the Crown) is on its way, or waiting for the one before it.
    private(set) var liveBusy = false
    /// Counts live changes finishing (answered or not), for views to go back to the bulb's values:
    /// `liveBusy` can go on and off before a view sees it change.
    private(set) var liveSettled = 0
    /// Live changes sent and not yet answered: normally at most one, but a command sent meanwhile
    /// sends the waiting one alongside.
    private var liveInFlight = 0
    /// The latest live change waiting for the one before to be answered, with when it was made.
    private var livePending: (values: LightValues, fields: Set<PilotField>, at: Date)?

    /// For values changed continuously: the first change goes at once, and while one is on its
    /// way only the latest is kept, going as soon as the iPhone answers. So the bulb follows as
    /// fast as the link allows, without a backlog of old values arriving after you've stopped.
    func sendLive(_ values: LightValues, fields: Set<PilotField>) {
        liveBusy = true
        if liveInFlight > 0 {
            livePending = (values, fields.union(livePending?.fields ?? []), .now)
            return
        }
        transmitLive(values, fields: fields, at: .now)
    }

    private func transmitLive(_ values: LightValues, fields: Set<PilotField>, at: Date) {
        liveInFlight += 1
        transmit(.set(values, fields: Array(fields)), quiet: false, asked: at) { [weak self] _ in
            guard let self else { return }
            self.liveInFlight -= 1
            guard self.liveInFlight == 0 else { return } // the latest is still on its way
            if let next = self.livePending,
               Date.now.timeIntervalSince(next.at) < BulbTiming.answerTimeout {
                self.livePending = nil
                self.transmitLive(next.values, fields: next.fields, at: next.at)
            } else {
                // Nothing waiting, or too old to send now (it would land late): the state that
                // comes back shows where the light is.
                self.livePending = nil
                self.liveBusy = false
                self.liveSettled += 1
            }
        }
    }

    /// Sends a command; the reply updates `snapshot`. Errors show in `error`, unless `quiet`
    /// (background refreshes). A live change still waiting goes first, so it isn't lost or
    /// applied after this.
    /// `done`: true once the iPhone has answered without an error. One the iPhone has asked about
    /// (`questions`) is false, and again with how it went if it's played.
    /// `asked`: when it was asked for (a tap that waited for the session), sent with it so the
    /// iPhone counts its waits from then.
    /// `answer`: the question it was asked about, answered Play. `onAsk`: a question the iPhone
    /// has it ask is for the caller (a Shortcuts action's own confirmation), not the app's.
    func send(_ command: WatchCommand, quiet: Bool = false, asked: Date = .now,
              answer: Answer? = nil,
              onAsk: (@MainActor (WatchQuestion) -> Void)? = nil,
              done: (@MainActor (Bool) -> Void)? = nil) {
        if !quiet, let next = livePending {
            livePending = nil
            if Date.now.timeIntervalSince(next.at) < BulbTiming.answerTimeout {
                transmitLive(next.values, fields: next.fields, at: next.at)
            }
        }
        // What's waiting for the iPhone and bulb to confirm, for its spinner.
        let key = Self.pendingKey(command)
        if let key { pendingCounts[key, default: 0] += 1 }
        transmit(command, quiet: quiet, asked: asked, answer: answer, onAsk: onAsk,
                 then: done) { [weak self] ok in
            if let key, let self {
                // Counted: the same one tapped twice spins until the last has answered.
                let left = (self.pendingCounts[key] ?? 1) - 1
                self.pendingCounts[key] = left > 0 ? left : nil
            }
            done?(ok)
        }
    }

    /// What's being confirmed: a preset's or custom scene's ID, "power" or "brightness".
    var pending: Set<String> { Set(pendingCounts.keys) }
    private var pendingCounts: [String: Int] = [:]

    private static func pendingKey(_ command: WatchCommand) -> String? {
        switch command {
        case .applyPreset(let id), .playCustom(let id, _): id.uuidString
        case .power, .togglePower: "power"
        case .dimDelta: "brightness"
        default: nil
        }
    }

    // MARK: Asking about flashing light

    /// A question about flashing light answered Play, sent with
    /// the command again (WatchKey.confirmed).
    struct Answer: Sendable {
        var id: String
        /// "Play and Don't Ask Again": the iPhone turns the question off.
        var stopAsking = false
    }

    /// A command the iPhone has the watch ask about first (it plays a scene that flashes, or may),
    /// as the iPhone's own question asks (Core/FlashingGuard.swift).
    struct Question: Identifiable {
        let question: WatchQuestion
        let command: WatchCommand
        /// Its sender's `done`, for when it's played.
        let then: (@MainActor (Bool) -> Void)?
        var id: String { question.id }
        /// When the iPhone asked it (its reply came).
        let asked = Date.now
    }

    /// Waiting to be asked, in turn (PresetsView asks them).
    private(set) var questions: [Question] = []
    /// The one taken to be asked (on screen), until it's answered or put back: the same command's
    /// reply meanwhile isn't asked again.
    private(set) var current: Question?

    /// How long a question waits to be asked: a little less than the iPhone keeps it for (10
    /// minutes, from just before its reply), after which Play would only be asked again.
    static let questionLife: TimeInterval = 9 * 60

    /// Sheets and dialogs showing elsewhere (PresetEditView's, ValueEditor's), which a question
    /// can't be shown over: it waits until they've gone (`holdingQuestions`).
    var presentations = 0

    /// The next to ask, taken from those waiting. Ones asked too long ago (a tap left while the
    /// app was away, say) are dropped, not played. (Their sender's `done` already had false,
    /// when the question came: it isn't told again.)
    func nextQuestion() -> Question? {
        let now = Date.now
        questions.removeAll { now.timeIntervalSince($0.asked) >= Self.questionLife }
        guard !questions.isEmpty else { return nil }
        current = questions.removeFirst()
        return current
    }

    /// The same command already waiting to be asked about, or being asked (tapped twice before
    /// the reply came, say): once is enough. Not one too old to be asked any more, which
    /// nextQuestion drops: the new tap would go unasked.
    private func waitingToAsk(_ command: WatchCommand) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(command) else { return false }
        let now = Date.now
        return (questions + (current.map { [$0] } ?? [])).contains {
            now.timeIntervalSince($0.asked) < Self.questionLife
                && (try? encoder.encode($0.command)) == data
        }
    }

    /// One taken to be asked that couldn't be (the app went inactive, or a sheet came up): first
    /// again, for when it can.
    func putBack(_ q: Question) {
        answered(q)
        questions.insert(q, at: 0)
    }

    /// Answered (Play or Cancel): no longer being asked.
    func answered(_ q: Question) {
        if current?.id == q.id { current = nil }
    }

    /// Answered Play: sent again, as a new tap (its own time: the question may have taken longer
    /// than anything waits), for the iPhone to run as it was asked about. With `stopAsking`, the
    /// iPhone asks no more, so the others waiting go too, as the iPhone's own question has it:
    /// not ones too old to be asked (nextQuestion drops them), which would play long after the tap.
    func play(_ q: Question, stopAsking: Bool = false) {
        answered(q)
        send(q.command, answer: Answer(id: q.id, stopAsking: stopAsking), done: q.then)
        guard stopAsking else { return }
        let now = Date.now
        let rest = questions.filter { now.timeIntervalSince($0.asked) < Self.questionLife }
        questions = []
        for r in rest { send(r.command, answer: Answer(id: r.id), done: r.then) }
    }

    /// `then`: for a question it raises, the sender's `done` (not a live change's, which has
    /// finished with this one).
    private func transmit(_ command: WatchCommand, quiet: Bool, asked: Date = .now,
                          answer: Answer? = nil,
                          onAsk: (@MainActor (WatchQuestion) -> Void)? = nil,
                          then: (@MainActor (Bool) -> Void)? = nil,
                          done: (@MainActor (Bool) -> Void)? = nil) {
        let session = WCSession.default
        // Not answered: `done` still comes afterwards, as a reply would.
        // (Each failure's reason set just before `done`, which may read it.)
        guard session.activationState == .activated, session.isReachable else {
            Task { @MainActor in
                if !quiet { self.error = "Couldn't reach your iPhone. Keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there." }
                done?(false)
            }
            return
        }
        guard let data = try? JSONEncoder().encode(command) else {
            Task { @MainActor in
                if !quiet { self.error = "Couldn't send that; update both apps." }
                done?(false)
            }
            return
        }
        if !quiet {
            waiting += 1
            error = nil
        }
        var payload: [String: Any] = [WatchKey.command: data,
                                      WatchKey.sentAt: asked.timeIntervalSince1970]
        if let answer {
            payload[WatchKey.confirmed] = answer.id
            if answer.stopAsking { payload[WatchKey.stopAsking] = true }
        }
        session.sendMessage(payload, replyHandler: { reply in
            let snapshot = (reply[WatchKey.snapshot] as? Data)
                .flatMap { try? JSONDecoder().decode(LightSnapshot.self, from: $0) }
            let message = reply[WatchKey.error] as? String
            let info = (reply[WatchKey.deviceInfo] as? Data)
                .flatMap { try? JSONDecoder().decode([DeviceInfoEntry].self, from: $0) }
            // Refused, to be asked about first: the question comes instead of the refusal.
            let question = (reply[WatchKey.ask] as? Data)
                .flatMap { try? JSONDecoder().decode(WatchQuestion.self, from: $0) }
            Task { @MainActor in
                if !quiet { self.waiting -= 1 }
                if let snapshot { self.apply(snapshot) }
                if let info { self.deviceInfo = info }
                if let question, !quiet {
                    // Asked, rather than said as refused.
                    if let onAsk {
                        onAsk(question)
                    } else if !self.waitingToAsk(command) {
                        self.questions.append(Question(question: question, command: command,
                                                       then: then))
                    }
                } else if let message, !quiet {
                    self.error = message // before `done`, which may read it
                }
                done?(message == nil && question == nil)
            }
        }, errorHandler: { error in
            var text = error.localizedDescription
            while text.hasSuffix(".") || text.hasSuffix(" ") { text.removeLast() }
            Task { @MainActor in
                if !quiet {
                    self.waiting -= 1
                    self.error = "Your iPhone didn't answer (\(text))."
                }
                done?(false)
            }
        })
    }

    /// Reads the bulb's device info afresh: what an earlier read showed (perhaps of another bulb)
    /// goes until the new one arrives.
    func readDeviceInfo() {
        deviceInfo = []
        send(.deviceInfo)
    }

    /// A quiet read of the state is on its way.
    @ObservationIgnored private var refreshing = false
    /// Siri or Shortcuts actions waiting for the session, or for their answer (WatchIntents.swift).
    @ObservationIgnored var intentsWaiting = 0

    /// Asks for the bulb's state, quietly: no error if the iPhone is out of reach. Not while one is
    /// still on its way, or an action is waiting to go: the iPhone answers one at a time, and each
    /// can wait for the bulb, so they'd pile up ahead of a tap (whose answer brings the state).
    func refresh() {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable,
              !refreshing,
              intentsWaiting == 0 else { return }
        refreshing = true
        send(.state, quiet: true) { [weak self] _ in self?.refreshing = false }
    }

    /// `context`: it came as the application context, which is always the iPhone's latest
    /// (a late reply or message isn't, settings and all).
    private func apply(_ s: LightSnapshot, context: Bool = false) {
        // Older than the one we have (a late context or message): keep ours. Unless ours is
        // stamped well ahead of now (the iPhone's clock was set back since): then it can't be
        // trusted to be newer, and would hold every update off.
        if let new = s.sentAt, let old = snapshot?.sentAt, new < old,
           old < Date.now.addingTimeInterval(60) {
            // Its settings are as they are now, though, if it's the context (sent with the last
            // good state while the bulb's away): taken, the state left as it is.
            guard context, var kept = snapshot,
                  (kept.fade, kept.controlsFade, kept.controlsFadeMs, kept.snapSliders)
                      != (s.fade, s.controlsFade, s.controlsFadeMs, s.snapSliders) else { return }
            (kept.fade, kept.controlsFade, kept.controlsFadeMs, kept.snapSliders) =
                (s.fade, s.controlsFade, s.controlsFadeMs, s.snapSliders)
            snapshot = kept
            if let data = try? JSONEncoder().encode(kept) {
                defaults.set(data, forKey: WatchKey.snapshot)
            }
            return
        }
        snapshot = s
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: WatchKey.snapshot) }
        // For the complications: reloaded only when something they show changes, or when the
        // state they have is within 10 minutes of showing as only the last known (or already
        // does) and this one's fresher. 10, as the iPhone resends when it's heard only that often
        // once the watch app's closed: a shorter window can miss the one that comes.
        SharedStore.save(s, SharedStore.snapshotKey)
        let key =
            "\(s.link) \(String(describing: s.isOn)) \(Int(s.dimming / 5)) \(s.bulbName ?? "")"
        let staling = reloadedHeard.map {
            Date.now.addingTimeInterval(10 * 60) >= $0.addingTimeInterval(LightSnapshot.trustedFor)
        } ?? false
        let fresher = staling && (s.heardAt ?? .distantPast) > (reloadedHeard ?? .distantPast)
        trailingReload?.cancel()
        if key != widgetKey || fresher {
            widgetKey = key
            reloadedDimming = Int(s.dimming)
            reloadedHeard = s.heardAt
            reloadWidgets()
        } else if Int(s.dimming) != reloadedDimming {
            // The same step of 5, but they show the exact level: once it's settled (one more
            // reload per Crown turn, not one per step).
            trailingReload = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                reloadedDimming = Int(s.dimming)
                reloadedHeard = s.heardAt
                reloadWidgets()
            }
        }
    }
    @ObservationIgnored private var reloadedDimming: Int?
    /// When the bulb was last heard, in the state the complications were last reloaded with.
    @ObservationIgnored private var reloadedHeard: Date?
    @ObservationIgnored private var trailingReload: Task<Void, Never>?

    private var widgetKey: String?

    /// While the app is on screen: ask for the state every few seconds, for changes made
    /// elsewhere (the iPhone also sends changes as they happen while it's running).
    func poll() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(4))
            if isActive, !busy { refresh() }
        }
    }

    /// The app is in the foreground (screen on, app showing). Only then does it poll the iPhone.
    var isActive = true

    /// Complication or control taps that arrived before the link to the iPhone was up (the app
    /// launched by one), in order: acted on once it's up, if that's soon (BulbTiming.answerTimeout
    /// from each tap, as any wait). Never once it's been said that the iPhone can't be reached: a
    /// change mustn't land late. Each shows as waiting meanwhile (its spinner).
    private var waitingURLs: [(url: URL, at: Date)] = []

    /// Links from the complications and controls; `at` is when it was tapped.
    func open(_ url: URL, at: Date = .now) {
        guard url.scheme == "setpilot" else { return }
        let session = WCSession.default
        // (Only for a change: opening the app is never late.)
        guard !Self.isChange(url)
              || Date.now.timeIntervalSince(at) < BulbTiming.answerTimeout else {
            error = "That tap waited too long to be sent, so it wasn't. Tap again."
            return
        }
        // The launch race (the session's on its way), or the iPhone out of reach, often only for a
        // moment: kept until the tap's time is up, then said and dropped, never sent after that.
        guard session.activationState == .activated, session.isReachable else {
            // Only opening the app (no change): nothing to send later, and nothing to say.
            guard Self.isChange(url) else { return }
            waitingURLs.append((url, at))
            if let key = Self.pendingKey(url) { pendingCounts[key, default: 0] += 1 }
            dropWhenDue(url, at: at)
            return
        }
        // Earlier taps still waiting go first, in order (the iPhone's just come back).
        if !waitingURLs.isEmpty { openWaitingURL() }
        perform(url, at: at)
    }

    /// Whether a link changes the light (not just opening the app).
    private static func isChange(_ url: URL) -> Bool {
        ["preset", "power", "brighter", "dimmer"].contains(url.host() ?? "")
    }

    /// The waiting tap, if it's still waiting once its time is up: dropped, saying why.
    private func dropWhenDue(_ url: URL, at: Date) {
        let left = BulbTiming.answerTimeout - Date.now.timeIntervalSince(at)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(left, 0)))
            guard let self,
                  let i = self.waitingURLs.firstIndex(where: { $0.url == url && $0.at == at })
            else { return }
            self.waitingURLs.remove(at: i)
            self.stopWaiting(url)
            self.error = "Couldn't reach your iPhone, so that wasn't sent. Keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there."
        }
    }

    /// Acts on the taps that were waiting for the session, in the order they came. True if any
    /// was still in time to be sent (its reply brings the state).
    @discardableResult
    private func openWaitingURL() -> Bool {
        let waiting = waitingURLs
        waitingURLs = []
        let inTime =
            waiting.contains { Date.now.timeIntervalSince($0.at) < BulbTiming.answerTimeout }
        for tap in waiting {
            stopWaiting(tap.url)
            open(tap.url, at: tap.at)
        }
        return inTime
    }

    private func stopWaiting(_ url: URL) {
        guard let key = Self.pendingKey(url) else { return }
        let left = (pendingCounts[key] ?? 1) - 1
        pendingCounts[key] = left > 0 ? left : nil
    }

    /// A tap's spinner key (as its command's).
    private static func pendingKey(_ url: URL) -> String? {
        switch url.host() {
        case "preset": UUID(uuidString: url.lastPathComponent)?.uuidString
        case "power": "power"
        case "brighter", "dimmer": "brightness"
        default: nil
        }
    }

    private func perform(_ url: URL, at: Date) {
        switch url.host() {
        case "preset":
            if let id = UUID(uuidString: url.lastPathComponent) {
                send(.applyPreset(id), asked: at)
            }
        case "power":
            // the iPhone knows how it is now; our copy may be from last time
            send(.togglePower, asked: at)
        case "brighter":
            send(.dimDelta(10), asked: at) // from the controls
        case "dimmer":
            send(.dimDelta(-10), asked: at)
        default:
            refresh()
        }
    }

    private func applyContext(_ context: [String: Any]) {
        let decoder = JSONDecoder()
        // Only what changed: the context also carries the state, and comes again with each change.
        if let d = context[WatchKey.presets] as? Data, d != defaults.data(forKey: WatchKey.presets),
           let p = try? decoder.decode([Preset].self, from: d) {
            presets = p
            defaults.set(d, forKey: WatchKey.presets)
            SharedStore.save(p, SharedStore.presetsKey)
            reloadWidgets()
            // The preset complication's choices are one suggestion per preset.
            WidgetCenter.shared.invalidateConfigurationRecommendations()
            // And Siri learns the preset names (Apply … in setPilot).
            WatchShortcuts.updateAppShortcutParameters()
        }
        if let d = context[WatchKey.customScenes] as? Data,
           d != defaults.data(forKey: WatchKey.customScenes),
           let s = try? decoder.decode([CustomSceneSummary].self, from: d) {
            scenes = s
            defaults.set(d, forKey: WatchKey.customScenes)
            SharedStore.save(s, SharedStore.customScenesKey) // for custom scene swatches
            reloadWidgets()
            // And Siri learns the scene names (Play … in setPilot).
            WatchShortcuts.updateAppShortcutParameters()
        }
        // Only when it's changed: the context comes with every state change too, and
        // reloads have a budget.
        if let d = context[WatchKey.presetUsage] as? Data,
           d != defaults.data(forKey: WatchKey.presetUsage),
           let uses = try? decoder.decode([PresetUsage.Use].self, from: d) {
            defaults.set(d, forKey: WatchKey.presetUsage)
            PresetUsage.merge(uses, into: SharedStore.defaults)
            reloadWidgets() // the preset complications' relevance in the Smart Stack
        }
        // Each context is the whole of it: not there, the presets can be edited.
        let locked = context[WatchKey.presetsLocked] as? Bool ?? false
        if locked != presetsLocked {
            presetsLocked = locked
            defaults.set(locked, forKey: WatchKey.presetsLocked)
        }
        if let d = context[WatchKey.snapshot] as? Data,
           let s = try? decoder.decode(LightSnapshot.self, from: d) {
            apply(s, context: true)
        }
    }
}

/// The error row says each error to VoiceOver (announcesStatus).
extension PhoneLink: StatusEventSource {}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        let context = session.receivedApplicationContext
        let reachable = session.isReachable
        let box = UncheckedContext(context)
        Task { @MainActor in
            self.applyContext(box.value)
            self.reachable = reachable
            // Waiting taps first, ahead of a read that could use up their time on the iPhone
            // (which answers one at a time); their replies bring the state.
            if reachable, !self.openWaitingURL() { self.refresh() }
            // Otherwise taps waiting stay so until their time's up (dropWhenDue, set as they came).
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.reachable = reachable
            // (A tap that wasn't sent stays said until the next tap.) Waiting taps first, as above.
            if reachable, !self.openWaitingURL() { self.refresh() }
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveApplicationContext context: [String: Any]) {
        let box = UncheckedContext(context)
        Task { @MainActor in self.applyContext(box.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let d = message[WatchKey.snapshot] as? Data,
              let s = try? JSONDecoder().decode(LightSnapshot.self, from: d) else { return }
        Task { @MainActor in self.apply(s) }
    }
}

/// WatchConnectivity's dictionaries hold only property-list values, which are safe to pass on.
private struct UncheckedContext: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}

/// The complications and the controls (Control Center, the Smart Stack, the Action button).
@MainActor
private func reloadWidgets() {
    WidgetCenter.shared.reloadAllTimelines()
    ControlCenter.shared.reloadAllControls()
}
