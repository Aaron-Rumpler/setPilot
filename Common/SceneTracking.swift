import Foundation

/// Which of setPilot's custom scenes the bulb is playing, for judging whether a faster speed
/// would make it flash. Every setPilot plays its custom scenes under the one inline ID and WiZ
/// replies carry no request ID, so it fails closed: a scene is known only once the bulb has
/// answered this device's own send of it, and anything that may have set the light elsewhere
/// makes it unknown, and then speeds are held back rather than raised.
///
/// Only the bookkeeping: Model does the sending and reading and tells it what happened, with the
/// time, so it can be played through in tests.
struct SceneTracker {
    /// The custom scene the bulb took, as it was sent (the bulb plays those steps until it's sent
    /// again, however the library's copy is edited since): set only once the app's own send of it
    /// is answered, and cleared as soon as anything else that may set the light goes (the
    /// console's, a broadcast, a light show's cue, another device's change), whatever its outcome.
    /// Nil means not known: an inline scene is then unjudged. Not kept from the last launch:
    /// another device may have played its own inline scene since.
    private(set) var known: CustomScene?
    /// The change whose answer set `known`: its error, no answer or a read-back that differs means
    /// that answer may not have been its own, so the scene isn't known after all.
    private(set) var confirmedBy = 0
    /// The app's own send of a custom scene (as sent), waiting for its answer to confirm it.
    private(set) var awaiting: (ticket: Int, scene: CustomScene)?

    /// When a setPilot was last answered, and last went out (of any kind, first try).
    private(set) var lastPilotAnswer = Date.distantPast
    private(set) var lastPilotSent = Date.distantPast
    /// An earlier setPilot may still answer (changeStarted): this change's first answer may be
    /// its, so a custom scene waits for the next to be confirmed.
    private(set) var lateAnswerPossible = false

    /// Until when a push is taken for the echo of this device's own latest send (its pushes can
    /// trail the read-back, a fade's end say), not a change made elsewhere. Not reads: a read
    /// isn't an echo.
    private(set) var echoUntil = Date.distantPast
    /// The latest change's fade (ms), for its echo once it's read back.
    private(set) var echoFade = 0

    /// Reads still to come that don't need the status line: after refused setPilots (they put
    /// the controls right, leaving the error as the status: one per refusal, as a slider drag can
    /// be refused several times over), and others the user didn't ask for.
    private(set) var quietReads = 0 {
        didSet { refusalReads = min(refusalReads, quietReads) } // none left once they aren't coming
    }
    /// Of those, the ones after a refusal (or a console message the controls don't follow until
    /// it's read): the controls show other than the bulb, so they aren't compared for a change
    /// made elsewhere.
    private(set) var refusalReads = 0

    /// In the background, when it was last awake: a gap means it was suspended.
    private var awakeAt: Date?

    /// What the controls show when a read or push comes, to tell a change made elsewhere.
    struct Controls {
        /// A change of this device's is waiting (its answer or read-back), or values are still to
        /// go (a slider's, coalescing): they'd differ from the bulb's.
        var busy = false
        /// Pushes aren't known to arrive (live updates off, or none seen yet).
        var pushesUnseen = false
        /// The scene shown, nil if the controls aren't in Scene mode.
        var sceneId: Int?
        var speed = 100
        /// A speed owed from while it was off: it hasn't gone.
        var speedOwed = false
        var dimming = 100
        var isOn: Bool?
    }

    // MARK: This device's changes

    /// The custom scene the controls play changed (or none): another one isn't known to play
    /// until it's answered.
    mutating func customSceneChosen(_ id: UUID?) {
        if id != known?.id { known = nil }
    }

    /// A setPilot went out (any kind: retried or not, a cue, the console's, raw text that may be
    /// one): its answer can still come, and would be taken for the next change's.
    mutating func pilotWentOut(at now: Date) {
        lastPilotSent = now
    }

    /// A change of this device's is starting (the controls', or the console's setPilot or
    /// setState). `previousAnswered`: the change before it was answered. `previousTries`: how
    /// many times the last setPilot went. `end`: when this change's tries end.
    mutating func changeStarted(previousAnswered: Bool, previousTries: Int, end: Date,
                                at now: Date) {
        // A setPilot that went lately and hasn't been answered, or one that went more than once
        // and was answered just now: a late answer to it can still come, and would be taken for
        // this one's first (replies carry no ID).
        let unanswered = (!previousAnswered || lastPilotAnswer < lastPilotSent)
            && now.timeIntervalSince(lastPilotSent) < BulbTiming.replyWindow + 1
        let retriedLately = previousTries > 1 && now.timeIntervalSince(lastPilotAnswer) < 1
        lateAnswerPossible = unanswered || retriedLately
        expectEcho(fade: nil, from: end)
    }

    /// The change `ticket`'s setPilot goes out (after changeStarted), with `fade` (ms) if it
    /// takes one. `scene`: the app's own custom scene, as sent: known to play once this is
    /// answered (with "state": false too: taken, it plays once the bulb's switched on). Sent
    /// changed from the copy known to play: not known until it's answered.
    /// `someParts`: it goes to only some of a light's parts (setPilot's `devices`), so the parts
    /// may play different things from now: no scene is known for the light (not this one either)
    /// until one is sent to all of it and answered. A light's parts aren't read one by one, so
    /// one scene for all of it is the only kind that can be known.
    mutating func pilotSent(ticket: Int, scene: CustomScene? = nil, fade: Int? = nil, end: Date,
                            someParts: Bool = false) {
        expectEcho(fade: fade, from: end)
        if someParts {
            unjudge()
        } else if let scene {
            if known != scene { known = nil }
            awaiting = (ticket, scene)
        }
    }

    /// A setPilot answered ok, while `ticket` is the latest change. `first`: the change's first
    /// answer. `forSpeed`: the answer to its scene's speed, sent after, which doesn't say the
    /// scene went. `chosen`: the custom scene the controls play now.
    mutating func pilotAnswered(ticket: Int, success: Bool = true, first: Bool,
                                forSpeed: Bool = false, chosen: UUID?, at now: Date) {
        // The app's own custom scene taken (this change's first answer is its): known to play.
        // If that answer may be a late one to an earlier setPilot, the next is taken for its
        // own instead.
        if let c = awaiting, c.ticket == ticket, success, !forSpeed {
            if first, lateAnswerPossible {
                lateAnswerPossible = false
            } else {
                awaiting = nil
                if chosen == c.scene.id {
                    known = c.scene
                    confirmedBy = ticket
                }
            }
        }
        lastPilotAnswer = now
    }

    /// The bulb refused the latest change's setPilot: its scene isn't known to play, nor one an
    /// earlier answer seemed to confirm. The read that follows puts the controls right, so it
    /// isn't compared.
    mutating func pilotRefused(ticket: Int) {
        if awaiting?.ticket == ticket { awaiting = nil }
        forgetConfirmed(by: ticket)
        refusalReads += 1
        quietReads += 1
    }

    /// The change `ticket` went unanswered (every try, or it couldn't be sent), or wasn't read
    /// back: an answer it seemed to get wasn't its own.
    mutating func notAnswered(ticket: Int) {
        // Nor can a later answer be its: a stray reply to an earlier change would confirm a scene
        // that never went.
        if awaiting?.ticket == ticket { awaiting = nil }
        forgetConfirmed(by: ticket)
    }

    /// The change `ticket` was read back, as sent or not. Its pushes can trail it, but none of its
    /// tries lands after it (its retries were stopped): only its fade, with a moment over, not the
    /// change's whole time. `p`: what was read; `before`: what the controls showed before taking it
    /// (nil if values were still to go); `sent`: the keys this change set, checked as sent instead.
    mutating func readBack(ticket: Int, asSent: Bool, read p: [String: Any] = [:],
                           before c: Controls? = nil,
                           sent: Set<String> = [], at now: Date) {
        // Not as sent: the answer that confirmed its scene may not have been its own.
        if !asSent { forgetConfirmed(by: ticket) }
        // Pushes aren't taken while a change waits, so another device's change meanwhile shows only
        // here: a scene, speed or brightness this change didn't set and the controls didn't show. A
        // change that started a scene sent without a speed plays it at the bulb's own speed, which
        // the controls' old one needn't be, so its speed isn't compared.
        if let c {
            func num(_ k: String) -> Int? { (p[k] as? NSNumber)?.intValue }
            let elsewhere = (!sent.contains("sceneId")
                                 && num("sceneId").map { $0 != (c.sceneId ?? 0) } == true)
                || (!sent.contains("speed") && !sent.contains("sceneId") && !c.speedOwed
                    && c.sceneId != nil && num("speed").map { $0 != c.speed } == true)
                || (!sent.contains("dimming") && num("dimming").map { $0 != c.dimming } == true)
            if elsewhere { unjudge() }
        }
        echoUntil = now.addingTimeInterval(Double(echoFade) / 1000 + 3)
    }

    // MARK: Reads and pushes

    /// A read of the state is going out: `quiet` if it doesn't need the status line (it then
    /// adds to those owed), otherwise asked for, which says so (none owed any more).
    mutating func readSent(quiet: Bool) {
        if quiet { quietReads += 1 } else { quietReads = 0 }
    }

    /// The reads owed aren't coming (unanswered, refused, a fresh connection), or a read that
    /// settles the state goes.
    mutating func readsCancelled() {
        quietReads = 0
    }

    /// A console message went whose effect the controls don't show until it's read: that read
    /// isn't compared, as after a refusal.
    mutating func refusalReadOwed() {
        refusalReads += 1
    }

    /// A read of the state that isn't the latest change's read-back. True if it was a quiet one
    /// (the status line isn't for it).
    @discardableResult
    mutating func read(_ p: [String: Any], controls: Controls, at now: Date) -> Bool {
        guard quietReads > 0 else {
            changedElsewhere(p, push: false, controls, at: now)
            return false
        }
        let afterRefusal = refusalReads > 0
        if afterRefusal { refusalReads -= 1 } // (before quietReads, which caps it)
        quietReads -= 1
        if !afterRefusal { changedElsewhere(p, push: false, controls, at: now) }
        return true
    }

    /// A push from the bulb (syncPilot): it says the light changed. Every push, whichever of a
    /// light's parts it's about (the controls follow only one), and getPilot's answer about a
    /// part they don't follow (the console's, say): that part may play something else.
    mutating func push(_ p: [String: Any], controls: Controls, at now: Date) {
        changedElsewhere(p, push: true, controls, at: now)
    }

    /// A push, or a read that isn't this device's own, while nothing of this device's is waiting
    /// (or still to go) and, for a push, past its own send's echo: one that shows the light
    /// changed (a push says it did) is another device's doing. Every setPilot plays its custom
    /// scenes under the same inline ID, so what plays isn't known from here.
    private mutating func changedElsewhere(_ p: [String: Any], push: Bool, _ c: Controls,
                                           at now: Date) {
        guard !c.busy, !push || now > echoUntil else { return }
        // Pushes not known to arrive: a read is the only sign, and a change alike wouldn't show.
        if !push, c.pushesUnseen { return unjudge() }
        func num(_ k: String) -> Int? { (p[k] as? NSNumber)?.intValue }
        let changed = push || c.sceneId == nil || num("sceneId") != c.sceneId
            // Not a speed owed from while it was off: it hasn't gone.
            || (!c.speedOwed && num("speed").map { $0 != c.speed } == true)
            || num("dimming").map { $0 != c.dimming } == true
            || (p["state"] as? Bool).map { $0 != c.isOn } == true
        if changed { unjudge() }
    }

    // MARK: Elsewhere, and pushes missed

    /// A light show's cue went (sent once, not as a change of the controls'). `setsLight`: it
    /// gives a colour or scene of its own, so not the custom scene played before. Its push isn't
    /// another device's change.
    mutating func lightShowCue(setsLight: Bool, fade: Int?, at now: Date) {
        if setsLight { unjudge() }
        // Whatever it carries, its answer can't be told from an own scene's still awaited.
        awaiting = nil
        expectEcho(fade: fade, from: now)
    }

    /// The console sent something that gives a colour or scene of its own: what plays isn't
    /// judged from now, however it's answered.
    mutating func consoleSetsLight() {
        unjudge()
    }

    /// Connecting (another bulb chosen, or the same one afresh): the previous connection's
    /// answers and reads aren't this one's, and what plays on it isn't known.
    mutating func connecting() {
        quietReads = 0
        unjudge()
    }

    /// Live updates went off (after being on): a change made elsewhere from now wouldn't show.
    mutating func liveUpdatesStopped(wasOn: Bool) {
        if wasOn { pushesMissed() }
    }

    /// Pushes may have been missed (suspended, asleep, a new network, the bulb not answering):
    /// another device's scene with the same speed and brightness wouldn't show in a read, so what
    /// plays isn't known. A send of the app's own still to be answered confirms it as usual.
    mutating func pushesMissed() {
        known = nil
    }

    /// Going into the background, where iOS may suspend the app at any time.
    mutating func enteredBackground(at now: Date) {
        awakeAt = now
    }

    /// Awake in the background (a tick each second while it is): suspended since it was last
    /// (the ticks stopped for over 2.5 s: a shorter gap can't be told from a late tick), pushes
    /// may have been missed. Returns whether they may have been (for PartsAgreement too).
    @discardableResult
    mutating func awake(at now: Date) -> Bool {
        guard let at = awakeAt else { return false }
        awakeAt = now
        guard now.timeIntervalSince(at) > 2.5 else { return false }
        pushesMissed()
        return true
    }

    /// Back in the foreground (after `awake`): no ticks to miss.
    mutating func leftBackground() {
        awakeAt = nil
    }

    // MARK: Speed

    /// Why a faster speed was held back.
    enum Hold: Equatable {
        /// One of the bulb's stored scenes (Custom Mode 1–10): setPilot can't tell
        /// how fast it goes.
        case storedScene
        /// The inline scene isn't known.
        case unknownScene
        /// Any faster and this scene flashes (or, with raw values of its own, any faster at all:
        /// at the speed asked for, it's known to flash).
        case flashes(CustomScene)
        /// How fast this scene changes the light, at the speed asked for, can't be judged (its
        /// raw values): no faster than it is.
        case unjudged(CustomScene)
        /// The light's parts may be playing different scenes (PartsAgreement): a speed goes to
        /// every part, so any but the slowest may be faster for one of them. Also for one scene
        /// at maybe different speeds, where a speed no faster than the controls show is held
        /// only for the parts' sake (a stored or unknown scene, or one with raw values of its
        /// own, whose speed goes only to the slowest then).
        case partsDiffer
    }

    /// A speed for the scene playing (`sceneId`, at `current`) that wouldn't make it flash when it
    /// doesn't as it is, and why it was held back if it was. An inline scene that isn't known can't
    /// be judged: no faster than it is. Nor one stored on the bulb, as scripting and the watch
    /// refuse a faster speed for one, nor a custom scene whose timing can't be judged from its
    /// steps (CustomScene.canBeJudged) once it's playing, whatever its modifier. `starting`: the
    /// custom scene this speed goes with, being sent with it. `withScene`: the speed goes with the
    /// scene being sent. `parts`: how the light's parts may differ (PartsAgreement.difference), the
    /// controls showing one: playing different scenes, any speed but the slowest is held (a speed
    /// goes to every part, and may be faster for one playing what isn't known); the same scene at
    /// different speeds, any speed is judged as one raised from the slowest (held, though no faster
    /// than the controls show, only for the parts' sake: `.partsDiffer`, unless a known scene is
    /// held to its fastest calm speed). Not with a scene being sent, which goes to the same parts
    /// as the speed. Held, it's `current`: nothing goes. A faster speed asked for is never turned
    /// into a slower one than `current`: where the fastest calm speed is below it, it's held.
    func allowedSpeed(_ new: Double, current: Double, sceneId: Int, starting: CustomScene? = nil,
                      withScene: Bool = false,
                      parts: PartsAgreement.Difference = .alike) -> (speed: Double, held: Hold?) {
        let slowest = Double(ItemLimits.speed.lowerBound)
        let differ = withScene ? PartsAgreement.Difference.alike : parts
        if differ == .scenes {
            guard new > slowest else { return (new, nil) } // the slowest can't make any part faster
            return (current, .partsDiffer)
        }
        // What it's raised from: on some part, maybe the slowest.
        let from = differ == .speeds ? min(current, slowest) : current
        // No faster than the controls show, yet held: only because a part may be slower.
        let forParts = differ == .speeds && new <= current
        if Scenes.isStoredSlot(sceneId), !withScene {
            guard new > from else { return (new, nil) } // slower can't make it flash more
            return (current, forParts ? .partsDiffer : .storedScene)
        }
        guard sceneId == Scenes.inlineCustom else { return (new, nil) }
        guard let scene = starting ?? known else {
            guard new > from else { return (new, nil) }
            return (current, forParts ? .partsDiffer : .unknownScene)
        }
        guard new > from else { return (new, nil) } // slower can't make it flash more
        // Raw values of its own: playing, no faster than it is, even with a modifier known to be
        // fast (it may play faster in ways not known). Said as flashing where it's known to at
        // the new speed, else as one that may. Being started with this speed, it's asked about.
        guard scene.canBeJudged else {
            guard !withScene else { return (new, nil) }
            if forParts { return (current, .partsDiffer) }
            return (current,
                    scene.knownFast(atSpeed: Int(new)) ? .flashes(scene) : .unjudged(scene))
        }
        guard scene.fasterNeedsAsking(from: from, to: new) else { return (new, nil) }
        // As fast as it doesn't flash (on every part, from the slowest), else held where it is.
        guard let fastest = stride(from: Int(new), through: Int(from), by: -1)
                  .first(where: { !scene.flashes(atSpeed: $0) }),
              new <= current || Double(fastest) >= current else {
            return (current, .flashes(scene))
        }
        return (Double(fastest), .flashes(scene))
    }

    /// A speed owed from while the light was off (judged when it was set, against what was known
    /// then), judged again as it's about to go, for the parts as they may differ now: another
    /// part's update while the light was off doesn't switch the controls on, so it doesn't clear
    /// the speed owed, as an update that does would. The controls show it, so it's judged as
    /// raised from there: with the parts alike, it goes as it always has. Nil: none goes (held
    /// where it is, it would still change the other parts). Else the speed that goes (a known
    /// scene's fastest calm speed, say), with why it isn't the one owed, if it isn't.
    func owedSpeed(_ owed: Double, sceneId: Int,
                   parts: PartsAgreement.Difference) -> (speed: Double?, held: Hold?) {
        let (speed, held) = allowedSpeed(owed, current: owed, sceneId: sceneId, parts: parts)
        return (held != nil && speed == owed ? nil : speed, held)
    }

    // MARK: Private

    /// Something that may set the light went out other than the app's own colour or scene: what
    /// plays isn't known until the app's next one is answered.
    private mutating func unjudge() {
        known = nil
        awaiting = nil
    }

    /// That change's answer may not have been its own: the scene it confirmed isn't known.
    private mutating func forgetConfirmed(by t: Int) {
        if confirmedBy == t, known != nil { known = nil }
    }

    private mutating func expectEcho(fade: Int?, from start: Date) {
        echoFade = max(fade ?? 0, 0)
        echoUntil = max(echoUntil, start.addingTimeInterval(Double(echoFade) / 1000 + 3))
    }
}

/// Whether the parts of a light with several (each separately addressable, as setPilot's
/// `devices` picks them) may be playing different scenes, or one scene at different speeds. The
/// controls show one part, and a speed (or a scene sent without one) goes to every part it's sent
/// to, so what's judged from the controls may not be what another part would play. Fails closed,
/// as SceneTracker: anything that may have made the parts differ sets it, and it's cleared only by
/// setPilot's own change to every part, read back as sent, by every part being heard to agree
/// since, or by the light turning out to be of one part. Model keeps it for the light (by its
/// MAC) until then, from one launch, or one bulb chosen, to the next.
///
/// A light known, or seen, to have several parts (`severalParts`, kept for it too) may also have
/// been changed unheard: from the start (each connection), and whenever updates may have been
/// missed, its parts may differ until they're known to agree. A light with no sign of more than
/// one part (a bulb) starts as it was kept.
///
/// Only the bookkeeping: Model tells it what went and what was heard, so it can be tested.
struct PartsAgreement: Equatable {
    /// How the parts may differ, from not at all to the most.
    enum Difference: Int, Comparable {
        /// No sign they differ.
        case alike
        /// The same scene (or colour) on every part, maybe at different speeds.
        case speeds
        /// Different scenes or colours, so maybe at different speeds too.
        case scenes

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// What a part said it plays: its scene (0 for none: a colour) and its speed, if it said.
    struct Said: Equatable {
        var scene: Int
        var speed: Int?

        init(scene: Int, speed: Int? = nil) {
            self.scene = scene
            self.speed = speed
        }

        /// From a push or getPilot's answer (a number no light sends counts as none).
        init(_ p: [String: Any]) {
            func num(_ k: String) -> Int? {
                guard let v = (p[k] as? NSNumber)?.doubleValue, v.isFinite,
                      abs(v) < 100_000 else { return nil }
                return Int(v)
            }
            self.init(scene: p["schdPsetId"] != nil ? Scenes.rhythm : num("sceneId") ?? 0,
                      speed: num("speed"))
        }
    }

    /// Set by anything that may have made the parts differ, and cleared only once they're known to
    /// agree. What Model keeps for the light.
    private(set) var kept: Difference
    /// What each part (by its number, 0 the first) said last on this connection, since anything
    /// went that may have changed it.
    private(set) var said: [Int: Said] = [:]
    /// The light's layout says it has one part: there's nothing to differ.
    private(set) var onePart = false
    /// The light is known, or has been seen, to have more than one part: its layout said so, or
    /// an update came about a part other than the first (or one that can't be told). What Model
    /// keeps for the light with `kept`, until its layout says it has one part.
    private(set) var severalParts = false

    /// The start of a connection to the light, with what's kept for it (from an earlier launch, or
    /// connection; nothing for a light not known yet). One of several parts may have been changed
    /// unheard since: they may differ.
    init(kept: Difference = .alike, severalParts: Bool = false) {
        self.kept = kept
        if severalParts { sawSeveralParts(start: true) }
    }

    /// How the parts may differ, for judging what plays.
    var difference: Difference { onePart ? .alike : kept }

    /// How what the parts said differs.
    static func difference(_ said: [Said]) -> Difference {
        guard let first = said.first else { return .alike }
        if said.contains(where: { $0.scene != first.scene }) { return .scenes }
        return Set(said.compactMap(\.speed)).count > 1 ? .speeds : .alike
    }

    /// What's kept for the light (`stored`, from an earlier launch), learnt once this connection
    /// knows which light it is: at least as different as that, and of several parts if it was.
    /// Not once its layout says it has one part.
    mutating func keep(_ stored: PartsAgreement) {
        guard !onePart else { return }
        kept = max(kept, stored.kept)
        if stored.severalParts { sawSeveralParts(start: true) }
    }

    /// A push, or getPilot's answer, about part `part` (nil: one that can't be told, a `devices`
    /// that isn't one part's), of a light of `parts` (nil if not known). Unlike another part's
    /// latest, the parts differ; every part heard from since anything went, and all alike, they
    /// agree (even if they were kept as differing). About another part than the first, the light
    /// has several. Only what a part itself said counts towards every part being heard.
    mutating func heard(_ p: [String: Any], part: Int?, parts: Int?) {
        guard !onePart else { return }
        if part != 0 { sawSeveralParts() }
        guard let part else {
            kept = .scenes // about some part, saying who knows what
            return
        }
        said[part] = Said(p)
        let now = Self.difference(Array(said.values))
        kept = max(kept, now)
        if now == .alike, let parts, parts > 1, (0..<parts).allSatisfy({ said[$0] != nil }) {
            kept = .alike
        }
    }

    /// A scene or colour (`light`), or a speed, went (setPilot's own, the console's, a light
    /// show's), to only `some` of the light's parts, or to every one. What they said before isn't
    /// what they play now. To some, the rest play what they did: they may differ.
    mutating func sent(light: Bool, speed: Bool, some: Bool) {
        guard light || speed else { return }
        said = [:]
        guard some, !onePart else { return }
        kept = max(kept, light ? .scenes : .speeds)
    }

    /// An update about another part (`p`) than the controls follow, compared with what they show
    /// (`shown`), while nothing's been heard of the part they follow since anything went: unlike,
    /// the parts may differ. The controls may be out of date (updates missed, the console's
    /// change), so they never stand in for that part: alike, nothing changes, and they don't
    /// count towards every part being heard alike.
    mutating func compare(_ p: [String: Any], withShown shown: [String: Any]) {
        guard !onePart else { return }
        kept = max(kept, Self.difference([Said(shown), Said(p)]))
    }

    /// setPilot's own change to every part, read back as sent: with a scene or colour (`light`),
    /// they play the same one (each at its own speed, unless a speed alone went too: a speed sent
    /// with a scene may be dropped); a speed alone, the same speed (not the same scene).
    mutating func readBack(light: Bool, speed: Bool) {
        if light, speed {
            kept = .alike
        } else if light {
            kept = min(kept, .speeds)
        } else if speed, kept == .speeds {
            kept = .alike
        }
    }

    /// The light's layout was read (`parts`: how many parts it has, nil if it didn't say). Of one
    /// part, nothing can differ, and nothing's kept (nor that it has several). Of several, they
    /// may differ, as when the light is first seen to have them, and what was heard of parts it
    /// hasn't got is dropped.
    mutating func layout(parts: Int?) {
        onePart = parts == 1
        if onePart {
            kept = .alike
            said = [:]
            severalParts = false
        } else if let parts, parts > 1 {
            said = said.filter { $0.key < parts }
            sawSeveralParts()
        }
    }

    /// Updates may have been missed (suspended, asleep, a new network, live updates gone off),
    /// as SceneTracker.pushesMissed: what the parts said may have changed unheard, and on a light
    /// of several, one of them may have been changed.
    mutating func pushesMissed() {
        said = [:]
        if severalParts, !onePart { kept = max(kept, .scenes) }
    }

    /// Known, or seen, to have several parts (`start`: a light kept as having them, as this
    /// connection starts): when that's new, or at the start, any of them may play something else,
    /// not yet heard. (Not again for each update from another part: those are compared.)
    private mutating func sawSeveralParts(start: Bool = false) {
        guard !onePart, start || !severalParts else { return }
        severalParts = true
        kept = max(kept, .scenes)
    }
}
