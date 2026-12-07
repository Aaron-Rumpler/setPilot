import Foundation
import Observation
import UIKit
import WatchConnectivity

/// The iPhone end of the watch link. The watch can't talk to the bulb itself (watchOS only allows
/// low-level networking while streaming audio), so it sends commands here; this runs them on the
/// shared model and replies with the bulb's state. It also keeps the watch's copy of the presets,
/// custom scene names and state up to date.
@MainActor
final class PhoneRelay: NSObject {
    static let shared = PhoneRelay()

    private var model: Model?
    private var pushScheduled = false
    private var lastSnapshot: LightSnapshot?

    /// The watch's commands, run one at a time in the order they came: a Crown change sent
    /// just before a preset mustn't land after it (each can wait for the bulb, and wake
    /// in any order). (WatchConnectivity's reply handler isn't marked Sendable, but may be
    /// called from any thread.)
    private struct Incoming: @unchecked Sendable {
        let command: WatchCommand
        let reply: ([String: Any]) -> Void
        /// When it was asked for: sent from the watch (as the watch's clock says, if that's
        /// sensible), else when it arrived. Waits are counted from then.
        let asked: Date
        /// When it reached the iPhone (waiting here after that is waiting behind another).
        var arrived = Date.now
        /// The question it was asked about on the watch and answered Play (WatchKey.confirmed).
        var confirmed: String?
        /// With it, "Don't Ask Again".
        var stopAsking = false
    }
    private let incoming: AsyncStream<Incoming>
    nonisolated private let incomingQueue: AsyncStream<Incoming>.Continuation

    override init() {
        (incoming, incomingQueue) = AsyncStream.makeStream(of: Incoming.self)
        super.init()
    }

    /// Watch commands taken and not yet answered, and the background task that keeps the app
    /// running for them: a watch message wakes it, suspended, but a command can wait several
    /// seconds for the bulb (and its read-back), which the wake alone may not give it.
    private var commandsInHand = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// `change`: one more command taken (1), or one answered (-1).
    private func inHand(_ change: Int) {
        commandsInHand = max(commandsInHand + change, 0)
        if commandsInHand > 0, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Watch command") {
                // Out of time: let go. (The command carries on for as long as the
                // app is still running.)
                MainActor.assumeIsolated { PhoneRelay.shared.endBackgroundTask() }
            }
        } else if commandsInHand == 0 {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func start(model: Model) {
        guard self.model == nil else { return }
        self.model = model
        Task { [incoming] in
            for await message in incoming {
                self.inHand(1) // until it's answered (finish)
                await self.handle(message)
            }
        }
        observeState()
        keepContextHeardCurrent()
        // the widgets and controls (Core/WidgetPublisher.swift)
        WidgetPublisher.shared.start(model: model)
        // A preset applied here: the watch's Smart Stack learns when (Common/PresetUsage.swift).
        NotificationCenter.default.addObserver(forName: PresetUsage.recorded, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                PhoneRelay.shared.libraryChanged()
                QuickActions.update(Shared.model.library) // most used first
            }
        }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Commands

    /// What's left once a command has run: reply now, or after a pause and the bulb's read-back.
    private enum Outcome {
        case now(LightSnapshot)
        case settle(after: Duration)
        /// Not done, and why (the reply says so).
        case failed(LightSnapshot, String)
        /// Run by the shared runner (Core/Commands.swift): done, or its error (with its kind).
        case scripted(ScriptResult)
    }

    /// The watch's light commands as the shared runner's, so they're done only once the bulb has
    /// read them back, and fail with the same reasons as Shortcuts, links and the CLI. The rest
    /// (the state, presets' editing, live slider changes, Compose, device info) have no runner
    /// command: the state is answered with what's known, not an error, when the bulb's away.
    private static func scripted(_ command: WatchCommand) -> (ScriptCommand, Int?)? {
        switch command {
        case .power(let on): (.power(on), nil)
        case .togglePower: (.power(nil), nil)
        case .applyPreset(let id): (.preset(id.uuidString), nil)
        case .dimDelta(let delta): (.adjustBrightness(delta), nil)
        case let .playCustom(id, switchOn):
            (.customScene(id.uuidString, power: switchOn ? true : nil), nil)
        case let .script(data, fade):
            (try? JSONDecoder().decode(ScriptCommand.self, from: data)).map { ($0, fade) }
        default: nil
        }
    }

    /// The change number before the command in hand sent its change (set once the bulb's ready).
    private var sentFrom: Int?

    /// The questions about flashing light the watch has been sent, by ID: what each was about
    /// then. The last few, for ten minutes (a question left that long is asked again).
    private var questions: [(id: String, about: Scripting.AskedAbout?, at: Date)] = []

    /// The bulb can take a command now. As everywhere (Model.waitUntilControllable): waits as long
    /// as the bulb's own retries, and not at all if it's just been found not answering (a burst of
    /// taps during an outage is answered at once, not queued to land late). Woken from a
    /// suspension, it re-registers for pushes and reads the state again if it's gone quiet, so a
    /// toggle doesn't go by a state from before.
    /// `asked`: a change's, whose wait is what's left of the one timeout from then.
    /// `fresh`: read afresh first, for a change judged by the bulb's speed or scene (a custom scene
    /// from Compose, a speed alone), not by one from before a push lost while suspended.
    private func bulbReady(_ model: Model, asked: Date? = nil, fresh: Bool = false) async -> Bool {
        let left = asked.map { Model.answerTimeout - Date.now.timeIntervalSince($0) }
                   ?? Model.answerTimeout
        return await model.waitUntilControllable(timeout: max(left, 0), fresh: fresh)
    }

    /// Runs a command as far as sending it (the runner's, as far as its result: the runner keeps
    /// its own order). Waiting for the bulb to settle is otherwise left to the caller.
    /// `confirmed`: asked about on the watch, and answered Play; `askedAbout`, what it was then
    /// (checked again, as the runner checks it).
    private func run(_ command: WatchCommand, asked: Date, arrived: Date, confirmed: Bool,
                     askedAbout: Scripting.AskedAbout?) async -> Outcome {
        guard let model else { return .now(LightSnapshot()) }
        if let (scripted, fade) = Self.scripted(command) {
            // The runner waits for the bulb as everything does (failing at once just after it's
            // been found not answering; not for switching bulbs or listing, which don't need it).
            // It also refuses a scene that flashes quickly (once it knows the bulb's speed), with
            // the question the watch asks.
            return .scripted(await Scripting.run(scripted, fade: fade, asked: asked,
                                                 arrived: arrived, fromWatch: true,
                                                 confirmed: confirmed, askedAbout: askedAbout,
                                                 on: model))
        }
        if case .script = command {
            return .failed(model.snapshot,
                           "setPilot on your iPhone didn't understand that; update both apps.")
        }
        // Not while the stored presets are a newer build's (Library.newerNote), as in the app:
        // what's saved or changed here wouldn't reach that list, or iCloud.
        let editsPresets = switch command {
        case .savePreset, .updatePreset, .renamePreset, .movePreset, .favourite, .deletePreset: true
        default: false
        }
        // (Worded for the watch: it's the iPhone that needs updating.)
        if editsPresets, !model.library.canEdit(Library.presetsKey) {
            return .failed(model.snapshot, "Your presets were saved by a newer version of setPilot. Update setPilot on your iPhone to edit them.")
        }
        // A stored scene (Custom Mode 1–10) can't be judged for flashing, so while "Ask before
        // playing it" is on it's asked about on the watch first, as the runner has it: at once,
        // not after waiting for the bulb.
        var stored: Int?
        switch command {
        case let .set(values, fields):
            if fields.contains(.colour), values.mode == .scene,
               Scenes.isStoredSlot(values.sceneId) { stored = values.sceneId }
        case .compose(let change):
            if case .scene(let id, _)? = change.colour, Scenes.isStoredSlot(id) { stored = id }
        default:
            break
        }
        if let stored, !confirmed, Flashing.asks {
            let name = Scenes.name(stored)
            return .scripted(ScriptResult(
                state: Scripting.state(of: model),
                error: ScriptError(code: .refused,
                                   message: BulbReasons.stored(name, fromWatch: true),
                                   question: FlashingQuestion(name: name, unknown: true))))
        }
        switch command {
        case .state:
            _ = await bulbReady(model)
            return .now(model.snapshot)
        case .savePreset(let name):
            // The light as it is: not saved from a state that may be out of date.
            let started = Date.now
            guard await bulbReady(model) else {
                // Why, as everything says it (refused, or not answering).
                return .scripted(ScriptResult(state: Scripting.state(of: model),
                                              error: Scripting.notReady(model,
                                                                        left: Model.answerTimeout,
                                                                        waitStarted: started)))
            }
            // Not every light can be a preset (Rhythm, say): the status says why.
            guard model.savePreset(named: name) != nil else {
                return .failed(model.snapshot, model.status)
            }
            return .now(model.snapshot)
        case .deletePreset(let id):
            model.library.presets.removeAll { $0.id == id }
            return .now(model.snapshot)
        case let .renamePreset(id, name):
            model.renamePreset(id, to: name)
            return .now(model.snapshot)
        case let .movePreset(id, step, favouritesOnly):
            model.movePreset(id, by: step, favouritesOnly: favouritesOnly)
            return .now(model.snapshot)
        case let .favourite(id, on):
            model.setFavourite(id, on)
            return .now(model.snapshot)
        case let .controlsFade(choice, ms):
            model.controlsFade = choice
            // The time only with Custom: another choice mustn't send back an old one.
            if choice == .custom { model.controlsFadeMs = min(max(ms, 0), Fade.maximum) }
            return .now(model.snapshot)
        case let .renameBulb(mac, name):
            model.rename(mac: mac, to: name)
            return .now(model.snapshot)
        case let .chooseBulb(address, mac):
            model.choose(address, mac: mac)
            _ = await bulbReady(model)
            return .now(model.snapshot)
        default:
            break
        }
        let left = Model.answerTimeout - Date.now.timeIntervalSince(asked)
        let waitStarted = Date.now
        let fresh = switch command {
        case .compose(let change): change.colour.flatMap(model.library.customSceneOf) != nil
        case .set(_, let fields): fields.contains(.speed) && !fields.contains(.colour)
        default: false
        }
        guard await bulbReady(model, asked: asked, fresh: fresh) else {
            // Why, as Shortcuts say it (a refusal, too late, or not answering), with its kind.
            return .scripted(ScriptResult(state: Scripting.state(of: model),
                                          error: Scripting.notReady(model, left: left,
                                                                    waitStarted: waitStarted)))
        }
        // Already on the mode asked for (the watch's copy was behind): nothing goes, so not too
        // late either. Compared with the state just read.
        if case .modeChoice(let choice) = command, choice == model.mode.choice {
            return .now(model.snapshot)
        }
        // Ready, but with too little of its time left for a try and its answer: not sent.
        let deadline = asked.addingTimeInterval(Model.answerTimeout)
        // Commands that don't change the light (reads, saving a preset): never too late.
        let reads = switch command { case .sync, .deviceInfo, .updatePreset: true; default: false }
        if deadline.timeIntervalSinceNow < BulbTiming.tryWaits[0], !reads {
            return .scripted(ScriptResult(state: Scripting.state(of: model),
                                          error: ScriptError(code: .notAnswering,
                                                             message: Model.tooLate)))
        }
        // after the wait: a change made meanwhile (a Shortcut) isn't this one's
        sentFrom = model.ticket
        // Its tries end with its time, counted from the tap (taken by the change it makes).
        model.changeDeadline = deadline
        defer { model.changeDeadline = nil }
        var pause = Duration.zero
        switch command {
        case .sync:
            model.sync()
            pause = .milliseconds(500)
        case .set(let values, let fields):
            // (A stored scene was asked about above.)
            // A speed alone (the Speed row): not for a scene stored on the bulb while asking (it
            // may flash faster), an inline one setPilot doesn't know, which can't be judged, or a
            // custom scene it knows that would flash at it (as the watch's intents are refused:
            // held back without a word otherwise, as in the app). No faster than it is goes:
            // slower can't make it flash more. Not asking, any goes (as in the app).
            // With the light's parts maybe playing other scenes, only the slowest goes; maybe at
            // other speeds, any is judged as raised from the slowest (Model.speedFloor).
            if fields.contains(.speed), !fields.contains(.colour), model.mode == .scene,
               values.speed > model.speedFloor {
                let refusal: String? = if model.partsDiffer == .scenes, Flashing.asks {
                    BulbReasons.partsSpeed(fromWatch: true)
                } else if Flashing.asks, model.partsSlower(values.speed),
                          Scenes.isStoredSlot(model.sceneId)
                              || model.sceneId == Scenes.inlineCustom
                                  && model.knownCustomScene?.canBeJudged != true {
                    // no faster than shown: for the parts' sake
                    BulbReasons.partsSpeed(fromWatch: true, speeds: true)
                } else if Scenes.isStoredSlot(model.sceneId), Flashing.asks {
                    BulbReasons.storedSpeed(Scenes.name(model.sceneId), fromWatch: true)
                } else if model.sceneId == Scenes.inlineCustom, model.knownCustomScene == nil,
                          Flashing.asks {
                    BulbReasons.unknownSceneSpeed(fromWatch: true, liveOff: model.pushesUnseen,
                                                  someParts: model.someParts)
                } else if Flashing.asks,
                          let name = Scripting.playingFlashes(at: Int(values.speed), model) {
                    model.heldForParts(values.speed)
                        ? BulbReasons.playingFlashes(name, fromWatch: true, slower: true)
                        : Scripting.playingCantJudge(at: Int(values.speed), model)
                        ? BulbReasons.unjudgedSpeed(name, fromWatch: true)
                        : BulbReasons.playingFlashes(
                            name, fromWatch: true, already: Scripting.playingAlreadyFlashes(model))
                } else {
                    nil
                }
                if let refusal {
                    return .scripted(ScriptResult(state: Scripting.state(of: model),
                                                  error: ScriptError(code: .refused,
                                                                     message: refusal)))
                }
            }
            model.apply(values, fields: fields)
            // Answered once sent, not after the read-back: the watch sends the next live change
            // when this answers. Later state reaches it as the iPhone's usual updates.
            return .now(model.snapshot)
        case .compose(let change):
            // A scene that flashes quickly is asked about before it plays: on the watch, which
            // sends it again once it's answered Play. Judged once the light's been read: until
            // then its speed isn't known. (A stored scene was asked about above.)
            let scene = change.colour.flatMap(model.library.customSceneOf)
            if confirmed {
                // As it was asked about: not edited or deleted meanwhile.
                if case .customScene(let asked)? = askedAbout,
                   model.library.customScene(asked.id) != asked {
                    return .scripted(ScriptResult(state: Scripting.state(of: model),
                                                  error: Scripting.changedSinceAsked(asked.name)))
                }
            } else if Flashing.asks, model.flashes(change.colour) {
                let name = scene?.name ?? "" // (none: said without one)
                // (raw values of its own: it may flash; at its speed, as `flashes`)
                let unknown = model.cantJudge(change.colour)
                return .scripted(ScriptResult(
                    state: Scripting.state(of: model),
                    error: ScriptError(code: .refused,
                                       message: BulbReasons.flashes(name, fromWatch: true,
                                                                    unknown: unknown),
                                       question: FlashingQuestion(name: name, unknown: unknown))))
            }
            guard model.send(change) else {
                return .scripted(ScriptResult(
                    state: Scripting.state(of: model),
                    error: ScriptError(code: .refused, message: model.refusal ?? model.status)))
            }
        case .modeChoice(let choice):
            // Already on it (the watch's copy was behind): nothing sent, so a scene playing isn't
            // started again.
            guard choice != model.mode.choice else { return .now(model.snapshot) }
            // Back to Scenes, while "Ask before playing it" is on, from a stored scene (Custom Mode
            // 1–10, which may flash) or a custom scene that flashes: not started again unasked, so
            // the first built-in scene instead, saying why (worded for the watch: choosing it
            // there asks first). With the question off, it plays again.
            let custom = model.sceneId == Scenes.inlineCustom
                             ? model.customSceneId.flatMap(model.library.customScene)
                             : nil
            let skipped: String? = if Scenes.isStoredSlot(model.sceneId), Flashing.asks {
                "“\(Scenes.name(model.sceneId))” is stored on the bulb and may flash quickly, so it wasn't started again (choose it in Scenes to be asked first, or start it in setPilot on your iPhone)"
            } else if let custom, Flashing.asks, model.flashes(custom) {
                "“\(custom.name)” \(model.cantJudge(custom) ? "may flash" : "flashes") quickly, so it wasn't started again (start it from Custom Scenes to be asked first, or in setPilot on your iPhone)"
            } else {
                nil
            }
            if choice == .scenes, let skipped {
                model.noteUndoPoint() // how it was, before the scene's replaced
                model.sceneId = Scenes.all[0].id
                model.customSceneId = nil
                let before = model.ticket
                model.setModeChoice(choice)
                model.keepNote(skipped, since: before)
            } else {
                model.setModeChoice(choice)
            }
        case .temperatureScale(let id):
            model.useTemperatureScale(id)
        case .updatePreset(let id):
            guard model.library.presets.contains(where: { $0.id == id }) else {
                return .failed(model.snapshot, BulbReasons.presetGone)
            }
            guard model.currentColour != nil else {
                return .failed(model.snapshot,
                               "This light can't be saved in a preset (a Rhythm scene, say).")
            }
            model.updatePreset(id)
        case .deviceInfo:
            model.readConfig()
            // The reads go out 60 ms apart; give the replies time to come in.
            pause = .milliseconds(2500)
        case .state, .savePreset, .deletePreset, .chooseBulb, .renamePreset, .movePreset,
             .favourite, .controlsFade, .renameBulb, .script,
             .power, .togglePower, .applyPreset, .dimDelta, .playCustom:
            break // the runner's (above), or answered without waiting
        }
        return .settle(after: pause)
    }

    // MARK: Keeping the watch up to date

    /// Sends the state to the watch whenever it changes (at most every 0.3
    /// s), while it's reachable.
    private func observeState() {
        guard let model else { return }
        withObservationTracking {
            _ = model.snapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.schedulePush()
                self?.observeState()
            }
        }
    }

    private func schedulePush() {
        guard !pushScheduled else { return }
        pushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            pushScheduled = false
            guard let snapshot = model?.snapshot, snapshot != lastSnapshot else { return }
            lastSnapshot = snapshot
            guard WCSession.isSupported() else { return }
            let session = WCSession.default
            guard session.activationState == .activated, session.isPaired,
                  session.isWatchAppInstalled else { return }
            if session.isReachable {
                if let data = try? JSONEncoder().encode(stamped(snapshot)) {
                    session.sendMessage([WatchKey.snapshot: data], replyHandler: nil,
                                        errorHandler: nil)
                }
            } else if snapshot.link == .connected {
                // Out of reach (the watch app isn't open, say): the copy it starts from next time.
                // Otherwise the context keeps the state from when it was last written (often
                // "connecting", at launch). Not while reachable: the watch has the messages, and a
                // context, which comes when it comes, would only arrive later with older news.
                scheduleStateContext()
            }
        }
    }

    /// The state as it goes to the watch, marked with when, and when the bulb was last heard
    /// (its complications show it as only the last known once that's long ago).
    private func stamped(_ snapshot: LightSnapshot) -> LightSnapshot {
        var s = snapshot
        s.sentAt = .now
        s.heardAt = snapshot.link == .connected ? Shared.model.heardAt : nil
        sentHeard = s.heardAt
        return s
    }

    /// When the bulb was last heard, in the state last sent to the watch (a message, a reply or
    /// the context): what its complications go by.
    private var sentHeard: Date?

    /// The bulb is heard from all the time without the state changing, so the context (which the
    /// complications go by while the watch app isn't open) is written again once the state last
    /// sent is about to show there as only the last known, or none sent says when it was heard.
    /// Not more often: each one can reload them.
    private func keepContextHeardCurrent() {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                // (While it's reachable, the watch app's own reads bring it.)
                guard let model = self.model, model.snapshot.link == .connected,
                      let now = model.heardAt,
                      WCSession.isSupported(), !WCSession.default.isReachable else { continue }
                // 11 minutes: more than the watch's 10 (PhoneLink) by this loop's minute, so the
                // one it reloads by is never left to go stale first.
                if let sent = self.sentHeard {
                    guard now > sent, Date.now.addingTimeInterval(11 * 60)
                              >= sent.addingTimeInterval(LightSnapshot.trustedFor)
                    else { continue }
                }
                self.updateContext()
            }
        }
    }

    private var stateContextScheduled = false

    /// The state in the application context, at most every 3 s (each one the watch gets can
    /// reload its complications, which have a budget).
    private func scheduleStateContext() {
        guard !stateContextScheduled else { return }
        stateContextScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            stateContextScheduled = false
            updateContext()
        }
    }

    private var contextScheduled = false

    /// The library changed, or a setting the watch and widgets carry (the fades, snapping): pass
    /// it on to them (and Siri), at most twice a second.
    func libraryChanged() {
        guard !contextScheduled else { return }
        contextScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            contextScheduled = false
            WidgetPublisher.shared.publishLibrary() // already at most twice a second, here
            updateContext()
            // A setting the state carries (snapping, the fades; not observed) to a
            // watch that's here now.
            lastSnapshot = nil
            schedulePush()
            // so Siri knows the preset and custom scene names
            SetPilotShortcuts.updateAppShortcutParameters()
        }
    }

    /// The application context holds what the watch should show even when the iPhone isn't
    /// reachable: the presets, custom scene names and the last known state.
    private func updateContext() {
        guard let model, WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired,
              session.isWatchAppInstalled else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys // the watch compares the bytes: unchanged must match
        var context: [String: Any] = [:]
        if let data = try? encoder.encode(model.library.presets) {
            context[WatchKey.presets] = data
        }
        if let data = try? encoder.encode(model.library.summaries) {
            context[WatchKey.customScenes] = data
        }
        if let data = UserDefaults.standard.data(forKey: PresetUsage.key) {
            context[WatchKey.presetUsage] = data
        }
        if !model.library.canEdit(Library.presetsKey) { context[WatchKey.presetsLocked] = true }
        // Only a state worth keeping: "connecting" or "no bulb" would replace the
        // watch's last good one.
        if model.snapshot.link == .connected,
           let data = try? encoder.encode(stamped(model.snapshot)) {
            context[WatchKey.snapshot] = data
        } else if let kept = session.applicationContext[WatchKey.snapshot] as? Data,
                  var s = try? JSONDecoder().decode(LightSnapshot.self, from: kept) {
            // The last good state, with the settings it carries as they are now (snapping, the
            // fades), so a change to them reaches the watch while the bulb's away too.
            let now = model.snapshot
            (s.fade, s.controlsFade, s.controlsFadeMs, s.snapSliders) =
                (now.fade, now.controlsFade, now.controlsFadeMs, now.snapSliders)
            context[WatchKey.snapshot] = (try? encoder.encode(s)) ?? kept
        }
        try? session.updateApplicationContext(context)
    }
}

extension PhoneRelay: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.updateContext() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // A different watch was chosen: start again with it.
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.updateContext() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard !session.isReachable else { return }
        // Gone out of reach (the wrist went down): the state went by message while it was here,
        // and the context, which the complications go by now, may hold one from long before.
        Task { @MainActor in self.updateContext() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        guard let data = message[WatchKey.command] as? Data,
              let command = try? JSONDecoder().decode(WatchCommand.self, from: data) else {
            replyHandler([WatchKey.error: "setPilot on your iPhone didn't understand that; update both apps."])
            return
        }
        let arrived = Date.now
        // The watch's time (a tap that's waited is counted from the tap, and refused if that's
        // too long ago), unless its clock looks off: ahead (allowing a moment), or implausibly far
        // behind (the watch drops a waiting tap once its time is up, by its own clock, so one that
        // old means the clocks differ).
        let sent = (message[WatchKey.sentAt] as? Double).map(Date.init(timeIntervalSince1970:))
        let asked = sent.flatMap {
            $0 <= arrived.addingTimeInterval(1) && arrived.timeIntervalSince($0) < 60
                ? min($0, arrived) : nil
        } ?? arrived
        incomingQueue.yield(Incoming(command: command, reply: replyHandler, asked: asked,
                                     confirmed: message[WatchKey.confirmed] as? String,
                                     stopAsking: message[WatchKey.stopAsking] as? Bool ?? false))
    }

    private func handle(_ message: Incoming) async {
        // "Play, and Don't Ask Again" on the watch: the question goes off here (and syncs), as the
        // app's own does, whether or not this one still goes (it may be too late, below).
        if message.stopAsking { UserDefaults.standard.set(false, forKey: Flashing.askKey) }
        // Woken for this, perhaps from the background: commands for the bulb get live updates
        // going again (and the state read again if the app was suspended) through
        // waitUntilControllable, so changes from elsewhere reach the watch while it's awake.
        let sends = switch message.command {
        case .applyPreset, .playCustom, .compose, .power, .togglePower, .dimDelta, .modeChoice,
             .temperatureScale: true
        // A script's own say: reading the state and switching bulbs aren't changes to this bulb.
        case .script: Self.scripted(message.command)?.0.changes ?? false // not understood: not sent
        default: false
        }
        // A change asked for longer ago than anything waits for the bulb (it waited its turn
        // here behind others, or the message was slow): not sent, as it would land late.
        // (The runner's commands are its to refuse, with its reasons; the others, with the same.)
        let changes: Bool = {
            if Self.scripted(message.command) != nil { return false }
            switch message.command {
            case .set: return true
            case .script: return false
            default: return sends
            }
        }()
        if changes, Date.now.timeIntervalSince(message.asked) > Model.answerTimeout {
            // The mode it's already on (the watch's copy was behind): nothing would go, so it's
            // not too late either (run says so too, for one that isn't late).
            if case .modeChoice(let choice) = message.command, let model,
               choice == model.mode.choice {
                finish(message, model.snapshot)
                return
            }
            let behind = Date.now.timeIntervalSince(message.arrived) > 0.1
            finish(message, model?.snapshot ?? LightSnapshot(),
                   error: behind ? Model.behindAnother : Model.arrivedLate,
                   code: ScriptError.Code.notAnswering.rawValue)
            return
        }
        // Not the runner's (it keeps its own): a reason from before isn't this one's.
        if sends, Self.scripted(message.command) == nil { model?.forgetRefusal() }
        // Answered Play: as it was asked about. A question this doesn't know (long ago, or from
        // before the app was relaunched) is asked again.
        let answered = message.confirmed.flatMap { takeQuestion($0) }
        sentFrom = nil
        let outcome = await run(message.command, asked: message.asked, arrived: message.arrived,
                                confirmed: answered != nil, askedAbout: answered ?? nil)
        // The change this sent, if it sent one (its result is its own, whatever follows).
        let ticket = model.flatMap { m in sentFrom.flatMap { m.ticket != $0 ? m.ticket : nil } }
        switch outcome {
        case .now(let snapshot):
            finish(message, snapshot)
        case let .failed(snapshot, why):
            finish(message, snapshot, error: why)
        case .scripted(let result):
            // One to ask about: the watch asks, and sends it again if it's to play. The question
            // goes instead of the refusal.
            let question = result.error?.question.map { q in
                WatchQuestion(name: q.name, unknown: q.unknown,
                              id: keepQuestion(model.flatMap { askedAbout(message.command, $0) }))
            }
            finish(message, model?.snapshot ?? LightSnapshot(),
                   error: question == nil ? result.error?.message : nil,
                   code: result.error?.code.rawValue, question: question)
        case .settle(let pause):
            Task {
                try? await Task.sleep(for: pause)
                // A change waits on its own result below; anything else, for things to settle.
                if ticket == nil, !sends {
                    await model?.waitUntilSettled() // a change that sent nothing: done now
                }
                // What became of the change it sent, as Shortcuts say it: refused, not answered,
                // not applied, or not known (another change went before it was answered).
                var why: String?
                var code: ScriptError.Code?
                if sends, let model, let ticket {
                    switch await model.result(of: ticket) {
                    case .done: break
                    case .notApplied(let m): (why, code) = (m, .notApplied)
                    case .refused(let m): (why, code) = (m, .refused)
                    case .notAnswered(let m), .notKnown(let m): (why, code) = (m, .notAnswering)
                    }
                }
                finish(message, model?.snapshot ?? LightSnapshot(), error: why,
                       code: code?.rawValue)
            }
        }
    }

    /// What a command would play, as it is now it's asked about (Scripting.askedAbout).
    private func askedAbout(_ command: WatchCommand, _ model: Model) -> Scripting.AskedAbout? {
        if let (scripted, _) = Self.scripted(command) {
            return Scripting.askedAbout(scripted, model)
        }
        if case .compose(let change) = command,
           let scene = change.colour.flatMap(model.library.customSceneOf) {
            return .customScene(scene)
        }
        return nil
    }

    private func keepQuestion(_ about: Scripting.AskedAbout?) -> String {
        let id = UUID().uuidString
        let kept = questions.filter { Date.now.timeIntervalSince($0.at) < 600 }
        questions = Array((kept + [(id: id, about: about, at: Date.now)]).suffix(10))
        return id
    }

    /// A question answered Play: what it was about (itself optional), once.
    private func takeQuestion(_ id: String) -> Scripting.AskedAbout?? {
        guard let i = questions.firstIndex(where: { $0.id == id }),
              Date.now.timeIntervalSince(questions[i].at) < 600 else { return nil }
        return .some(questions.remove(at: i).about)
    }

    private func finish(_ message: Incoming, _ snapshot: LightSnapshot, error: String? = nil,
                        code: String? = nil,
                        question: WatchQuestion? = nil) {
        let command = message.command
        // The presets changed: the watch's copy for when the iPhone is out of reach.
        switch command {
        case .savePreset, .deletePreset, .renamePreset, .updatePreset, .movePreset, .favourite:
            updateContext()
        default: break
        }
        var response: [String: Any] = [:]
        if let data = try? JSONEncoder().encode(stamped(snapshot)) {
            response[WatchKey.snapshot] = data
        }
        if case .deviceInfo = command, let model,
           let data = try? JSONEncoder().encode(model.deviceInfoEntries) {
            response[WatchKey.deviceInfo] = data
        }
        if let error { response[WatchKey.error] = error }
        if let code { response[WatchKey.errorCode] = code }
        if let question, let data = try? JSONEncoder().encode(question) {
            response[WatchKey.ask] = data
        }
        message.reply(response)
        inHand(-1)
    }
}
