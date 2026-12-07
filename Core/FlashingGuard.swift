import SwiftUI

/// Asks before playing a custom scene or light show that flashes quickly (Flashing), from the
/// places a person starts one: Play on a scene, a preset of one, the light show's Play. The
/// question comes up in the window it was asked from; "Don't Ask Again" turns the question off
/// (Settings turns it back on), leaving the note on the scene or show.
struct ConfirmFlashing {
    /// With no guard to ask (a view outside every `flashingGuard`): one that flashes doesn't go
    /// unasked.
    fileprivate var run: (_ name: String, _ flashes: Bool, _ unknown: Bool, _ unparsed: Bool,
                          _ action: @escaping () -> Void) -> Void = { _, flashes, _, _, action in
        if !flashes || !Flashing.asks { action() }
    }

    /// `unknown`: it can't be judged (one of the bulb's stored scenes), so it's asked about as one
    /// that may flash. `unparsed`: with `unknown`, the console's text that setPilot can't read
    /// (there may be no scene in it at all).
    func callAsFunction(_ name: String, flashes: Bool, unknown: Bool = false,
                        unparsed: Bool = false, _ action: @escaping () -> Void) {
        run(name, flashes, unknown, unparsed, action)
    }
}

private struct ConfirmFlashingKey: EnvironmentKey {
    static let defaultValue = ConfirmFlashing()
}

extension EnvironmentValues {
    var confirmFlashing: ConfirmFlashing {
        get { self[ConfirmFlashingKey.self] }
        set { self[ConfirmFlashingKey.self] = newValue }
    }
}

/// A scene or preset started from outside the app's windows (Spotlight) that flashes: asked about
/// in the main window (the one guard given `outside`).
@MainActor @Observable
final class FlashingRequests {
    static let shared = FlashingRequests()
    struct Request {
        let id = UUID()
        let name: String
        var unknown = false
        var unparsed = false
        /// What's asked about (a preset's ID), if it's to be asked only once while it waits.
        var key: String?
        let action: () -> Void
    }
    /// Waiting to be asked about, in turn (a second may come before the first is taken).
    var requests: [Request] = []

    /// `key`: as for Request; one already waiting with it isn't asked again (a link
    /// fired in a loop).
    func ask(_ name: String, unknown: Bool = false, unparsed: Bool = false, key: String? = nil,
             _ action: @escaping () -> Void) {
        if key == nil || !requests.contains(where: { $0.key == key }) {
            requests.append(Request(name: name, unknown: unknown, unparsed: unparsed, key: key,
                                    action: action))
        }
        #if os(macOS)
        HandoffRouter.shared.open(.controls) // the main window, where it's asked
        #endif
    }
}

extension Flashing {
    /// Whether flashing scenes are asked about before they play.
    static var asks: Bool { UserDefaults.standard.object(forKey: askKey) as? Bool ?? true }
}

extension View {
    /// Where the question about flashing light is asked, for the views inside; with `outside`,
    /// also for scenes started from outside the app (FlashingRequests).
    /// `elsewhere`: a place that can't show the question (the Mac's menu bar panel) hands it to
    /// the main window.
    func flashingGuard(outside: Bool = false, elsewhere: Bool = false) -> some View {
        modifier(FlashingGuard(outside: outside, elsewhere: elsewhere))
    }
}

private struct FlashingGuard: ViewModifier {
    let outside: Bool
    let elsewhere: Bool
    @AppStorage(Flashing.askKey) private var asks = true
    @State private var pending: Pending?
    /// The question, kept while it closes (pending is cleared first).
    @State private var shown = Pending(name: "", action: {})

    struct Pending {
        let name: String
        var unknown = false
        var unparsed = false
        var key: String? // as for FlashingRequests.Request
        let action: () -> Void
    }

    /// The question's title: the scene by name, or with none (the console's
    /// inline scene) just this.
    private func title(_ p: Pending) -> String {
        if p.unparsed { return "This message may make the light flash quickly" }
        return Flashing.questionTitle(p.name, unknown: p.unknown)
    }

    /// One question at a time: another asked meanwhile waits its turn.
    @State private var waiting: [Pending] = []

    private func ask(_ p: Pending) {
        // The same preset asked about already, and not yet answered: once is enough.
        if let key = p.key, pending?.key == key || waiting.contains(where: { $0.key == key }) {
            return
        }
        if pending == nil { pending = p } else { waiting.append(p) }
    }

    private func next() {
        // Not asking any more ("Don't Ask Again"): the others asked meanwhile just go.
        guard asks else {
            let all = waiting
            waiting = []
            return all.forEach { $0.action() }
        }
        guard !waiting.isEmpty else { return }
        let p = waiting.removeFirst()
        DispatchQueue.main.async { // once this alert has gone
            // Another asked in the moment between: this one's still first.
            if pending == nil { pending = p } else { waiting.insert(p, at: 0) }
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.confirmFlashing,
                         ConfirmFlashing { name, flashes, unknown, unparsed, action in
                guard asks && flashes else { return action() }
                if elsewhere {
                    FlashingRequests.shared.ask(name, unknown: unknown, unparsed: unparsed, action)
                } else {
                    ask(Pending(name: name, unknown: unknown, unparsed: unparsed, action: action))
                }
            })
            .onChange(of: pending?.name) { if let p = pending { shown = p } }
            .onChange(of: FlashingRequests.shared.requests.map(\.id), initial: true) {
                guard outside, !FlashingRequests.shared.requests.isEmpty else { return }
                let all = FlashingRequests.shared.requests
                FlashingRequests.shared.requests = []
                for r in all {
                    if asks {
                        ask(Pending(name: r.name, unknown: r.unknown, unparsed: r.unparsed,
                                    key: r.key, action: r.action))
                    } else { r.action() }
                }
            }
            .alert(title(pending ?? shown),
                   isPresented: Binding(get: { pending != nil },
                                        set: { if !$0 { pending = nil; next() } }),
                   presenting: pending) { p in
                Button("Play") { p.action() }
                Button("Play, and Don't Ask Again") {
                    asks = false
                    p.action()
                }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text(p.unparsed
                     ? "setPilot can't read this message, so it can't tell whether it makes the light flash. Take care if you, or anyone who'll see it, is sensitive to flashing light."
                     : Flashing.questionMessage(unknown: p.unknown))
            }
    }
}

extension Preset {
    /// The same light (a favourite starred meanwhile doesn't count as a change).
    func sameLight(as other: Preset) -> Bool { colour == other.colour && dimming == other.dimming }
}

extension Model {
    /// Whether a custom scene flashes as it would play: at `speed`, or with none given, the
    /// speed the bulb's on (as fast as it may go: at least as timed). As it's sent (`played`):
    /// with Advanced Light Options off, without its raw values.
    func flashes(_ scene: CustomScene, speed: Int? = nil) -> Bool {
        // At least the speed the bulb's on (and as timed): a scene's own speed follows it, so it
        // plays at the bulb's until then.
        scene.played().flashes(atSpeed: max(speed ?? 0, flashingSpeed))
    }

    /// Whether how fast a custom scene changes the light can't be judged as it would play (one
    /// with raw values of its own, while they're sent, unless its modifier is known to be fast),
    /// at `speed` as `flashes` takes it: it may flash, and is asked about as such.
    func cantJudge(_ scene: CustomScene?, speed: Int? = nil) -> Bool {
        scene.map { !$0.played().judged(atSpeed: max(speed ?? 0, flashingSpeed)) } ?? false
    }

    /// The same for a colour: one of the bulb's stored scenes, or a custom scene
    /// that can't be judged.
    func cantJudge(_ colour: LightColour?) -> Bool {
        guard let colour else { return false }
        // At its own speed, if it has one (as `flashes` judges it).
        var speed: Int?
        if case let .custom(_, own) = colour { speed = own }
        return colour.isStoredScene || cantJudge(library.customSceneOf(colour), speed: speed)
    }

    /// The speed something with no speed of its own is judged at for flashing: the bulb's (at
    /// least as timed); not read yet (just launched, by a quick action say), or with the light's
    /// parts maybe playing different scenes or speeds (partsDiffer), the fastest.
    var flashingSpeed: Int {
        isOn == nil || partsDiffer != .alike ? ItemLimits.speed.upperBound : max(100, Int(speed))
    }

    /// Plays a custom scene that was asked about: only as it was then (not edited or deleted
    /// meanwhile; the Mac's menu bar panel asks in the main window, others stay usable). `speed`:
    /// the one asked about (the editor's Play on Bulb asks at 100); nil, the speed as it is.
    func playAsked(_ scene: CustomScene, speed: Int? = nil) {
        guard library.customScene(scene.id) == scene else {
            say("“\(scene.name)” was changed or deleted while being asked about; start it again")
            return
        }
        _ = playCustom(scene, speed: speed)
    }

    /// Whether a preset is the light it was when asked about (its scene too, if it's one).
    func unchanged(_ now: Preset?, asked: Preset, scene: CustomScene?) -> Bool {
        guard let now, now.sameLight(as: asked) else { return false }
        return library.customSceneOf(now.colour) == scene
    }

    /// Whether a colour plays a custom scene that flashes (at its own speed, if it has one), or
    /// one of the bulb's stored scenes (which can't be judged, so counts).
    func flashes(_ colour: LightColour?) -> Bool {
        if colour?.isStoredScene == true { return true }
        guard case let .custom(id, speed)? = colour,
              let scene = library.customScene(id) else { return false }
        return flashes(scene, speed: speed)
    }

    /// Whether a preset is asked about before it plays (one of a custom scene that flashes).
    func asksFirst(_ preset: Preset) -> Bool {
        Flashing.asks && flashes(preset.colour)
    }

    /// A preset a person started from a menu or a quick action: asked about first, in the main
    /// window, if it flashes; applied at once otherwise.
    func applyAsking(_ preset: Preset) {
        if asksFirst(preset) {
            let scene = library.customSceneOf(preset.colour)
            // Once confirmed, through the shared runner: it waits for the bulb if need be (a quick
            // action that launched the app), and the status says why if it doesn't go.
            FlashingRequests.shared.ask(preset.name, unknown: cantJudge(preset.colour),
                                        key: preset.id.uuidString) { [self] in
                // What was asked about: not a preset edited or deleted meanwhile.
                guard unchanged(library.presets.first(where: { $0.id == preset.id }), asked: preset,
                                scene: scene) else {
                    say("“\(preset.name)” was changed or deleted while being asked about; start it again")
                    return
                }
                // And again just before it goes: it may wait its turn, or for the bulb.
                Task {
                    let mark = actionMark
                    let run = await Scripting.run(.preset(preset.id.uuidString), confirmed: true,
                                                  askedAbout: .preset(preset, scene: scene),
                                                  on: self)
                    if let error = run.error {
                        report(BulbReasons.statusLine(error.message), since: mark)
                    }
                }
            }
        } else {
            _ = apply(preset)
        }
    }
}
