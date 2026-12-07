import Foundation

// Runs what scripting asks for (the types are in Scripting/ScriptProtocol.swift, shared with the
// command-line tool): Shortcuts (App Intents), the setpilot:// URL scheme, Spotlight, the flashing
// question's Play, and, on the Mac, AppleScript and the command-line tool; on iPhone, widgets and
// controls (the Mac's send themselves), quick actions and the watch. Only what the app's own
// controls do (no raw methods), on the chosen bulb, with a bulb's answer (a refusal, no answer, or
// a change it didn't apply) reported as an error.

@MainActor
enum Scripting {
    /// One at a time, in the order they came: each change's outcome (its answer, its read-back)
    /// is only its own if no other change goes out meanwhile. `fade`: in ms, for this change
    /// (setPilot's trans); nil for the controls' fade, as the app's own controls send. A change
    /// that has waited its turn longer than anything waits for the bulb (answerTimeout) isn't
    /// sent: it would land long after it was asked for. It fails as not answering (the one before
    /// it is still waiting for the bulb). `asked`: when it was asked for, if before now (a watch
    /// tap that's waited its turn on the iPhone): the wait is counted from then. `arrived`: when
    /// it got here, if it waited its turn before this (the watch's, in the relay's own queue):
    /// time since then is time spent behind another. `fromWatch`: asked for on the watch (refusals
    /// worded for it). `confirmed`: a scene that flashes (or one of the bulb's stored scenes,
    /// which may) that's been asked about (in the app, on the watch, in Shortcuts); otherwise
    /// one is refused while "Ask before playing it" is on, with the question for where it can be
    /// asked (`refusal`). Links, the CLI and AppleScript can't ask, so leave it at the refusal.
    /// `askedAbout`: with `confirmed`, what was asked about; checked again just before it goes, so
    /// a preset or scene edited while this waited its turn (or for the bulb) doesn't play unasked.
    static func run(_ command: ScriptCommand, fade: Int? = nil, asked: Date = .now,
                    arrived: Date? = nil, fromWatch: Bool = false, confirmed: Bool = false,
                    askedAbout: AskedAbout? = nil, on model: Model) async -> ScriptResult {
        // Arguments that can't go together (or out of range) are said first: not a question
        // about flashing for a command that wouldn't run anyway.
        if let error = argumentError(command, fade: fade) {
            return ScriptResult(state: state(of: model), error: error)
        }
        if let fade, !(0...Fade.maximum).contains(fade) {
            return ScriptResult(state: state(of: model),
                                error: bad("The fade is 0–\(Fade.maximum) ms (a day)."))
        }
        // Refused at once if it's known by name to flash, or to start a scene stored on the bulb;
        // checked again once the light's been read (below). What depends on what's playing (a
        // speed for it) waits for that read: the state here may be out of date.
        if !confirmed, let error = refusal(command, fromWatch: fromWatch, onlyByName: true, model) {
            return ScriptResult(state: state(of: model), error: error)
        }
        // Listing reads nothing from the bulb: not kept waiting behind changes.
        if case .list = command {
            return await runNow(command, fade: fade, fromWatch: fromWatch, confirmed: confirmed,
                                askedAbout: askedAbout, on: model)
        }
        let previous = queue
        let task = Task { @MainActor () -> ScriptResult in
            let queued = min(arrived ?? .now, .now)
            _ = await previous?.value
            // Stopped by its caller while it waited its turn (a Shortcut stopped): not sent.
            if Task.isCancelled { return ScriptResult(state: state(of: model), error: stopped) }
            // Again after waiting its turn: the one before may have changed what it would play.
            if !confirmed,
               let error = refusal(command, fromWatch: fromWatch, onlyByName: true, model) {
                return ScriptResult(state: state(of: model), error: error)
            }
            if command.changes, Date.now.timeIntervalSince(asked) > Model.answerTimeout {
                // Why it's late: waiting behind another, or before it got here
                // (launching the app, say).
                let behindAnother = Date.now.timeIntervalSince(queued) > 0.1
                return ScriptResult(state: Scripting.state(of: model),
                                    error: ScriptError(code: .notAnswering,
                    message: behindAnother ? Model.behindAnother : Model.arrivedLate))
            }
            // Waits from here are what's left of the one timeout, counted from when it was asked
            // for (switching bulbs, which lands elsewhere, gets the whole of it).
            deadline = command.changes ? asked.addingTimeInterval(Model.answerTimeout) : nil
            defer { deadline = nil }
            return await runNow(command, fade: fade, fromWatch: fromWatch, confirmed: confirmed,
                                askedAbout: askedAbout, on: model)
        }
        queue = Task { @MainActor in _ = await task.value }
        // The caller stopped (a Shortcut stopped, say): so is this. Before it's sent, nothing goes;
        // once it's sent, only the wait for its answer stops (the model reads it back as ever).
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
    private static var queue: Task<Void, Never>?
    /// A command whose caller stopped it before it went.
    static let stopped = ScriptError(code: .refused,
                                     message: "It was stopped before it went to the bulb.")
    /// When the command being run has to have gone out by (see run).
    private static var deadline: Date?

    /// What a person was asked about before a flashing preset or custom scene plays (run's
    /// `askedAbout`), as it was then.
    enum AskedAbout {
        /// The preset, and its custom scene if it's one.
        case preset(Preset, scene: CustomScene?)
        case customScene(CustomScene)
        /// The custom scene playing, for a speed that makes it flash.
        case playing(CustomScene)
    }

    /// What a command would play, as it is now: what's checked again once it's been asked about
    /// (run's `askedAbout`), for places that ask before running it again (the watch, Shortcuts).
    static func askedAbout(_ command: ScriptCommand, _ model: Model) -> AskedAbout? {
        let lib = model.library
        func scene(_ q: String) -> CustomScene? {
            find(q, in: lib.customScenes, name: { $0.name }, id: { $0.id.uuidString })
        }
        switch command {
        case .preset(let q):
            guard let p = find(q, in: lib.presets, name: { $0.name },
                               id: { $0.id.uuidString }) else { return nil }
            return .preset(p, scene: lib.customSceneOf(p.colour))
        case .customScene(let q, _):
            return scene(q).map { .customScene($0) }
        case .set(let c):
            if let q = c.customScene { return scene(q).map { .customScene($0) } }
            guard c.speed != nil, c.scene == nil, c.rgbcw == nil, c.temp == nil else { return nil }
            return model.knownCustomScene.map { .playing($0) }
        case .speed:
            return model.knownCustomScene.map { .playing($0) }
        default:
            return nil
        }
    }

    /// Why something asked about doesn't go: it's not as it was then. `playing`: a speed for the
    /// custom scene that was playing, and it no longer is (as it was then).
    static func changedSinceAsked(_ name: String, playing: Bool = false) -> ScriptError {
        if playing {
            return ScriptError(code: .refused, message: "“\(name)” isn't playing as it was when asked about (another scene may have started), so its speed wasn't changed; try again.")
        }
        return ScriptError(
            code: .refused,
            message: "“\(name)” was changed or deleted while being asked about; start it again.")
    }

    private static func runNow(_ command: ScriptCommand, fade: Int?, fromWatch: Bool,
                               confirmed: Bool, askedAbout: AskedAbout?,
                               on model: Model) async -> ScriptResult {
        do {
            Log.scripting.info("\(String(describing: command), privacy: .public)")
            return try await perform(command, fade, fromWatch: fromWatch, confirmed: confirmed,
                                     askedAbout: askedAbout, model)
        } catch let error as ScriptError {
            Log.scripting.error(
                "\(error.code.rawValue, privacy: .public): \(error.message, privacy: .public)")
            return ScriptResult(state: state(of: model), error: error)
        } catch {
            return ScriptResult(state: state(of: model),
                                error: ScriptError(code: .refused,
                                                   message: error.localizedDescription))
        }
    }

    // MARK: Reading

    static func state(of model: Model) -> LightState {
        let link = switch model.link {
        case .none: "none"
        case .connecting: "connecting"
        case .connected: "connected"
        case .unreachable: "unreachable"
        }
        var s = LightState(bulb: .init(
                               name: model.currentName, mac: model.chosenMAC,
                               address: UserDefaults.standard.string(forKey: Model.addressKey)),
                           link: link, on: model.isOn, mode: "rgbcw", dimming: Int(model.dimming))
        switch model.mode {
        case .rgbcw:
            s.rgbcw = [model.r, model.g, model.b, model.c, model.w].map { Int($0) }
        case .temp:
            s.mode = "temperature"
            s.temp = Int(model.temp)
        case .custom:
            s.mode = "temperature"
            s.temp = Int(model.customKelvin)
            s.scale = model.activeScale?.name
        case .scene:
            s.mode = "scene"
            s.speed = Int(model.speed)
            if model.sceneId == Scenes.inlineCustom, let scene = model.knownCustomScene {
                s.scene = scene.name
            } else {
                s.scene = Scenes.name(model.sceneId)
                s.sceneId = model.sceneId
            }
        }
        return s
    }

    // MARK: Running

    private static func perform(_ command: ScriptCommand, _ fade: Int?, fromWatch: Bool,
                                confirmed: Bool, askedAbout: AskedAbout?,
                                _ model: Model) async throws -> ScriptResult {
        switch command {
        case .list(let kind):
            return ScriptResult(items: items(kind, model))
        case .switchBulb(let query):
            guard let bulb = find(query, in: model.namedBulbs, name: { $0.name },
                                  id: { $0.mac ?? $0.address },
                                  also: { b in [b.address] + (b.mac.map { [$0] } ?? []) }) else {
                throw ScriptError(code: .notFound, message: "No bulb called “\(query)” (or with that MAC or address) in your bulbs.")
            }
            if bulb.address.isEmpty {
                // Known only by its MAC (from the WiZ import): find it first.
                guard let mac = bulb.mac, let address = await model.locate(mac: mac),
                      !Task.isCancelled else {
                    // stopped while it was looked for: not chosen
                    if Task.isCancelled { throw stopped }
                    // (in quotes, so a status line keeps it whole)
                    let name = bulb.name.map { "“\($0)”" } ?? "That bulb"
                    throw ScriptError(code: .notFound,
                                      message: "\(name) hasn't been found on the network yet.")
                }
                model.choose(address, mac: mac)
            } else {
                model.choose(bulb.address, mac: bulb.mac)
            }
            try await ready(model)
            return ScriptResult(state: state(of: model))
        case .get:
            try await ready(model)
            return ScriptResult(state: state(of: model))
        default:
            break
        }
        // A speed while it's off is only kept for later: nothing goes, so no time is needed (a
        // `set` of only a speed too). (Decided once the wait has read the light.)
        try await ready(model, fresh: judgedBySpeed(command, model)) {
            guard model.isOn == false else { return true }
            switch command {
            case .speed: return false
            case .set(let c):
                return c.speed == nil || c.rgbcw != nil || c.temp != nil || c.scene != nil
                       || c.customScene != nil
                    || c.brightness != nil || c.power != nil
            default: return true
            }
        }
        // As the light is now it's been read (the speed it's on, perhaps not as it was thought).
        if !confirmed, let error = refusal(command, fromWatch: fromWatch, model) { throw error }
        // A speed asked about: for the custom scene that was playing then, not another since.
        if case .playing(let asked)? = askedAbout, model.knownCustomScene != asked {
            throw changedSinceAsked(asked.name, playing: true)
        }
        model.mismatch = nil // an earlier change's: this one's own read-back says
        // Its tries end with its time, counted from when it was asked (taken by its change).
        model.changeDeadline = deadline
        defer { model.changeDeadline = nil }
        let before = model.ticket
        switch command {
        case .power(let on):
            let on = on ?? !(model.isOn ?? false)
            // With a fade of its own: as Compose sends a switch; otherwise as
            // the power switch does.
            if fade != nil {
                try send(LightChange(power: on), fade, model)
            } else { model.power(on) }
        case .brightness(let level):
            if let message = ScriptRanges.brightness(level) { throw bad(message) }
            if fade != nil {
                try send(LightChange(dimming: level), fade, model)
            } else { model.setDimming(Double(level)) }
        case .adjustBrightness(let step):
            if let message = ScriptRanges.step(step) { throw bad(message) }
            if fade != nil {
                let level = Int(min(max(model.dimming + Double(step), model.minDimming), 100))
                try send(LightChange(dimming: level), fade, model)
            } else {
                model.adjustDimming(by: step)
            }
        case let .colour(r, g, b, c, w, power):
            try send(LightChange(colour: try rgbcw([r, g, b, c, w]), power: power), fade, model)
        case let .temperature(kelvin, scaleQuery, power):
            try send(LightChange(colour: try temperature(kelvin, scaleQuery, model), power: power),
                     fade, model)
        case let .scene(query, speed, power):
            try send(LightChange(colour: try scene(query, speed: speed, fromWatch: fromWatch),
                                 power: power), fade, model)
        case let .customScene(query, power):
            let colour = try customScene(query, speed: nil, model)
            // As it was asked about: not edited while this waited.
            if case .customScene(let asked)? = askedAbout,
               model.library.customScene(asked.id) != asked {
                throw changedSinceAsked(asked.name)
            }
            try send(LightChange(colour: colour, power: power), fade, model)
        case .speed(let speed):
            guard ItemLimits.speed.contains(speed) else { throw bad(speedRange) }
            guard fade == nil else { throw bad("A speed change can't have a fade.") }
            guard model.mode == .scene else { throw bad("The bulb isn't on a scene.") }
            // As for `set --speed`: a scene that can't be sent (or judged) can't
            // have a speed either.
            try speedSendable(model, speed: speed)
            var v = model.values
            v.speed = Double(speed)
            model.noteUndoPoint() // as other changes from a script can be undone
            // asked about and answered Play: not held back
            model.apply(v, fields: [.speed], confirmed: confirmed)
            // Off, it's kept for when the bulb's switched on (a speed alone would switch it on):
            // nothing to wait for.
            if model.isOn == false { return ScriptResult(state: state(of: model)) }
        case .preset(let query):
            guard let preset = find(query, in: model.library.presets, name: { $0.name },
                                    id: { $0.id.uuidString }) else {
                // By ID (the watch, Spotlight): it was there, and has been deleted since.
                if UUID(uuidString: query) != nil {
                    throw ScriptError(code: .notFound, message: BulbReasons.presetGone)
                }
                throw ScriptError(code: .notFound, message: "No preset called “\(query)”.")
            }
            if model.presetPartGone(preset) {
                throw ScriptError(code: .notFound, message: BulbReasons.presetPartGone)
            }
            // As it was asked about: not edited (or its scene) while this waited.
            if case let .preset(asked, scene)? = askedAbout,
               !model.unchanged(preset, asked: asked, scene: scene) {
                throw changedSinceAsked(asked.name)
            }
            // (Through apply, with or without a fade: it's counted for habits and Siri too.)
            guard model.apply(preset, fade: fade) else {
                throw ScriptError(code: .refused, message: model.refusal ?? model.status)
            }
        case .set(let change):
            // As it was asked about: not edited while this waited.
            if change.customScene != nil, case .customScene(let asked)? = askedAbout,
               model.library.customScene(asked.id) != asked {
                throw changedSinceAsked(asked.name)
            }
            let (light, speed) = try lightChange(change, fromWatch: fromWatch, model)
            if let speed {
                // Only a speed (with brightness or power): just that goes, as for `speed`, not the
                // scene again (which would restart it as it's defined now, perhaps edited since). A
                // fade only goes with a brightness or power, so alone it's refused, as for `speed`.
                if fade != nil, light.dimming == nil, light.power == nil {
                    throw bad("A speed change can't have a fade.")
                }
                model.setSpeed(speed, dimming: light.dimming, power: light.power,
                               fade: fade ?? model.fadeForControls,
                               confirmed: confirmed) // asked about and answered Play: not held back
            } else {
                try send(light, fade, model)
            }
        case .get, .list, .switchBulb:
            break
        }
        try await answered(model, since: before)
        return ScriptResult(state: state(of: model))
    }

    private static func bad(_ message: String) -> ScriptError {
        ScriptError(code: .badArguments, message: message)
    }
    /// What a speed out of range is told (ItemLimits.speed).
    private static let speedRange =
        "Speed is \(ItemLimits.speed.lowerBound)–\(ItemLimits.speed.upperBound)."

    /// The scene playing can have its speed changed from here: one that can be sent, or the
    /// custom scene it's known to be. One that isn't known can go no faster while asking (slower
    /// can't make it flash more), as in the app; refused as flashing is, not as bad arguments.
    /// With the light's parts maybe playing different scenes, any speed but the slowest is refused
    /// (it may be faster for one of them); maybe at different speeds, any is judged as raised from
    /// the slowest (Model.speedFloor), and one no faster than the controls show is refused only
    /// for the parts' sake (Model.partsSlower).
    private static func speedSendable(_ model: Model, speed: Int) throws {
        if Flashing.asks, model.partsDiffer == .scenes, speed > ItemLimits.speed.lowerBound {
            throw ScriptError(code: .refused, message: BulbReasons.partsSpeed())
        }
        if model.sceneId == Scenes.inlineCustom {
            guard !Flashing.asks || model.knownCustomScene != nil
                  || Double(speed) <= model.speedFloor else {
                throw ScriptError(
                    code: .refused,
                    message: model.partsSlower(Double(speed))
                        ? BulbReasons.partsSpeed(speeds: true)
                        : BulbReasons.unknownSceneSpeed(liveOff: model.pushesUnseen,
                                                        someParts: model.someParts))
            }
        } else if !Scenes.isKnown(model.sceneId) {
            throw bad("This scene can't be sent (Rhythm, say), so neither can its speed.")
        }
    }

    /// With `fade`, or the controls' fade as they send.
    private static func send(_ change: LightChange, _ fade: Int?, _ model: Model) throws {
        var change = change
        change.fade = fade ?? model.fadeForControls
        guard model.send(change) else {
            throw ScriptError(code: .refused, message: model.refusal ?? model.status)
        }
    }

    private static func rgbcw(_ values: [Int]) throws -> LightColour {
        if let message = ScriptRanges.colour(values) { throw bad(message) }
        let v = values + Array(repeating: 0, count: 5 - values.count)
        return .rgbcw(r: v[0], g: v[1], b: v[2], c: v[3], w: v[4])
    }

    /// A built-in scene, or one of the bulb's stored ones (asked about, or not asking: run refuses
    /// one otherwise). The built-in ones first, so "Custom" can't take one of theirs.
    private static func scene(_ query: String, speed: Int?, fromWatch: Bool) throws -> LightColour {
        let builtIn = Scenes.all.filter { !Scenes.isStoredSlot($0.id) }
        guard let scene = find(query, in: builtIn, name: { $0.name },
                               id: { String($0.id) }) ?? storedScene(query) else {
            throw ScriptError(
                code: .notFound,
                message: "No scene called “\(query)” (built in, or stored on the bulb).")
        }
        if let speed, !ItemLimits.speed.contains(speed) { throw bad(speedRange) }
        return .scene(id: scene.id, speed: speed)
    }

    private static func customScene(_ query: String, speed: Int?,
                                    _ model: Model) throws -> LightColour {
        guard let scene = find(query, in: model.library.customScenes, name: { $0.name },
                               id: { $0.id.uuidString }) else {
            if UUID(uuidString: query) != nil {
                throw ScriptError(code: .notFound, message: BulbReasons.sceneGone)
            }
            throw ScriptError(code: .notFound, message: "No custom scene called “\(query)”.")
        }
        if let speed, !ItemLimits.speed.contains(speed) { throw bad(speedRange) }
        return .custom(scene.id, speed: speed)
    }

    /// A combined change, checked: one kind of colour at most, and something to change. With only
    /// a speed for the scene playing (and brightness or power), that speed, and no colour.
    private static func lightChange(_ c: ScriptChange, fromWatch: Bool,
                                    _ model: Model) throws -> (LightChange, speed: Int?) {
        if let error = shapeError(c) { throw error }
        var colour: LightColour?
        if let v = c.rgbcw { colour = try rgbcw(v) }
        if let k = c.temp { colour = try temperature(k, c.scale, model) }
        if let q = c.scene { colour = try scene(q, speed: c.speed, fromWatch: fromWatch) }
        if let q = c.customScene { colour = try customScene(q, speed: c.speed, model) }
        var speedOnly: Int?
        if colour == nil, let speed = c.speed {
            // The scene it's on, at that speed (as `speed` checks it).
            guard ItemLimits.speed.contains(speed) else { throw bad(speedRange) }
            guard model.mode == .scene else { throw bad("The bulb isn't on a scene.") }
            try speedSendable(model, speed: speed)
            speedOnly = speed
        }
        if let b = c.brightness, let message = ScriptRanges.brightness(b) { throw bad(message) }
        guard colour != nil || speedOnly != nil || c.brightness != nil || c.power != nil else {
            throw bad("Nothing to set.")
        }
        return (LightChange(colour: colour, dimming: c.brightness, power: c.power), speedOnly)
    }

    /// What can't go together in a combined change.
    private static func shapeError(_ c: ScriptChange) -> ScriptError? {
        let kinds = [c.rgbcw != nil, c.temp != nil, c.scene != nil, c.customScene != nil]
            .filter { $0 }.count
        guard kinds <= 1 else {
            return bad("Set one of a colour, a temperature, a scene or a custom scene.")
        }
        if c.scale != nil, c.temp == nil { return bad("A scale goes with a temperature.") }
        if c.speed != nil, c.rgbcw != nil || c.temp != nil {
            return bad("A speed goes with a scene.")
        }
        return nil
    }

    /// A command's arguments that are wrong whatever the light (not a speed for a scene that
    /// isn't playing, which needs the light read): checked before flashing is.
    /// A speed alone (with no brightness or power) can't have a fade.
    private static func argumentError(_ command: ScriptCommand, fade: Int?) -> ScriptError? {
        switch command {
        case .set(let c):
            if let error = shapeError(c) { return error }
            if let s = c.speed, !ItemLimits.speed.contains(s) { return bad(speedRange) }
            if let v = c.rgbcw, let message = ScriptRanges.colour(v) { return bad(message) }
            if let b = c.brightness, let message = ScriptRanges.brightness(b) {
                return bad(message)
            }
            let speedOnly = c.speed != nil && c.rgbcw == nil && c.temp == nil && c.scene == nil
                            && c.customScene == nil
            if fade != nil, speedOnly, c.brightness == nil, c.power == nil {
                return bad("A speed change can't have a fade.")
            }
            return nil
        case .scene(_, let speed?, _):
            return ItemLimits.speed.contains(speed) ? nil : bad(speedRange)
        case .speed(let speed):
            guard ItemLimits.speed.contains(speed) else { return bad(speedRange) }
            return fade == nil ? nil : bad("A speed change can't have a fade.")
        case .brightness(let level):
            return ScriptRanges.brightness(level).map(bad)
        case .adjustBrightness(let step):
            return ScriptRanges.step(step).map(bad)
        case let .colour(r, g, b, c, w, _):
            return ScriptRanges.colour([r, g, b, c, w]).map(bad)
        default:
            return nil
        }
    }

    private static func temperature(_ kelvin: Int, _ scaleQuery: String?,
                                    _ model: Model) throws -> LightColour {
        let scales = model.library.scales(for: model.chosenMAC).filter { $0.range != nil }
        let scale: CCTScale?
        if let q = scaleQuery.map({ plainQuotes($0.trimmingCharacters(in: .whitespaces)) }) {
            // A scale with exactly that name (or ID) first, so one called "Bulb" can
            // be chosen; then the bulb's own; then a scale by the start of its name
            // ("bulb" isn't "Bulb default").
            let exact = scales.first {
                $0.id.uuidString.caseInsensitiveCompare(q) == .orderedSame
                    || $0.name.caseInsensitiveCompare(q) == .orderedSame
            }
            if let exact {
                scale = exact
            } else if ["bulb", "own", "bulb's own"].contains(q.lowercased()) {
                scale = nil
            } else if let found = find(q, in: scales, name: { $0.name }, id: { $0.id.uuidString }) {
                scale = found
            } else {
                throw ScriptError(
                    code: .notFound,
                    message: "That CCT scale isn't one of this bulb's (with two or more points).")
            }
        } else {
            scale = model.scaleForTemperature.flatMap { id in scales.first { $0.id == id } }
        }
        if let scale, let range = scale.range {
            return .customCCT(scale: scale.id,
                              kelvin: min(max(kelvin, range.lowerBound), range.upperBound))
        }
        let k = min(max(Double(kelvin), model.tempRange.lowerBound), model.tempRange.upperBound)
        return .temp(Int(k))
    }

    /// Whether what's refused for flashing depends on the bulb's speed or scene now: a custom
    /// scene without a speed of its own (a preset of one too), or a speed for the one playing.
    private static func judgedBySpeed(_ command: ScriptCommand, _ model: Model) -> Bool {
        switch command {
        case .customScene, .speed:
            return true
        case .preset(let q):
            // Any preset of a custom scene, its own speed or not: that follows the scene, which
            // plays at the bulb's speed until then.
            guard let p = find(q, in: model.library.presets, name: { $0.name },
                               id: { $0.id.uuidString }),
                  case .custom = p.colour else { return false }
            return true
        case .set(let c):
            return c.customScene != nil
                   || (c.speed != nil && c.scene == nil && c.rgbcw == nil && c.temp == nil)
        default:
            return false
        }
    }

    /// The bulb chosen and controllable, or why not.
    /// `fresh`: read afresh first, for a command judged by the bulb's speed or scene (not by one
    /// that may be out of date: a push lost while suspended).
    /// `sends`: false for a command that sends nothing (it needs no time left for an answer),
    /// asked once the light's been read.
    private static func ready(_ model: Model, fresh: Bool = false,
                              sends: () -> Bool = { true }) async throws {
        guard let a = UserDefaults.standard.string(forKey: Model.addressKey),
              !a.isEmpty else { throw noBulb }
        let left = deadline.map { $0.timeIntervalSinceNow } ?? Model.answerTimeout
        let started = Date.now
        let controllable = await model.waitUntilControllable(timeout: max(left, 0), fresh: fresh)
        // Stopped by its caller meanwhile: nothing (more) goes.
        if Task.isCancelled { throw stopped }
        guard controllable else { throw notReady(model, left: left, waitStarted: started) }
        // Ready, but with too little of its time left for a try and its answer: not sent.
        if let deadline, deadline.timeIntervalSinceNow < BulbTiming.tryWaits[0], sends() {
            throw ScriptError(code: .notAnswering, message: Model.tooLate)
        }
    }

    private static let noBulb = ScriptError(code: .noBulb,
                                            message: "Choose a bulb in setPilot first.")

    /// Waits for the light to be read, before a person's tap outside the app's windows (a quick
    /// action, Spotlight) decides whether to ask first: judged by a stale speed, one that flashes
    /// at the real one would go unasked and then be refused. Nil once it's ready; otherwise why
    /// not, as the runner would say (it wouldn't go either way).
    static func readyToJudge(_ model: Model) async -> ScriptError? {
        guard let a = UserDefaults.standard.string(forKey: Model.addressKey), !a.isEmpty else {
            return noBulb
        }
        let started = Date.now
        guard await model.waitUntilControllable(fresh: true) else {
            return notReady(model, left: Model.answerTimeout, waitStarted: started)
        }
        return nil
    }

    /// Why a wait for the bulb (of `left` seconds, from `waitStarted`) came to nothing, the same
    /// for everything that waits (the runner, the watch relay).
    static func notReady(_ model: Model, left: Double, waitStarted started: Date) -> ScriptError {
        // Answering but refusing to say how it is (a wrong signing key, say): that reason.
        // Not if it's just been found not answering (it may still show as connected).
        if !model.recentlyNotAnswering, model.link == .connected, model.isOn == nil,
           !model.status.isEmpty {
            return ScriptError(code: .refused, message: model.status)
        }
        // Its time ran out waiting its turn or travelling while the bulb was answering: not the
        // bulb's fault.
        if left < Model.answerTimeout - 0.01, model.heardSince(started), model.link == .connected {
            return ScriptError(code: .notAnswering, message: Model.tooLate)
        }
        return ScriptError(code: .notAnswering, message: BulbReasons.notAnswering)
    }

    /// Taken, read back and as asked: or the bulb's refusal, no answer, what it didn't
    /// apply, or not known (another change went before it was answered). Nothing sent
    /// (already as asked): done.
    private static func answered(_ model: Model, since before: Int) async throws {
        let t = model.ticket
        guard t != before else { return }
        switch await model.result(of: t) {
        case .done: return
        case .notApplied(let why): throw ScriptError(code: .notApplied, message: why)
        case .refused(let why): throw ScriptError(code: .refused, message: why)
        case .notAnswered(let why), .notKnown(let why):
            throw ScriptError(code: .notAnswering, message: why)
        }
    }

    /// The flashing custom scene a command would play (at its speed), by name: asked about, or
    /// refused where it can't be (`refusal`).
    /// `onlyByName`: not a speed for the one playing, and a custom scene judged at the slowest it
    /// could play (its own speed, or as timed), not the bulb's speed (judged once the light's been
    /// read: the state here may be out of date).
    static func flashingScene(_ command: ScriptCommand, onlyByName: Bool = false,
                              _ model: Model) -> String? {
        let lib = model.library
        func scene(_ q: String) -> CustomScene? {
            find(q, in: lib.customScenes, name: { $0.name }, id: { $0.id.uuidString })
        }
        // The bulb's speed is at least 100 as judged, so flashing at that is flashing at any.
        func flashes(_ s: CustomScene, speed: Int?) -> Bool {
            onlyByName
                ? s.played().flashes(atSpeed: max(speed ?? 0, 100)) : model.flashes(s, speed: speed)
        }
        switch command {
        case .preset(let q):
            guard let p = find(q, in: lib.presets, name: { $0.name },
                               id: { $0.id.uuidString }) else { return nil }
            guard onlyByName, case let .custom(id, speed) = p.colour else {
                return model.flashes(p.colour) ? p.name : nil
            }
            guard let s = lib.customScene(id) else { return nil }
            return flashes(s, speed: speed) ? p.name : nil
        case .customScene(let q, _):
            guard let s = scene(q) else { return nil }
            return flashes(s, speed: nil) ? s.name : nil
        case .set(let change):
            if let q = change.customScene {
                guard let s = scene(q) else { return nil }
                return flashes(s, speed: change.speed) ? s.name : nil
            }
            // Only a speed (with brightness or power, say) for the custom scene playing.
            guard !onlyByName, let speed = change.speed, change.scene == nil, change.rgbcw == nil,
                  change.temp == nil else { return nil }
            return playingFlashes(at: speed, model)
        case .speed(let speed):
            return onlyByName ? nil : playingFlashes(at: speed, model)
        default:
            return nil
        }
    }

    /// One of the bulb's stored scenes (Custom Mode 1–10) by name or number, if a query is for
    /// one (and no built-in scene, as `scene` finds them first).
    private static func storedScene(_ query: String) -> WizScene? {
        guard find(query, in: Scenes.all.filter { !Scenes.isStoredSlot($0.id) }, name: { $0.name },
                   id: { String($0.id) }) == nil else { return nil }
        return find(query, in: Scenes.all.filter { Scenes.isStoredSlot($0.id) }, name: { $0.name },
                    id: { String($0.id) })
    }

    /// Why a command isn't run unasked, while "Ask before playing it" is on (off, it goes, as in
    /// the app): it plays a scene that flashes, or one of the bulb's stored scenes, which may.
    /// With the question, for where it can be asked about first (the watch, Shortcuts, which
    /// then run it again confirmed); just refused where it can't (links, the CLI, AppleScript).
    /// `onlyByName`: as for `flashingScene`.
    static func refusal(_ command: ScriptCommand, fromWatch: Bool, onlyByName: Bool = false,
                        _ model: Model) -> ScriptError? {
        guard Flashing.asks else { return nil }
        if let stored = storedRefusal(command, fromWatch: fromWatch, onlyByName: onlyByName,
                                      model) { return stored }
        guard let name = flashingScene(command, onlyByName: onlyByName, model) else { return nil }
        // A speed for the custom scene playing (flashingScene's playingFlashes): it's playing
        // already, so worded for its speed.
        let forPlaying = switch command {
        case .speed: true
        case .set(let c): c.customScene == nil
        default: false
        }
        // (A preset of a stored scene, which can't be judged, is storedRefusal's.) A custom scene
        // with raw values of its own can't be judged either: it may flash.
        let speed = playingSpeed(command) ?? Int(model.speed)
        let unknown = forPlaying
                          ? playingCantJudge(at: speed, model)
                          : unjudgedScene(command, onlyByName: onlyByName, model)
        // No faster than the controls show, with the parts maybe at slower speeds, or faster with
        // it flashing at the controls' speed already: for their sake.
        let slower = forPlaying && model.heldForParts(Double(speed))
        let message = !forPlaying
            ? BulbReasons.flashes(name, fromWatch: fromWatch, unknown: unknown)
            : slower && model.knownCustomScene?.canBeJudged != true
            ? BulbReasons.partsSpeed(fromWatch: fromWatch, speeds: true)
            : slower ? BulbReasons.playingFlashes(name, fromWatch: fromWatch, slower: true)
            : unknown ? BulbReasons.unjudgedSpeed(name, fromWatch: fromWatch)
            : BulbReasons.playingFlashes(name, fromWatch: fromWatch,
                                         already: playingAlreadyFlashes(model))
        return ScriptError(code: .refused, message: message,
                           question: FlashingQuestion(name: name, unknown: unknown))
    }

    /// The speed a command asks for the scene playing (a speed alone, or with brightness or power).
    private static func playingSpeed(_ command: ScriptCommand) -> Int? {
        switch command {
        case .speed(let speed): speed
        case .set(let c): c.speed
        default: nil
        }
    }

    /// Whether the custom scene a command plays (by name, or a preset of it) can't be judged as
    /// it would play (Model.cantJudge): at the speed `flashingScene` judges it at, its own if it
    /// has one. `onlyByName`: as for `flashingScene`.
    private static func unjudgedScene(_ command: ScriptCommand, onlyByName: Bool,
                                      _ model: Model) -> Bool {
        let lib = model.library
        func scene(_ q: String) -> CustomScene? {
            find(q, in: lib.customScenes, name: { $0.name }, id: { $0.id.uuidString })
        }
        func cantJudge(_ s: CustomScene?, speed: Int?) -> Bool {
            guard let s else { return false }
            return onlyByName
                ? !s.played().judged(atSpeed: max(speed ?? 0, 100)) : model.cantJudge(s, speed: speed)
        }
        switch command {
        case .preset(let q):
            guard let p = find(q, in: lib.presets, name: { $0.name }, id: { $0.id.uuidString }),
                  case let .custom(id, speed) = p.colour else { return false }
            return cantJudge(lib.customScene(id), speed: speed)
        case .customScene(let q, _):
            return cantJudge(scene(q), speed: nil)
        case .set(let change):
            return change.customScene.map { cantJudge(scene($0), speed: change.speed) } ?? false
        default:
            return false
        }
    }

    /// Why a command is refused for one of the bulb's stored scenes (Custom Mode 1–10), while "Ask
    /// before playing it" is on: it can't be judged, so it may flash. By name or as a preset of
    /// one (with the question, as for a scene that flashes), or a faster speed for the one playing
    /// (just refused: the app holds it too; not with `onlyByName`, as that's judged once the
    /// light's been read).
    static func storedRefusal(_ command: ScriptCommand, fromWatch: Bool, onlyByName: Bool = false,
                              _ model: Model) -> ScriptError? {
        guard Flashing.asks else { return nil }
        func refused(_ id: Int, preset: String? = nil) -> ScriptError {
            ScriptError(code: .refused, message: BulbReasons.stored(Scenes.name(id), preset: preset,
                                                                    fromWatch: fromWatch),
                        question: FlashingQuestion(name: preset ?? Scenes.name(id), unknown: true))
        }
        // The one playing, for a speed alone (once the light's been read): it may flash faster.
        // No faster than it is goes (slower can't make it flash more; with the light's parts
        // maybe at other speeds, than the slowest). With its parts maybe playing other scenes,
        // only the slowest goes, whatever plays.
        func playing(_ speed: Int) -> ScriptError? {
            guard !onlyByName, model.isOn != nil, model.mode == .scene else { return nil }
            if model.partsDiffer == .scenes, speed > ItemLimits.speed.lowerBound {
                return ScriptError(code: .refused,
                                   message: BulbReasons.partsSpeed(fromWatch: fromWatch))
            }
            guard Scenes.isStoredSlot(model.sceneId),
                  Double(speed) > model.speedFloor else { return nil }
            return ScriptError(
                code: .refused,
                message: model.partsSlower(Double(speed))
                    ? BulbReasons.partsSpeed(fromWatch: fromWatch, speeds: true)
                    : BulbReasons.storedSpeed(Scenes.name(model.sceneId), fromWatch: fromWatch))
        }
        switch command {
        case .preset(let q):
            guard let p = find(q, in: model.library.presets, name: { $0.name },
                               id: { $0.id.uuidString }),
                  case .scene(let id, _) = p.colour, Scenes.isStoredSlot(id) else { return nil }
            return refused(id, preset: p.name)
        case .scene(let q, _, _):
            return storedScene(q).map { refused($0.id) }
        case .set(let change):
            if let q = change.scene { return storedScene(q).map { refused($0.id) } }
            guard let speed = change.speed, change.customScene == nil, change.rgbcw == nil,
                  change.temp == nil else { return nil }
            return playing(speed)
        case .speed(let speed):
            return playing(speed)
        default:
            return nil
        }
    }

    /// The custom scene playing, by name, if it flashes at `speed` (and didn't as it is), or
    /// may: one with raw values of its own, at any faster speed (CustomScene.fasterNeedsAsking).
    /// With the light's parts maybe at other speeds, raised from the slowest (Model.speedFloor).
    static func playingFlashes(at speed: Int, _ model: Model) -> String? {
        guard model.mode == .scene, model.sceneId == Scenes.inlineCustom,
              let s = model.knownCustomScene else { return nil }
        return s.fasterNeedsAsking(from: model.speedFloor, to: Double(speed)) ? s.name : nil
    }

    /// The custom scene playing flashes as it is (by its modifier, at the speed it's on): a faster
    /// speed held back for it says so, not "any faster and".
    static func playingAlreadyFlashes(_ model: Model) -> Bool {
        model.knownCustomScene.map { !$0.canBeJudged && $0.knownFast(atSpeed: Int(model.speed)) }
            ?? false
    }

    /// The custom scene playing is known, but how fast it changes the light at `speed` can't be
    /// judged (its raw values, as sent, unless its modifier is known to be fast at that speed):
    /// it may flash.
    static func playingCantJudge(at speed: Int, _ model: Model) -> Bool {
        model.mode == .scene && model.sceneId == Scenes.inlineCustom
            && model.knownCustomScene.map { !$0.judged(atSpeed: speed) } == true
    }

    /// The scene playing, by name ("" for an inline one), if a speed for it can't be judged: not
    /// built in, and not a custom scene setPilot knows (an inline one the console sent, say, or
    /// one stored on the bulb).
    /// Not read yet (still connecting): what plays isn't known, so it can't be judged either.
    /// Nor, while the light's parts may be playing different scenes, whatever the controls show.
    static func playingUnjudged(_ model: Model) -> String? {
        guard model.isOn != nil, model.partsDiffer != .scenes else { return "" }
        guard model.mode == .scene, !Scenes.isBuiltIn(model.sceneId) else { return nil }
        if model.sceneId == Scenes.inlineCustom {
            return model.knownCustomScene == nil ? "" : nil
        }
        return Scenes.name(model.sceneId)
    }

    // MARK: Finding by name

    /// Curly quotes as straight ones (NameMatch, where it's tested).
    static func plainQuotes(_ s: String) -> String { NameMatch.plainQuotes(s) }

    /// By ID, then exact name (ignoring case), then the only name that starts with it (NameMatch).
    static func find<T>(_ query: String, in list: [T], name: (T) -> String?, id: (T) -> String,
                        also: (T) -> [String] = { _ in [] }) -> T? {
        NameMatch.find(query, in: list, name: name, id: id, also: also)
    }

    static func items(_ kind: ScriptList, _ model: Model) -> [ScriptItem] {
        switch kind {
        case .presets: model.library.presets.map { ScriptItem(name: $0.name, id: $0.id.uuidString) }
        // the stored ones too (asked about, or refused, by run)
        case .scenes: Scenes.all.map { ScriptItem(name: $0.name, id: String($0.id)) }
        case .customScenes:
            model.library.customScenes.map { ScriptItem(name: $0.name, id: $0.id.uuidString) }
        // only those it can use
        case .scales:
            model.library.scales(for: model.chosenMAC).filter { $0.range != nil }
                .map { ScriptItem(name: $0.name, id: $0.id.uuidString) }
        case .bulbs:
            model.namedBulbs.map {
                ScriptItem(name: $0.name ?? "Unnamed bulb", id: $0.mac ?? $0.address)
            }
        }
    }
}

