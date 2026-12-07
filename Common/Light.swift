import Foundation

/// The ways of setting colour. Custom CCT is setPilot's: a kelvin value turned into RGBCW through
/// one of your scales (the bulb only takes custom CCT tables from the cloud). The controls show it
/// as a scale under Temperature (`ModeChoice`). The raw values are stored, so they mustn't change.
enum Mode: String, CaseIterable, Identifiable, Codable, Sendable {
    case rgbcw = "RGBCW", temp = "Temperature", custom = "Custom CCT", scene = "Scene"
    var id: Self { self }

    var choice: ModeChoice {
        switch self {
        case .rgbcw: .rgbcw
        case .temp, .custom: .temperature
        case .scene: .scenes
        }
    }
}

/// The modes as every control shows them, by these names: Temperature covers both the bulb's
/// own colour temperature and your CCT scales (picked with its CCT Scale control).
enum ModeChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case rgbcw = "RGBCW", temperature = "Temperature", scenes = "Scenes"
    var id: Self { self }
}

/// What a setPilot can change, as the controls see it.
enum PilotField: String, Codable, Sendable { case colour, dimming, speed }

struct WizScene: Identifiable, Sendable {
    let id: Int
    let name: String
}

enum Scenes {
    static let all: [WizScene] = {
        var s: [Int: String] = [
            1: "Ocean", 2: "Romance", 3: "Sunset", 4: "Party", 5: "Fireplace", 6: "Cozy",
            7: "Forest", 8: "Pastel colors", 9: "Wake-up", 10: "Bedtime", 11: "Warm white",
            12: "Daylight", 13: "Cool white", 14: "Night light", 15: "Focus", 16: "Relax",
            17: "True colors", 18: "TV time", 19: "Plantgrowth", 20: "Spring", 21: "Summer",
            22: "Fall", 23: "Deep dive", 24: "Jungle", 25: "Mojito", 26: "Club",
            27: "Christmas", 28: "Halloween", 29: "Candlelight", 30: "Golden white",
            31: "Pulse", 32: "Steampunk", 33: "Diwali", 34: "White", 35: "Alarm",
            36: "Snowy sky", 40: "Dim-to-warm",
        ]
        for i in 1...10 { s[255 + i] = "Custom Mode \(i)" }
        return s.map { WizScene(id: $0.key, name: $0.value) }.sorted { $0.id < $1.id }
    }()

    static func isKnown(_ id: Int) -> Bool { all.contains { $0.id == id } }

    /// The bulb's stored scenes (Custom Mode 1–10): whatever the WiZ app saved in them, which
    /// nothing here can judge for flashing, so they're asked about as ones that may flash
    /// (FlashingGuard, the watch, Shortcuts), or refused where that can't be (links, the CLI,
    /// AppleScript), while "Ask before playing it" is on; with it off, they play as any scene.
    static func isStoredSlot(_ id: Int) -> Bool { (256...265).contains(id) }

    /// One of the scenes built into the bulb (`all`, less the stored slots), which plays as its
    /// firmware has it. Any other ID sent without a scene of its own (`elm`) plays whatever the
    /// bulb keeps under it (a stored scene, or the inline one last sent), which can't be judged.
    static func isBuiltIn(_ id: Int) -> Bool { isKnown(id) && !isStoredSlot(id) }

    /// What the bulb may report that isn't a scene you can set: pywizlight's 1000 for Rhythm
    /// (schdPsetId), or an ID newer than this list.
    static func name(_ id: Int) -> String {
        if id == inlineCustom { return "Custom scene" }
        return all.first { $0.id == id }?.name ?? (id == rhythm ? "Rhythm" : "Scene \(id)")
    }

    static let rhythm = 1000

    /// The scene ID setPilot's own custom scenes play as. They're sent inline with `setPilot`
    /// (`sceneId` + `elm`), which uses the bulb's scratch slot, so nothing stored on the bulb is
    /// touched. It has to be above 255 and not one of the stored customs (256–265), which would
    /// win over the inline definition.
    static let inlineCustom = 300

    /// The first keyframe of each baked scene (decoded from firmware 1.38.0), for swatches.
    static func swatch(_ id: Int) -> RGB? {
        if let k = sceneKelvin[id] { return ColourTemperature.rgb(kelvin: k) }
        guard let c = sceneColour[id] else { return nil }
        return LightColour.rgbcw(r: c[0], g: c[1], b: c[2], c: c[4], w: c[3]).swatch
    }

    private static let sceneKelvin: [Int: Double] =
        [11: 2700, 12: 4200, 13: 6500, 34: 4200, 40: 4200]
    /// R, G, B, warm, cool.
    private static let sceneColour: [Int: [Int]] = [
        1: [8, 255, 107, 0, 0], 2: [255, 20, 60, 0, 0], 3: [200, 0, 0, 20, 0], 4: [255, 0, 0, 0, 0],
        5: [255, 135, 0, 1, 0], 6: [255, 0, 0, 200, 0], 7: [0, 100, 0, 100, 0],
        8: [255, 0, 0, 80, 0], 9: [30, 0, 0, 0, 5], 10: [255, 60, 0, 125, 0], 14: [2, 0, 0, 5, 0],
        15: [230, 230, 0, 0, 240], 16: [90, 0, 90, 150, 0], 17: [255, 64, 0, 255, 0],
        18: [0, 0, 55, 5, 0], 19: [255, 0, 255, 120, 0], 20: [255, 202, 253, 0, 0],
        21: [255, 215, 0, 120, 0], 22: [255, 15, 0, 60, 0], 23: [8, 3, 255, 0, 0],
        24: [50, 255, 0, 0, 0], 25: [0, 255, 0, 0, 100], 26: [255, 80, 0, 5, 0],
        27: [0, 205, 0, 0, 0], 28: [255, 200, 0, 8, 0], 29: [155, 60, 0, 42, 0],
        30: [0, 0, 0, 255, 0], 31: [0, 0, 0, 255, 0], 32: [80, 0, 0, 165, 0],
        33: [255, 90, 0, 120, 0], 35: [0, 0, 0, 255, 255], 36: [0, 190, 225, 0, 130],
    ]
}

/// A colour as the bulb takes it: raw channels, a colour temperature, a baked scene, or one of
/// setPilot's custom scenes.
enum LightColour: Codable, Hashable, Sendable {
    case rgbcw(r: Int, g: Int, b: Int, c: Int, w: Int)
    case temp(Int)
    case scene(id: Int, speed: Int?)
    case custom(UUID, speed: Int?)
    /// A kelvin value on one of your CCT scales.
    case customCCT(scale: UUID, kelvin: Int)

    var isScene: Bool {
        switch self {
        case .scene, .custom: true
        default: false
        }
    }

    /// One of the bulb's stored scenes, which can't be judged for flashing.
    var isStoredScene: Bool {
        if case .scene(let id, _) = self { return Scenes.isStoredSlot(id) }
        return false
    }

    /// A rough idea of the colour, for swatches: the LEDs as sRGB primaries plus the whites'
    /// colour temperatures, with red, green and blue boosted ×4 when a white is lit, as the
    /// firmware does. Not a measurement.
    var swatch: RGB? {
        switch self {
        case let .rgbcw(r, g, b, c, w):
            func lin(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            // (as Doubles: no sum of Ints to overflow)
            let boost = Double(c) + Double(w) > 0 ? 4.0 : 1.0
            let cool = ColourTemperature.rgb(kelvin: 6500),
                warm = ColourTemperature.rgb(kelvin: 2700)
            let cw = Double(c), ww = Double(w)
            var mix = [Double(r) * boost, Double(g) * boost, Double(b) * boost]
            for (i, k) in [\RGB.r, \RGB.g, \RGB.b].enumerated() {
                mix[i] += cw * lin(cool[keyPath: k]) + ww * lin(warm[keyPath: k])
            }
            guard let peak = mix.max(), peak > 0 else { return nil }
            func enc(_ v: Double) -> Double {
                v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            }
            return RGB(r: enc(mix[0] / peak), g: enc(mix[1] / peak), b: enc(mix[2] / peak))
        case let .temp(k):
            return ColourTemperature.rgb(kelvin: Double(k))
        case let .scene(id, _):
            return Scenes.swatch(id)
        case .custom:
            return nil
        case let .customCCT(_, k):
            return ColourTemperature.rgb(kelvin: Double(k))
        }
    }
}

/// The ranges a library item's numbers are kept to when it's read (from a file, a link, iCloud,
/// the watch, or what's stored here), as the editors keep them. An item made elsewhere can then
/// never hold a number that makes the app trap or hang (a channel near Int.max, say).
/// A custom scene step's hold and fade have no upper limit, only a lower one (0 ms): whatever
/// works with them takes any Int (Doubles for the flashing judgement, as Ints in `elm`).
enum ItemLimits {
    static let channel = 0...255
    static let kelvin = 500...20_000
    static let percent = 0...100
    static let speed = 10...200
    /// The most points a CCT scale has: the editor makes up to this many, and a scale read with
    /// more keeps its first ones, so the scale's maths (each kelvin against the points) stays
    /// small.
    static let scalePoints = 256
}

/// A script's numbers that are wrong whatever the light: each check gives what's said about one
/// out of range, or nil. Checked before a command waits for the bulb, and again as it goes.
enum ScriptRanges {
    static func brightness(_ level: Int) -> String? {
        (1...100).contains(level) ? nil : "Brightness is 1–100."
    }

    /// A step for brighter or dimmer.
    static func step(_ step: Int) -> String? {
        step != 0 && (-100...100).contains(step) ? nil : "The step is −100 to 100, and not 0."
    }

    /// r, g, b, and optionally c and w.
    static func colour(_ values: [Int]) -> String? {
        guard (3...5).contains(values.count) else {
            return "A colour is r, g, b, and optionally c and w."
        }
        guard values.allSatisfy({ ItemLimits.channel.contains($0) }) else {
            return "Each channel is \(ItemLimits.channel.lowerBound)–\(ItemLimits.channel.upperBound)."
        }
        guard values.contains(where: { $0 > 0 }) else {
            return "At least one channel has to be above 0 (the bulb refuses all zeros)."
        }
        return nil
    }
}

extension ClosedRange {
    /// `value`, kept within the range.
    func clamp(_ value: Bound) -> Bound { Swift.min(Swift.max(value, lowerBound), upperBound) }
}

extension ClosedRange where Bound == Int {
    /// The same range in Doubles, for a slider.
    var asDouble: ClosedRange<Double> { Double(lowerBound)...Double(upperBound) }
}

extension LightColour {
    /// The same, with its numbers kept to ItemLimits.
    var inRange: LightColour {
        let ch = ItemLimits.channel, k = ItemLimits.kelvin, sp = ItemLimits.speed
        switch self {
        case let .rgbcw(r, g, b, c, w):
            return .rgbcw(r: ch.clamp(r), g: ch.clamp(g), b: ch.clamp(b), c: ch.clamp(c),
                          w: ch.clamp(w))
        case let .temp(t):
            return .temp(k.clamp(t))
        case let .scene(id, speed):
            return .scene(id: id, speed: speed.map { sp.clamp($0) })
        case let .custom(id, speed):
            return .custom(id, speed: speed.map { sp.clamp($0) })
        case let .customCCT(scale, kelvin):
            return .customCCT(scale: scale, kelvin: k.clamp(kelvin))
        }
    }

    /// The same cases, for the stored format as it's always been (synthesised), read before the
    /// numbers are kept in range.
    private enum Stored: Codable {
        case rgbcw(r: Int, g: Int, b: Int, c: Int, w: Int)
        case temp(Int)
        case scene(id: Int, speed: Int?)
        case custom(UUID, speed: Int?)
        case customCCT(scale: UUID, kelvin: Int)
    }

    init(from decoder: Decoder) throws {
        let stored = try Stored(from: decoder)
        let read: LightColour = switch stored {
        case let .rgbcw(r, g, b, c, w): .rgbcw(r: r, g: g, b: b, c: c, w: w)
        case let .temp(k): .temp(k)
        case let .scene(id, speed): .scene(id: id, speed: speed)
        case let .custom(id, speed): .custom(id, speed: speed)
        case let .customCCT(scale, kelvin): .customCCT(scale: scale, kelvin: kelvin)
        }
        self = read.inRange
    }
}

/// A change to send in one setPilot: any of colour, brightness and power, with a fade time
/// (`trans`, ms; nil for the bulb's own). Switching off, the bulb has so far used its own
/// fade-out whatever `trans` says (it's sent anyway, in case that changes).
struct LightChange: Codable, Hashable, Sendable {
    var colour: LightColour? = nil
    var dimming: Int? = nil
    /// true switches on, false off, nil leaves it.
    var power: Bool? = nil
    var fade: Int? = nil
}

/// Settings › Advanced Light Options (off by default): a raw value for any of elm's numbers in
/// the custom scene editor, and the parts setPilot's changes go to (`devices`) in the Device
/// panel, for lights with patterns of their own (multi-zone strings, say). They're sent only
/// while it's on (CustomScene.played, Model.devicesOverride): off, everything sends what it
/// always has.
enum AdvancedLight {
    static let key = "advancedLightOptions"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    /// The setting, as Settings labels it.
    #if os(macOS)
    static let settingName = "Advanced light options"
    #else
    static let settingName = "Advanced Light Options"
    #endif

    /// The parts setPilot's own changes go to, as setPilot's `devices`: those `chosen` in the
    /// Device panel while the option's `on`; otherwise nil, every part (`devices` left out).
    static func sentParts(_ chosen: Int?, on: Bool = AdvancedLight.isOn) -> Int? {
        on ? chosen : nil
    }

    /// One of setPilot's own setPilots (not the console's, which go as typed) going to `parts`
    /// (`sentParts`) as `devices`, unless it has one already. Nil parts: as it is.
    static func addressed(_ params: [String: Any], parts: Int?) -> [String: Any] {
        guard let parts, params["devices"] == nil else { return params }
        var p = params
        p["devices"] = parts
        return p
    }

    /// getPilot's params for the controls' reads while setPilot's changes go to `parts`
    /// (`sentParts`): the part they follow (`trackedPart`), by its number, as getPilot takes it
    /// (it answers with that part's mask). None otherwise, as always.
    static func pilotRead(parts: Int?) -> [String: Any] {
        guard let parts else { return [:] }
        return ["devices": trackedPart(parts)]
    }

    /// While the option's `on`, a custom scene's setPilot (one with an `elm`) carries a speed too
    /// (unless it has one): a multi-zone light left at speed 0 plays any scene in a way of its
    /// own, from a random step, whatever its modifier. `speed` kept to 10–200, so never 0.
    static func withSceneSpeed(_ params: [String: Any], speed: Int,
                               on: Bool = AdvancedLight.isOn) -> [String: Any] {
        guard on, params["elm"] != nil, params["speed"] == nil else { return params }
        var p = params
        p["speed"] = ItemLimits.speed.clamp(speed)
        return p
    }

    /// Whether changes going to `sent` (`sentParts`) go to only some of a light of `parts`
    /// (`LightLayout.parts`): not with none chosen, or with every part ticked. A light that
    /// hasn't said how many it has may have more than are ticked: some.
    static func someParts(_ sent: Int?, of parts: Int?) -> Bool {
        guard let sent else { return false }
        guard let parts, (1...8).contains(parts) else { return true }
        let all = (1 << parts) - 1
        return sent & all != all
    }

    /// The part the controls follow, by its number (0 the first), as getPilot takes it: the
    /// lowest in `mask` (setPilot's `devices`, bit 0 the first part), or the first with none.
    static func trackedPart(_ mask: Int?) -> Int {
        guard let mask, mask > 0 else { return 0 }
        return mask.trailingZeroBitCount
    }

    /// Whether a push (syncPilot), or getPilot's answer, is about part `part`. A light with
    /// several parts sends a push for each, with that part's bit as its `devices`, and getPilot
    /// answers with it when asked for a part; one without it is about the first part.
    static func push(_ params: [String: Any], isFor part: Int) -> Bool {
        guard let devices = params["devices"] else { return part == 0 }
        return (devices as? NSNumber)?.doubleValue == Double(1 << part)
    }

    /// The part a push (syncPilot), or getPilot's answer, is about, by its number (as `push`
    /// tells it): its `devices` bit, or the first part without one. Nil for a `devices` that
    /// isn't one part's bit: it can't be told.
    static func part(of params: [String: Any]) -> Int? {
        guard let devices = params["devices"] else { return 0 }
        return (0..<8).first { (devices as? NSNumber)?.doubleValue == Double(1 << $0) }
    }

    /// Whether a console message's `devices` (any found in it, at any depth: a broadcast's may be
    /// nested) picks only some of a light of `parts` (nil if not known), or can't be told to
    /// pick every one (not a whole number in 1–255, say). None: every part.
    static func somePartsIn(_ value: Any?, of parts: Int?) -> Bool {
        if let dict = value as? [String: Any] {
            return dict.contains { k, v in
                if k == "devices" {
                    guard let d = (v as? NSNumber)?.doubleValue, d == d.rounded(), d >= 1,
                          d <= 255 else { return true }
                    return someParts(Int(d), of: parts)
                }
                return somePartsIn(v, of: parts)
            }
        }
        if let list = value as? [Any] { return list.contains { somePartsIn($0, of: parts) } }
        return false
    }
}

/// How a light is laid out, from its getModelConfig (as firmware 1.39 reports it; untested on a
/// light here). A light with several separately addressable parts takes setPilot's `devices`
/// for them. A light of one part whose lights are split into zones colours its zones alike,
/// except with a custom scene laid along it.
struct LightLayout: Equatable, Sendable {
    /// Its separately addressable parts (`devTotal`, 1–8): what `devices` picks from. Nil: not
    /// reported.
    var parts: Int?
    /// The zones of its first part: that part's lights (`numHeads`) over how many lights make a
    /// zone (`headTotal` over `swHead`), or 1 on a dual-head fitting (`ratioHwType`), which
    /// colours its heads alike. Nil: not reported.
    var zones: Int?
    /// It blends neighbouring colours (`hasGradient`): off, a scene's `gradient` and
    /// `gradientStatic` do nothing. Nil: not reported.
    var blends: Bool?
    /// Its light type (`lightType`: 1 is a colour light; a multi-zone colour
    /// string may report another).
    var lightType: Int?

    /// What the Device panel offers for it.
    enum Addressing: Equatable, Sendable {
        /// It doesn't say how many parts it has: nothing is offered.
        case notReported
        /// Its parts, to pick from.
        case parts(Int)
        /// One part with this many zones, which only a custom scene laid along it colours apart.
        case zonesByScene(Int)
        /// One part, one zone.
        case single
    }

    var addressing: Addressing {
        guard let parts else { return .notReported }
        if parts > 1 { return .parts(parts) }
        if let zones, zones >= 2 { return .zonesByScene(zones) }
        return .single
    }

    /// `mask` (setPilot's `devices`) with only the parts it has: nil with none left, or for a
    /// light of one part (or one that doesn't say), where every change goes to all of it.
    func kept(_ mask: Int?) -> Int? {
        guard let mask, let parts, parts > 1 else { return nil }
        let kept = mask & ((1 << parts) - 1)
        return kept == 0 ? nil : kept
    }
}

extension LightLayout {
    /// From getModelConfig's reply. A value missing, or not a whole number in its range, isn't
    /// reported; `headTotal` and `swHead` left out are the firmware's own defaults (1 and 0).
    init(modelConfig r: [String: Any]) {
        func whole(_ key: String, _ range: ClosedRange<Int>) -> Int? {
            guard let d = (r[key] as? NSNumber)?.doubleValue, d.isFinite, d == d.rounded(),
                  d >= Double(range.lowerBound), d <= Double(range.upperBound) else { return nil }
            return Int(d)
        }
        parts = whole("devTotal", 1...8)
        let lights = whole("headTotal", 1...65_535) ?? 1
        let perZoneSetting = whole("swHead", 0...65_535) ?? 0
        // How many lights make a zone (1 unless both are given and make sense).
        let group = perZoneSetting > 0 && lights >= perZoneSetting ? lights / perZoneSetting : 1
        if let ratio = whole("ratioHwType", 0...255), ratio != 0 {
            zones = 1
        } else if let own = whole("numHeads", 0...65_535) {
            zones = own < group ? 1 : own / group
        } else {
            zones = nil
        }
        blends = (r["hasGradient"] as? NSNumber).map { $0.doubleValue != 0 }
        lightType = whole("lightType", 0...255)
    }
}

/// elm's own fields (besides its steps), each of which Advanced Light Options can send a raw
/// value for (CustomScene.raw).
enum ElmField: String, CaseIterable, Hashable, Sendable {
    case modifier, gradient, gradientStatic, direction, rand, support, initStep

    /// Sent as JSON true or false (0 false, anything else true); the others as numbers.
    var isBool: Bool { self == .gradient || self == .gradientStatic }

    /// setPilot sends it already (a raw value goes in place of its own); the others it leaves out.
    var setPilotSends: Bool { self == .modifier || self == .support || self == .initStep }

    /// The bulb's value when it's left out (nil for modifier, which must be sent).
    var bulbDefault: Int? {
        switch self {
        case .modifier: nil
        case .gradient: 1
        case .support: 17
        case .gradientStatic, .direction, .rand, .initStep: 0
        }
    }

    /// `value` as it's sent.
    func json(_ value: Int) -> Any { isBool ? value != 0 : value }

    /// Whether two values are sent alike (any two non-zero ones are for a bool).
    func same(_ a: Int, _ b: Int) -> Bool { isBool ? (a != 0) == (b != 0) : a == b }

    /// Why the light won't play the scene with `value`, if it won't. `steps`: how many the scene
    /// sends. The bulb rejects the first three outright; a `support` without a colour light's
    /// bit (1) isn't rejected, but a colour light then doesn't play the scene, and says nothing.
    func rejection(_ value: Int, steps: Int) -> String? {
        switch self {
        case .modifier where value >= 108: "The bulb rejects 108 or more: the scene won't play."
        case .direction where value > 1: "The bulb rejects more than 1: the scene won't play."
        case .initStep where value < 0 || value >= steps:
            "The bulb rejects a step the scene doesn't have (\(steps == 1 ? "only 0" : "0–\(steps - 1)")): it won't play."
        case .support where value & 1 == 0:
            "Without 1 in it (an even number), a colour light doesn't play the scene, and doesn't say so."
        default: nil
        }
    }

    /// What it does, in a few words (as firmware 1.39 plays it; a
    /// multi-zone light's untested here).
    var about: String {
        switch self {
        case .modifier:
            "How the steps play. On a bulb, 4 and 5 are fixed timings, and 100 and above play as 1. On a multi-zone light of one part: 0 or 100 a fixed layout, a step per zone; 101 scroll; 102 twinkle; 103 random colours; 104 fast comets; 105 the whole string together; 106 and 107 grow from the centre and fade, 107 with a pulse. On a light of several parts, each part usually has one zone and plays the steps as a whole, a colour at a time; a part with several zones plays them as a light of one part does."
        case .gradient:
            "On a multi-zone light that blends: whether 101, 103, 106 and 107 blend neighbouring colours (true unless sent)."
        case .gradientStatic:
            "On a multi-zone light that blends: whether the fixed layout (0 or 100) softens the joins between zones (false unless sent)."
        case .direction:
            "1 reverses a multi-zone light's fixed layout (0 or 100), or the end 101 and 104 start from."
        case .rand:
            "Accepted, but nothing is known to use it."
        case .support:
            "The kinds of light the scene is for, as bits. It must include the bit for the kind of light: 1 for any colour light, a multi-zone colour string included, whatever type it reports (setPilot sends 17). Without it, the light doesn't play the scene."
        case .initStep:
            "The step it starts on, from 0."
        }
    }
}

/// Fast-flashing light, which can affect people with photosensitive epilepsy: setPilot warns when a
/// custom scene or light show changes the light more than 3 times a second (Settings can turn the
/// warning off).
enum Flashing {
    /// The note on a flashing scene or show.
    static let warnKey = "warnFlashing"
    /// The question before playing one (FlashingGuard).
    static let askKey = "askFlashing"
    static let warning = "This flashes quickly (more than 3 times a second). Take care if you, or anyone who'll see it, is sensitive to flashing light."
    /// For a scene taken to flash by its modifier alone (`knownFast`), not by its steps.
    static let expectedWarning = "A multi-zone light is expected to play this more than 3 times a second (not tested here). Take care if you, or anyone who'll see it, is sensitive to flashing light."
    /// For what can't be judged (one of the bulb's stored scenes, say): it may flash.
    static let unknownWarning = "setPilot can't tell how fast this changes the light: it may flash quickly. Take care if you, or anyone who'll see it, is sensitive to flashing light."
    static let fasterWarning = "Played at a speed over 100, this can flash quickly (more than 3 times a second). Take care if you, or anyone who'll see it, is sensitive to flashing light."

    /// A speed as sent (the console's, a light show cue's), for judging: over 200 is taken as 200,
    /// and one that's out of range below, or not a whole number, can't be judged (firmware reading
    /// it as unsigned, say, may play it at 200), so it's taken as the fastest, not a slow one.
    /// Nil if it isn't a number.
    static func judgedSpeed(_ value: Any?) -> Int? {
        guard let d = (value as? NSNumber)?.doubleValue else { return nil }
        let fastest = ItemLimits.speed.upperBound
        // can't be judged: the fastest
        guard d.isFinite, d >= Double(ItemLimits.speed.lowerBound), d == d.rounded() else {
            return fastest
        }
        return Int(min(d, Double(fastest)))
    }

    /// A scene whose steps differ and come round faster than 3 a second, played at `speed`
    /// (10–200; 100 plays the steps as timed, 200 twice as fast). Judged by the steps sent (the
    /// first 12, as `elm` sends them, the start one of them): the others are never played.
    /// One that can't be judged (`CustomScene.canBeJudged`) is taken to flash at any speed, and
    /// one with a modifier known to be fast (`knownFast`) flashes.
    static func flashes(_ scene: CustomScene, speed: Int = 100) -> Bool {
        if scene.knownFast(atSpeed: speed) { return true }
        guard scene.canBeJudged else { return true }
        return flashes(timing: scene.timing, steps: scene.steps.prefix(CustomScene.maxSteps).map {
            // A jitter out of 0–100 (not one the editors give) can't make a step
            // longer than it's timed.
            StepTime(look: $0.look, hold: Double($0.hold), fade: Double($0.fade),
                     holdJitter: ItemLimits.percent.clamp($0.holdJitter),
                     fadeJitter: ItemLimits.percent.clamp($0.fadeJitter))
        }, speed: speed)
    }

    /// Whether an inline scene's timing can be judged (setPilot's `elm`, a light show cue's say).
    /// Only with a modifier that's one of the editor's timings, each other field left out or at
    /// the bulb's default (`ElmField.bulbDefault`; initStep any of the steps, as the app's own
    /// scenes send it: where it starts doesn't change how fast it goes), and each step's last two
    /// numbers 0. Lights may play anything else in ways that can't be told from the steps (a
    /// multi-zone light may lay them along itself and move them, say), and nothing else is known.
    static func canJudge(elm: [String: Any]) -> Bool {
        // A step too short to read (fewer than its 10 numbers) can't be judged either.
        guard let steps = elm["steps"] as? [[NSNumber]],
              steps.allSatisfy({ $0.count >= 10 }) else { return false }
        guard elm.keys.allSatisfy({ $0 == "steps" || ElmField(rawValue: $0) != nil }) else {
            return false
        }
        // As a number exactly (4.5 isn't the Slow timing), or left out (the editor
        // always sends a modifier).
        func allows(_ field: ElmField, _ allowed: (Double) -> Bool) -> Bool {
            guard let value = elm[field.rawValue] else { return true }
            return (value as? NSNumber).map { allowed($0.doubleValue) } ?? false
        }
        let timings = CustomScene.Timing.allCases.map { Double($0.rawValue) }
        for field in ElmField.allCases {
            let kept: Bool
            switch field {
            case .modifier: kept = allows(field) { timings.contains($0) }
            case .initStep:
                kept = allows(field) { $0 >= 0 && $0 < Double(steps.count) && $0 == $0.rounded() }
            default: kept = allows(field) { $0 == Double(field.bulbDefault ?? 0) }
            }
            if !kept { return false }
        }
        return steps.allSatisfy { step in
            step.dropFirst(11).prefix(2).allSatisfy { $0.doubleValue == 0 }
        }
    }

    /// Modifiers a multi-zone light (firmware 1.39) is expected to play fast whatever the steps
    /// say (not tested on a light), each with the fastest speed at which it's expected to change
    /// the light less than 3 times a second, on a light of 8 zones: 101 scrolls, 102 twinkles,
    /// 104 runs comets, 106 grows from the centre and fades, 107 the same with a pulse. Faster
    /// than that, 3 times a second or more (on the side of flashing).
    static let fastAbove: [Int: Int] = [101: 43, 102: 134, 104: 15, 106: 89, 107: 44]

    /// `fastAbove` in words: "101 at a speed over 43, 104 over 15, …".
    static var fastSpeeds: String {
        var each = fastAbove.sorted { $0.key < $1.key }.map { "\($0.key) over \($0.value)" }
        each[0] = each[0].replacingOccurrences(of: " over ", with: " at a speed over ")
        return each.dropLast().joined(separator: ", ") + " and " + each[each.count - 1]
    }

    /// A modifier a multi-zone light is expected to play fast at `speed` (`fastAbove`): it
    /// flashes, so it's said as such, not as "may". At or under its speed, how fast it goes can't
    /// be judged (a light may have more zones, say), so it may flash. (A bulb plays them as 1,
    /// but they're taken as fast there too: which light plays it isn't relied on.) 0 and 100, a
    /// fixed layout, aren't taken as calm until that's been seen on a light.
    static func knownFast(modifier: Int, speed: Int) -> Bool {
        fastAbove[modifier].map { speed > $0 } ?? false
    }

    /// The same for an inline scene's `modifier`, as sent (only a whole number is one of them).
    static func knownFast(elm: [String: Any], speed: Int) -> Bool {
        guard let m = (elm["modifier"] as? NSNumber)?.doubleValue, m == m.rounded(),
              abs(m) < 1_000 else { return false }
        return knownFast(modifier: Int(m), speed: speed)
    }

    /// Whether how fast an inline scene changes the light, at `speed`, is known: from its steps
    /// (`canJudge`), or as one that flashes (`knownFast`). Otherwise it may flash.
    static func judged(elm: [String: Any], speed: Int) -> Bool {
        canJudge(elm: elm) || knownFast(elm: elm, speed: speed)
    }

    /// An inline scene as sent to the bulb (setPilot's `elm`, a light show cue's say), at `speed`.
    /// One with a modifier known to be fast (`knownFast`) flashes; one that can't be judged
    /// otherwise (`canJudge`) is taken to flash: the bulb may still play it.
    static func flashes(elm: [String: Any], speed: Int = 100) -> Bool {
        if knownFast(elm: elm, speed: speed) { return true }
        guard canJudge(elm: elm), let steps = elm["steps"] as? [[NSNumber]] else { return true }
        let timing = (elm["modifier"] as? NSNumber)
            .flatMap { CustomScene.Timing(rawValue: $0.intValue) } ?? .steps
        // Mode, the channels, kelvin and level are the look; hold and fade the time, and the
        // jitter byte (bits 2–4 the hold's, 5–7 the fade's) how much shorter each can be.
        let parsed = steps.map { step in
            let jitter = step.count > 10 ? step[10].intValue : 0
            let holds = CustomScene.Step.holdJitters, fades = CustomScene.Step.fadeJitters
            let h = jitter >> 2 & 7, f = jitter >> 5 & 7
            // The times as Doubles: any number a file or the console holds, without
            // an Int to overflow.
            return StepTime(look: Array(step.prefix(8).map(\.intValue)), hold: step[8].doubleValue,
                            fade: step[9].doubleValue,
                            // unknown: at its widest
                            holdJitter: h < holds.count ? holds[h] : 100,
                            fadeJitter: f < fades.count ? fades[f] : 100)
        }
        return flashes(timing: timing, steps: parsed, speed: speed)
    }

    private struct StepTime {
        var look: [Int]
        /// In ms, as Doubles: a step's times have no upper limit.
        var hold: Double
        var fade: Double
        var holdJitter: Int
        var fadeJitter: Int

        /// At its shortest (ms), with its jitter, its hold and fade as the timing has them.
        func shortest(_ timing: CustomScene.Timing) -> Double {
            let (h, f): (Double, Double) = switch timing {
            case .steps: (hold, fade)
            case .slow: (1500, 1500)
            case .quick: (400, 500)
            }
            return max(h, 0) * (1 - Double(holdJitter) / 100)
                   + max(f, 0) * (1 - Double(fadeJitter) / 100)
        }
    }

    private static func flashes(timing: CustomScene.Timing, steps: [StepTime], speed: Int) -> Bool {
        guard steps.count >= 2, Set(steps.map(\.look)).count >= 2 else { return false }
        // More than 3 changes a second: a step shorter than 1/3 s as played, that is
        // shortest × 100 / speed < 1000 / 3 ms, compared without rounding the third.
        let played = Double(ItemLimits.speed.clamp(speed))
        return steps.contains { $0.shortest(timing) * 300 < 1000 * played }
    }

    /// The question before one plays, worded the same wherever it's asked (the app's windows,
    /// the watch, Shortcuts): its title, by the scene's name (or with none, just this).
    /// `unknown`: it can't be judged (one of the bulb's stored scenes, or a custom scene with
    /// numbers of its own), so it may flash.
    static func questionTitle(_ name: String, unknown: Bool = false) -> String {
        let verb = unknown ? "may flash quickly" : "flashes quickly"
        return name.isEmpty ? "This scene \(verb)" : "“\(name)” \(verb)"
    }

    /// The question's message, under its title.
    static func questionMessage(unknown: Bool = false) -> String {
        unknown
            ? "setPilot can't tell how fast it changes the light (a scene stored on the bulb, say). Take care if you, or anyone who'll see it, is sensitive to flashing light."
            : "It's expected to change the light more than 3 times a second. Take care if you, or anyone who'll see it, is sensitive to flashing light."
    }

    /// Whether a confirmation's error is the person cancelling it (or the action being stopped),
    /// rather than one that couldn't be shown (a personal automation that runs without asking,
    /// say). The error App Intents throws on Cancel isn't documented, so it's told by its name.
    static func cancelled(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSUserCancelledError { return true }
        return "\(type(of: error)) \(error)".localizedCaseInsensitiveContains("cancel")
    }
}

extension CustomScene {
    /// Changes the light more than 3 times a second (Flashing), as timed (speed 100).
    var flashes: Bool { Flashing.flashes(self) }
    /// The same, played at `speed`.
    func flashes(atSpeed speed: Int) -> Bool { Flashing.flashes(self, speed: speed) }
}

extension CustomScene.Step {
    /// What it looks like (not its timing), to tell steps that change the light
    /// from ones that don't.
    fileprivate var look: [Int] {
        dark ? [0] : useTemp ? [1, temp, level] : [2, r, g, b, c, w, level]
    }
}

/// Limits on a fade (`trans`, ms). Up to a day can be asked for; whether a bulb takes fades that
/// long hasn't been tried yet.
enum Fade {
    static let maximum = 86_400_000

    /// A fade time as DurationField shows it: in the largest unit it's a whole number of
    /// ("1 h", "90 s", "1500 ms").
    static func text(_ ms: Int) -> String {
        let units: [(size: Int, name: String)] = [(3_600_000, "h"), (60_000, "min"), (1000, "s")]
        if let u = units.first(where: { ms >= $0.size && ms % $0.size == 0 }) {
            return "\(ms / u.size) \(u.name)"
        }
        return "\(ms) ms"
    }
}

/// How a composed change fades: the fade time setting (only offered when one is set), none
/// (no `trans`: the bulb's own fade), or a value just for this change.
enum FadeChoice: String, Codable, Hashable, Sendable {
    case setting, none, custom

    /// The choices that mean different things: without a fade setting, "the setting" and "none"
    /// would both send no `trans`, so only "none" is offered.
    static func options(setting: Int?) -> [FadeChoice] {
        setting == nil ? [.none, .custom] : [.setting, .none, .custom]
    }

    func title(setting: Int?) -> String {
        switch self {
        case .setting: "Default (\(Fade.text(setting ?? 0)))"
        case .none: "None"
        case .custom: "Custom"
        }
    }

    /// The `trans` to send, if any.
    func trans(setting: Int?, custom: Int) -> Int? {
        switch self {
        case .setting: setting
        case .none: nil
        case .custom: custom
        }
    }
}

/// A saved light setting: colour plus brightness.
struct Preset: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var colour: LightColour
    var dimming: Int
    /// Starred: the presets the watch's main screen, the quick actions, the Dock and menu bar, and
    /// the Presets widget (with none chosen) show. None in a shared preset (left out of its JSON).
    var favourite: Bool? = nil

    var isFavourite: Bool { favourite == true }
}

extension Preset {
    // As synthesised, with the brightness kept to 0–100 (its colour keeps its
    // own numbers in range).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        colour = try c.decode(LightColour.self, forKey: .colour)
        dimming = ItemLimits.percent.clamp(try c.decode(Int.self, forKey: .dimming))
        favourite = try c.decodeIfPresent(Bool.self, forKey: .favourite)
    }
}

extension Array where Element == Preset {
    /// The starred ones, in order (none starred: none; the places that show them say so).
    var favourites: [Preset] { filter(\.isFavourite) }

    /// The offset in this whole list that swaps a preset with its neighbour `step` away among the
    /// ones shown (with only favourites showing, past the next favourite), or nil when it has none.
    func moveOffset(_ id: UUID, by step: Int, favouritesOnly: Bool) -> Int? {
        let shown = favouritesOnly ? favourites : self
        guard let i = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(i + step),
              let from = firstIndex(where: { $0.id == id }),
              let to = firstIndex(where: { $0.id == shown[i + step].id }) else { return nil }
        return to - from
    }

    /// Swaps a preset with its neighbour `step` away among the ones shown, worked out from this
    /// list as it is now. Does nothing when it has none.
    mutating func swapWithNeighbour(_ id: UUID, by step: Int, favouritesOnly: Bool) {
        guard let offset = moveOffset(id, by: step, favouritesOnly: favouritesOnly),
              let i = firstIndex(where: { $0.id == id }) else { return }
        swapAt(i, i + offset)
    }
}

enum Favourites {
    static let none = "No favourites yet. Star presets to have them here."
}

/// One of setPilot's own scenes: 1–12 keyframes the bulb steps through, holding and fading as
/// set. Stored here (the bulb can't read definitions back) and played inline, so the bulb's
/// stored scenes are never overwritten.
struct CustomScene: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var steps: [Step]
    /// The step the bulb starts on (elm's initStep), from 0.
    var startStep = 0
    var timing = Timing.steps
    /// Advanced Light Options (AdvancedLight): raw values for elm's own fields, by name
    /// (`ElmField`): each goes in place of what setPilot sends for it, or for one it leaves out,
    /// as well. Sent only while that option's on (`played`). nil when there are none, so a scene
    /// without them stores as it always has. Set through `self[raw:]`.
    var raw: [String: Int]? = nil

    static let maxSteps = 12
    static let defaultSupport = 17

    /// elm's `modifier`: on firmware 1.38.0 only 4 and 5 differ from 1, replacing every step's
    /// hold and fade.
    enum Timing: Int, Codable, CaseIterable, Sendable {
        case steps = 1
        case slow = 4
        case quick = 5

        var name: String {
            switch self {
            case .steps: "Each Step's Own"
            case .slow: "Slow: Hold 1.5 s, Fade 1.5 s"
            case .quick: "Quick: Hold 0.4 s, Fade 0.5 s"
            }
        }
    }

    struct Step: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var useTemp = false
        /// No light: all five channels at 0. The colour settings are kept for switching back.
        var dark = false
        var r = 255
        var g = 0
        var b = 0
        var c = 0
        var w = 0
        var temp = 2700
        /// Brightness of this step, 0–100, on top of the bulb's dimming.
        var level = 100
        /// How long the step holds, in ms: 0 or more, with no upper limit.
        var hold = 1000
        /// How long the fade into the next step takes, in ms: 0 or more, with no upper limit.
        var fade = 1000
        /// Random variation of the hold and the fade, at most this many percent either way, on this
        /// percentage of the times the step plays. The bulb takes only the values in the lists.
        var holdJitter = 0
        var fadeJitter = 0
        var jitterChance = 100
        /// Advanced Light Options: raw values for the step's 13 numbers, by place (0–12), each sent
        /// in place of setPilot's own (`plainElm`) while that option's on. nil when there are none.
        /// Set through `self[raw:]`.
        var raw: [Int: Int]? = nil

        /// How many numbers a step has.
        static let numbers = 13

        static let holdJitters = [0, 10, 25, 75, 100]
        static let fadeJitters = [0, 10, 25, 50, 75, 100]
        static let jitterChances = [100, 90, 50, 10]

        var jitters: Bool { holdJitter > 0 || fadeJitter > 0 }


        /// elm's per-step jitter byte: bits 0–1 the chance, 2–4 the hold's, 5–7 the fade's (as
        /// indexes into the firmware's tables, which these lists are reordered from).
        var jitterByte: Int {
            guard jitters else { return 0 }
            let chance = [100: 0, 10: 1, 50: 2, 90: 3][jitterChance] ?? 0
            let hold = Self.holdJitters.firstIndex(of: holdJitter) ?? 0
            let fade = Self.fadeJitters.firstIndex(of: fadeJitter) ?? 0
            return fade << 5 | hold << 2 | chance
        }

        enum Kind: CaseIterable, Sendable { case rgbcw, temperature, dark }

        var kind: Kind {
            get { dark ? .dark : useTemp ? .temperature : .rgbcw }
            set {
                dark = newValue == .dark
                if newValue != .dark { useTemp = newValue == .temperature }
            }
        }

        var colour: LightColour {
            if dark { return .rgbcw(r: 0, g: 0, b: 0, c: 0, w: 0) }
            return useTemp ? .temp(temp) : .rgbcw(r: r, g: g, b: b, c: c, w: w)
        }

        /// The step as sent: `plainElm`, with any raw values (`raw`) in their places.
        var elm: [Int] {
            var numbers = plainElm
            for (place, value) in raw ?? [:] where numbers.indices.contains(place) {
                numbers[place] = value
            }
            return numbers
        }

        /// The 13 numbers setPilot sends for the step: mode, R, G, B, warm, cool, kelvin, level,
        /// hold, fade, jitter, then one the bulb doesn't read and one a multi-zone light takes as
        /// how many zones the step covers in a fixed layout (both 0).
        /// The fields the step doesn't use are sent as 0: the channels for a temperature step, the
        /// kelvin for an RGBCW one. A dark step is a colour step with every channel at 0.
        /// Hold and fade go as they are (at least 0): JSON has no limit on a number, and every Int
        /// is written exactly, so nothing needs clamping to send them. Which values the firmware
        /// takes isn't known (it may wrap or cap a very long time itself).
        var plainElm: [Int] {
            let temperature = useTemp && !dark
            let channels = temperature || dark ? [0, 0, 0, 0, 0] : [r, g, b, w, c]
            let level = dark ? 100 : ItemLimits.percent.clamp(self.level)
            let timed: [Int] =
                [temperature ? temp : 0, level, max(hold, 0), max(fade, 0), jitterByte]
            return [temperature ? 1 : 0] + channels + timed + [0, 0]
        }

        /// A raw value for the number at `place` (0–12; nil: none, so setPilot's own goes).
        subscript(raw place: Int) -> Int? {
            get { raw?[place] }
            set {
                guard (0..<Self.numbers).contains(place) else { return }
                var all = raw ?? [:]
                all[place] = newValue
                raw = all.isEmpty ? nil : all
            }
        }

        /// Every raw value it has is what setPilot sends anyway.
        var rawChangesNothing: Bool {
            let plain = plainElm
            return (raw ?? [:])
                .allSatisfy { !plain.indices.contains($0.key) || plain[$0.key] == $0.value }
        }

        init(useTemp: Bool = false, r: Int = 255, g: Int = 0, b: Int = 0, c: Int = 0, w: Int = 0,
             temp: Int = 2700,
             level: Int = 100, hold: Int = 1000, fade: Int = 1000) {
            (self.useTemp, self.r, self.g, self.b, self.c, self.w, self.temp) =
                (useTemp, r, g, b, c, w, temp)
            (self.level, self.hold, self.fade) = (level, hold, fade)
        }

        // As synthesised, with the numbers kept to ItemLimits (hold and fade only to 0 or more),
        // and a jitter that isn't one of the lists is none (as jitterByte sends it).
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let ch = ItemLimits.channel
            id = try c.decode(UUID.self, forKey: .id)
            useTemp = try c.decode(Bool.self, forKey: .useTemp)
            dark = try c.decode(Bool.self, forKey: .dark)
            r = ch.clamp(try c.decode(Int.self, forKey: .r))
            g = ch.clamp(try c.decode(Int.self, forKey: .g))
            b = ch.clamp(try c.decode(Int.self, forKey: .b))
            self.c = ch.clamp(try c.decode(Int.self, forKey: .c))
            w = ch.clamp(try c.decode(Int.self, forKey: .w))
            temp = ItemLimits.kelvin.clamp(try c.decode(Int.self, forKey: .temp))
            level = ItemLimits.percent.clamp(try c.decode(Int.self, forKey: .level))
            hold = max(try c.decode(Int.self, forKey: .hold), 0)
            fade = max(try c.decode(Int.self, forKey: .fade), 0)
            let holdJitter = try c.decode(Int.self, forKey: .holdJitter)
            let fadeJitter = try c.decode(Int.self, forKey: .fadeJitter)
            let jitterChance = try c.decode(Int.self, forKey: .jitterChance)
            self.holdJitter = Self.holdJitters.contains(holdJitter) ? holdJitter : 0
            self.fadeJitter = Self.fadeJitters.contains(fadeJitter) ? fadeJitter : 0
            self.jitterChance = Self.jitterChances.contains(jitterChance) ? jitterChance : 100
            // Raw values as they are (the bulb's limits are said beside them, not imposed),
            // at the 13 places.
            let raw = try c.decodeIfPresent([Int: Int].self, forKey: .raw)?.filter {
                (0..<Self.numbers).contains($0.key)
            }
            self.raw = raw?.isEmpty == false ? raw : nil
        }
    }

    init(id: UUID = UUID(), name: String, steps: [Step], startStep: Int = 0,
         timing: Timing = .steps) {
        (self.id, self.name, self.steps, self.startStep, self.timing) =
            (id, name, steps, startStep, timing)
    }

    // As synthesised, with the start one of the steps (as elm sends it).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        steps = try c.decode([Step].self, forKey: .steps)
        startStep = (0...max(steps.count - 1, 0)).clamp(try c.decode(Int.self, forKey: .startStep))
        timing = try c.decode(Timing.self, forKey: .timing)
        // Raw values as they are, for the fields elm has.
        let raw = try c.decodeIfPresent([String: Int].self, forKey: .raw)?.filter {
            ElmField(rawValue: $0.key) != nil
        }
        self.raw = raw?.isEmpty == false ? raw : nil
    }

    static func new(name: String) -> CustomScene {
        CustomScene(name: name, steps: [
            Step(r: 255, g: 60, b: 0, hold: 2000, fade: 2000),
            Step(r: 0, g: 40, b: 255, hold: 2000, fade: 2000),
        ])
    }

    /// The `elm` object for `setPilot`, with any raw values the scene has (a library scene goes
    /// through `played` first, which leaves them out while Advanced Light Options is off).
    /// `modifier` is the timing; `support` 17 is the bulb's own default; `initStep` must be one
    /// of the steps. A raw value goes in place of any of these, and the other fields go only
    /// with one.
    var elm: [String: Any] {
        let sent = steps.prefix(Self.maxSteps).map(\.elm)
        var elm: [String: Any] = ["modifier": timing.rawValue, "support": Self.defaultSupport,
                                  "steps": sent]
        if sentStart > 0 { elm["initStep"] = sentStart }
        for field in ElmField.allCases {
            if let value = self[raw: field] { elm[field.rawValue] = field.json(value) }
        }
        return elm
    }

    /// How many steps go (the first 12).
    var sentSteps: Int { min(steps.count, Self.maxSteps) }

    /// The step it starts on, as sent: one of those that go.
    var sentStart: Int { min(max(startStep, 0), max(sentSteps - 1, 0)) }

    /// The step it starts on as it plays: a raw initStep that's one of the steps sent (another
    /// isn't played at all), else `sentStart`. Of `played`, so not a raw one while Advanced Light
    /// Options is off.
    var playedStart: Int {
        self[raw: .initStep].flatMap { (0..<sentSteps).contains($0) ? $0 : nil } ?? sentStart
    }

    /// Starts it on step `index`, and a raw initStep it has goes with it, so they agree.
    mutating func setStart(_ index: Int) {
        startStep = index
        if self[raw: .initStep] != nil { self[raw: .initStep] = sentStart }
    }

    /// Its steps were added to, deleted or moved (`before`: their IDs till then): a raw initStep
    /// stays with its step, as the start step does, or if that was deleted, at its place, kept to
    /// the steps sent. One that wasn't one of the steps sent (the first 12) is left (the bulb
    /// rejects it, as it says), not moved onto one that is.
    mutating func keepRawStart(stepsBefore before: [UUID]) {
        guard let value = self[raw: .initStep],
              before.prefix(Self.maxSteps).indices.contains(value) else { return }
        let now = steps.firstIndex { $0.id == before[value] } ?? value
        self[raw: .initStep] = min(max(now, 0), max(sentSteps - 1, 0))
    }

    /// A raw value for one of elm's fields (nil: none, so setPilot's own goes, or none at all).
    subscript(raw field: ElmField) -> Int? {
        get { raw?[field.rawValue] }
        set {
            var all = raw ?? [:]
            all[field.rawValue] = newValue
            raw = all.isEmpty ? nil : all
        }
    }

    /// What setPilot sends for `field` without a raw value, or for one it leaves out, the bulb's
    /// default (what plays all the same).
    func plainValue(_ field: ElmField) -> Int {
        switch field {
        case .modifier: timing.rawValue
        case .support: Self.defaultSupport
        case .initStep: sentStart
        default: field.bulbDefault ?? 0
        }
    }

    /// The scene as it plays: without its raw values while Advanced Light Options is off (they
    /// aren't sent, so it plays and is judged as it always has). Everything that sends or judges
    /// one of the library's scenes takes it through this.
    func played(advanced: Bool = AdvancedLight.isOn) -> CustomScene {
        guard !advanced, usesAdvanced else { return self }
        var plain = self
        plain.raw = nil
        for i in plain.steps.indices { plain.steps[i].raw = nil }
        return plain
    }

    /// It has a raw value somewhere.
    var usesAdvanced: Bool { raw != nil || steps.contains { $0.raw != nil } }

    /// It uses each step's own hold and fade (not one of the bulb's fixed timings), as its
    /// modifier is sent.
    var ownTiming: Bool { Timing(rawValue: sentModifier).map { $0 == .steps } ?? true }

    /// The modifier it sends: a raw one, or its timing's.
    var sentModifier: Int { self[raw: .modifier] ?? timing.rawValue }

    /// Its modifier is one a multi-zone light plays fast at `speed` (Flashing.knownFast): it
    /// flashes, whatever its steps say.
    func knownFast(atSpeed speed: Int) -> Bool {
        Flashing.knownFast(modifier: sentModifier, speed: speed)
    }

    /// Whether a speed raised from `current` to `new`, for it playing, is to be asked about (or
    /// held back where it can't be): one that makes it flash when it didn't, or any faster one
    /// for a scene that can't be judged from its steps (`canBeJudged`), as raw values may make
    /// a light play it faster in ways not known, even with a modifier known to be fast.
    func fasterNeedsAsking(from current: Double, to new: Double) -> Bool {
        guard new > current else { return false } // slower can't make it flash more
        guard canBeJudged else { return true }
        return flashes(atSpeed: Int(new)) && !flashes(atSpeed: Int(current))
    }

    /// Whether how fast it changes the light, played at `speed`, is known: from its steps
    /// (`canBeJudged`), or as one that flashes (`knownFast`). Otherwise it may flash.
    func judged(atSpeed speed: Int) -> Bool { canBeJudged || knownFast(atSpeed: speed) }

    /// Whether how fast it changes the light can be judged from its steps: only when every raw
    /// value it has is what setPilot would send anyway (`plainValue`, a step's `plainElm`). Any
    /// other may make a light play it in ways the steps don't show (a multi-zone light may lay
    /// them along itself and move them, say), or may change its timing in ways not known.
    /// A raw initStep may be any step that's sent, as an inline scene's is (Flashing.canJudge):
    /// where it starts doesn't change how fast it goes.
    var canBeJudged: Bool {
        ElmField.allCases.allSatisfy { field in
            self[raw: field].map {
                field == .initStep
                    ? (0..<sentSteps).contains($0) : field.same($0, plainValue(field))
            } ?? true
        }
            && steps.prefix(Self.maxSteps).allSatisfy(\.rawChangesNothing)
    }

    var swatch: RGB? { (steps.first { !$0.dark } ?? steps.first)?.colour.swatch }
}

/// A colour-temperature scale: RGBCW values at some kelvin points, interpolated between them the
/// way the firmware interpolates its own table (linear in kelvin, each channel truncated), so a
/// scale made from the bulb's default gives exactly what `temp` gives. Kept per bulb.
struct CCTScale: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var points: [Point]

    struct Point: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var kelvin: Int
        var r = 0
        var g = 0
        var b = 0
        var c = 0
        var w = 0

        var channels: Channels { Channels(r: r, g: g, b: b, c: c, w: w) }

        /// The same, with its numbers kept to ItemLimits (as it's read, it is).
        var inRange: Point {
            let ch = ItemLimits.channel
            return Point(id: id, kelvin: ItemLimits.kelvin.clamp(kelvin), r: ch.clamp(r),
                         g: ch.clamp(g), b: ch.clamp(b),
                         c: ch.clamp(c), w: ch.clamp(w))
        }
    }

    struct Channels: Hashable, Sendable {
        var r: Int
        var g: Int
        var b: Int
        var c: Int
        var w: Int
    }

    /// Sorted by kelvin (the firmware expects ascending points; equal ones are allowed).
    var sorted: [Point] {
        points.enumerated().sorted {
            ($0.element.kelvin, $0.offset) < ($1.element.kelvin, $1.offset)
        }.map(\.element)
    }

    /// Within ItemLimits.kelvin, as the points are worked with (inRange).
    var range: ClosedRange<Int>? {
        let k = points.map { ItemLimits.kelvin.clamp($0.kelvin) }
        guard let lo = k.min(), let hi = k.max(), lo < hi else { return nil }
        return lo...hi
    }

    /// The firmware's interpolation: clamp to the table, take the first point at or
    /// above `kelvin`, and step each channel from the one before with C integer division.
    /// Worked out from the points kept in range, so the arithmetic can't overflow on one that
    /// isn't (from memory; as read, they are).
    func channels(at kelvin: Int) -> Channels? {
        Self.channels(at: kelvin, sorted: sorted.map(\.inRange))
    }

    private static func channels(at kelvin: Int, sorted pts: [Point]) -> Channels? {
        guard let first = pts.first, let last = pts.last else { return nil }
        let t = min(max(kelvin, first.kelvin), last.kelvin)
        guard pts.count > 1,
              let i = pts.indices.dropFirst().first(where: { pts[$0].kelvin >= t }) else {
            return first.channels
        }
        return between(pts[i - 1], pts[i], at: t)
    }

    /// At `t` on the line from `a` to `b` (`t` within their kelvins), as the firmware steps it.
    private static func between(_ a: Point, _ b: Point, at t: Int) -> Channels {
        if a.kelvin == b.kelvin { return a.channels }
        func lerp(_ x: Int, _ y: Int) -> Int {
            x + (y - x) * (t - a.kelvin) / (b.kelvin - a.kelvin)
        }
        return Channels(r: lerp(a.r, b.r), g: lerp(a.g, b.g), b: lerp(a.b, b.b), c: lerp(a.c, b.c),
                        w: lerp(a.w, b.w))
    }

    /// The kelvin value that gives exactly these channels, nearest to `near`; nil if none does.
    func kelvin(matching ch: Channels, near: Int) -> Int? {
        // At most ItemLimits.kelvin's 19 501 values tried (range is within it), walking the points
        // alongside: each value is worked out in one step, however many points (up to
        // ItemLimits.scalePoints), as channels(at:) would.
        guard let range else { return nil }
        // once, not for each of the thousands of kelvin values tried
        let pts = sorted.map(\.inRange)
        guard pts.count > 1 else { return nil } // (a range needs two)
        if range.contains(near), Self.channels(at: near, sorted: pts) == ch { return near }
        var best: Int?
        var i = 1 // the first point at or above k, after pts[0], as channels(at:) finds it
        for k in range {
            while i < pts.count - 1, pts[i].kelvin < k { i += 1 }
            guard Self.between(pts[i - 1], pts[i], at: k) == ch else { continue }
            if best == nil || abs(k - near) < abs(best! - near) { best = k }
        }
        return best
    }

    /// The bulb's own table, rebuilt from getModelConfig (`cctRange` and `renderFactor`) as
    /// firmware 1.38.0 builds it. Nil if they're missing or out of range.
    static func bulbDefault(cctRange: [Int], renderFactor: [Int]) -> CCTScale? {
        guard cctRange.count >= 4, renderFactor.count >= 10 else { return nil }
        // renderFactor index → the firmware's colour-calibration byte X[n]
        var X = [Int](repeating: 0, count: 12)
        for (k, n) in [0, 1, 5, 4, 9, 10, 6, 7, 8, 11].enumerated() {
            X[n] = renderFactor[k] & 0xFF
        }
        let extLo = cctRange[0], lo = cctRange[1], hi = cctRange[2], extHi = cctRange[3]
        guard lo > 999, lo < hi, hi <= 12000 else { return nil } // also keeps 2 * lo * hi small
        var s1: Int, s4: Int
        if X[4] & X[5] == 255 {
            s1 = 4200
            s4 = 4200
        } else {
            s1 = (X[6] * 100) & 0xFFFF
            if s1 == 0 || s1 > hi || s1 < lo {
                s1 = ((2 * lo * hi) / (lo + hi) + ((lo + hi) >> 1)) >> 1
            }
            var a5 = 4200
            if s1 > 4200 { (a5, s1) = (s1, 4200) }
            s4 = min(a5, hi)
        }
        // Firmware order is r, g, b, warm, cool.
        let rows: [(Int, Int, Int, Int, Int, Int)] = [
            (extLo, X[1], 0, 0, X[0], 0),
            (lo, 0, 0, 0, 255, 0),
            (s1, 0, 0, 0, 255, X[4]),
            (s4, 0, 0, 0, X[5], 255),
            (hi, 0, 0, 0, 0, 255),
            (extHi, 0, X[9], X[10], 0, 255),
        ]
        return CCTScale(name: "Bulb default", points: rows.map {
            Point(kelvin: $0.0, r: $0.1, g: $0.2, b: $0.3, c: $0.5, w: $0.4)
        })
    }

    /// WiZ's table continued below its lowest point: red rises along the same line as between
    /// the two lowest points until it reaches 255 (about 1540 K on the ESP25_SHRGB_01).
    func extendedDownwards() -> CCTScale? {
        let pts = sorted.map(\.inRange)
        guard pts.count >= 2, pts[0].kelvin < pts[1].kelvin, pts[0].r > pts[1].r,
              pts[0].r < 255 else { return nil }
        let a = pts[1], b = pts[0]
        // Kelvin where red reaches 255 on the line through a and b.
        let k = a.kelvin - (255 - a.r) * (a.kelvin - b.kelvin) / (b.r - a.r)
        guard k >= 500, k < b.kelvin else { return nil } // the lowest a point's kelvin field takes
        var copy = self
        copy.points.insert(Point(kelvin: k, r: 255, g: b.g, b: b.b, c: b.c, w: b.w), at: 0)
        copy.points = copy.sorted
        return copy
    }
}

extension CCTScale {
    // As synthesised, keeping at most ItemLimits.scalePoints points (the first ones).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        points = Array(try c.decode([Point].self, forKey: .points).prefix(ItemLimits.scalePoints))
    }
}

extension CCTScale.Point {
    // As synthesised, with the numbers kept to ItemLimits.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ch = ItemLimits.channel
        id = try c.decode(UUID.self, forKey: .id)
        kelvin = ItemLimits.kelvin.clamp(try c.decode(Int.self, forKey: .kelvin))
        r = ch.clamp(try c.decode(Int.self, forKey: .r))
        g = ch.clamp(try c.decode(Int.self, forKey: .g))
        b = ch.clamp(try c.decode(Int.self, forKey: .b))
        self.c = ch.clamp(try c.decode(Int.self, forKey: .c))
        w = ch.clamp(try c.decode(Int.self, forKey: .w))
    }
}

/// The round steps sliders snap to, and − and + (and the Mac's steppers) step by, the same in every
/// app, so values land on round numbers. Snapping can be turned off in Settings; − and + always
/// step. Finer control: Option on the Mac, touch and hold before dragging on iPhone, and the value
/// popup's − and + (and the Crown there) in 1s.
enum Stepping {
    /// 100 ms for times, 50 K for colour temperatures, 32 for 0–255 channels (eight steps, the last
    /// one short), 5 for percentages (anything up to 100), 10 for the rest (speed).
    static func coarse(for range: ClosedRange<Double>) -> Double {
        if range.upperBound > 20_000 { return 100 }
        if range.upperBound > 1000 { return 50 }
        if range.upperBound == 255 { return 32 }
        if range.upperBound <= 100 { return 5 }
        return 10
    }

    /// In-between buttons for the value popup where 1 is too fine and the round step too coarse
    /// (temperatures and times): 10. Nil elsewhere.
    static func medium(for range: ClosedRange<Double>) -> Double? {
        coarse(for: range) >= 50 ? 10 : nil
    }

    /// The next multiple of `step` above or below `value` (37 → 40 → 50), within `range`.
    static func next(_ value: Double, up: Bool, by step: Double,
                     in range: ClosedRange<Double>) -> Double {
        // A value a hair off a step (a slider's position mapped back, 3400.0000000000005) counts as
        // on it, or rounding the wrong way would leave it where it is.
        var q = value / step
        if abs(q - q.rounded()) < 1e-9 { q = q.rounded() }
        let v = up ? (q.rounded(.down) + 1) * step : (q.rounded(.up) - 1) * step
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// The nearest multiple of `step`, within `range`, or an end of the range if that's nearer
    /// (so an end that isn't a multiple, a scale's 1541 K say, can still be dragged to).
    static func snap(_ value: Double, to step: Double, in range: ClosedRange<Double>) -> Double {
        let m = min(max((value / step).rounded() * step, range.lowerBound), range.upperBound)
        if abs(value - range.lowerBound) < abs(m - value) { return range.lowerBound }
        if abs(value - range.upperBound) < abs(m - value) { return range.upperBound }
        return m
    }

    /// Settings: sliders (and the Digital Crown) snap to the round steps. On by default.
    static let snapKey = "snapSliders"
    static var snaps: Bool { UserDefaults.standard.object(forKey: snapKey) as? Bool ?? true }

    /// What a slider snaps to: the round step, or 1 with snapping off (or a fine drag).
    static func snapStep(for range: ClosedRange<Double>, snapping: Bool) -> Double {
        snapping ? coarse(for: range) : 1
    }
}
