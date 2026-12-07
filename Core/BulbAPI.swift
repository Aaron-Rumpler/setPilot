import Foundation

/// The methods the bulb takes over local UDP (firmware 1.38.0, ESP25_SHRGB_01): 36 of the 75 or
/// so in its method table. The rest are refused over UDP, so they aren't listed (the console still
/// sends any name typed). For the console's method menu and templates, and the device info list.
/// See docs/UDP-API.md.
enum BulbAPI {
    enum Kind: String, CaseIterable {
        case read = "Reads"
        case action = "Actions"
        case write = "Writes"

        /// For one method.
        var badge: String {
            switch self {
            case .read: "Read"
            case .action: "Action"
            case .write: "Write"
            }
        }
    }

    struct Method: Identifiable {
        let name: String
        let kind: Kind
        let summary: String
        /// Params to start from, as JSON.
        var template = "{}"
        /// The same while Advanced Light Options is on, if it differs (with a light's parts, say).
        var advancedTemplate: String? = nil
        /// Set for anything that changes what the bulb stores or how it's set up: the console asks
        /// before sending.
        var caution: String? = nil
        var id: String { name }
    }

    static func method(_ name: String) -> Method? { all.first { $0.name == name } }

    /// The reads, in the order the device info shows them: the light and the bulb's identity, its
    /// configuration, status, then features this bulb may not have.
    static var deviceInfo: [String] { all.filter { $0.kind == .read }.map(\.name) }

    /// The device info shown open to begin with.
    static let deviceInfoExpanded: Set<String> = ["getPilot", "getDevInfo", "getSystemConfig"]

    static let all: [Method] = [
        // Reads: the light and identity
        Method(name: "getPilot", kind: .read, summary: "The current light: state, colour or temperature or scene, dimming, speed, effect. On a light of several parts, devices is a part's number (0 the first, not a mask) and reads that part; the reply gives it back as a mask. Without it, the first part (firmware 1.39; untested here).",
               advancedTemplate: #"{"devices": 0}"#),
        Method(name: "getDevInfo", kind: .read, summary: "Device MACs, module and flash."),
        Method(name: "getSystemConfig", kind: .read,
               summary: "Identity: MAC, module, firmware, home and room IDs, region."),
        // Configuration
        Method(name: "getModelConfig", kind: .read, summary: "Hardware and colour configuration: CCT range, renderFactor, channel currents, PWM resolution. On a multi-zone light: devTotal (separately addressable parts), headTotal (lights), swHead and numHeads (how they're split into zones), hasGradient (whether it blends colours), lightType. devices (a mask) reads the lowest part's (firmware 1.39; untested here).",
               advancedTemplate: #"{"devices": 1}"#),
        Method(name: "getUserConfig", kind: .read, summary: "User settings: fadeIn and fadeOut, default dimming, power-on behaviour, dim-to-warm points."),
        Method(name: "getCctTable", kind: .read,
               summary: "A custom CCT table, if one is set (only the cloud can set one)."),
        Method(name: "getColorProfile", kind: .read,
               summary: "A colour profile, if one is set (only the cloud can set one)."),
        Method(name: "getPowerProfile", kind: .read, summary: "Power-profile configuration."),
        // Status
        Method(name: "getPower", kind: .read, summary: "Power metering."),
        Method(name: "getTime", kind: .read, summary: "The bulb's clock."),
        Method(name: "getEffect", kind: .read, summary: "The current effect (pulse, sync modes)."),
        Method(name: "getTelemetry", kind: .read, summary: "Runtime and telemetry counters."),
        Method(name: "getIotpOTAStatus", kind: .read, summary: "Firmware update status."),
        // Features
        Method(name: "getFavs", kind: .read, summary: "Favourites."),
        Method(name: "getScenario", kind: .read, summary: "Scenario configuration."),
        // Sensors and accessories (other WiZ products)
        Method(name: "getSensor", kind: .read, summary: "Sensor state."),
        Method(name: "getSensorConfig", kind: .read, summary: "Sensor configuration."),
        Method(name: "getLuxSensing", kind: .read, summary: "Lux-sensing state."),
        Method(name: "getAcc", kind: .read, summary: "Accessory state."),
        // SpaceSense (Wi-Fi motion sensing)
        Method(name: "getWifiBeaconing", kind: .read, summary: "SpaceSense Wi-Fi beaconing state."),
        Method(name: "getWifiProcessing", kind: .read,
               summary: "SpaceSense Wi-Fi processing state."),
        Method(name: "getWifiProcessingData", kind: .read, summary: "SpaceSense data."),

        // Actions
        Method(name: "registration", kind: .action,
               summary: "Registers a controller for syncPilot pushes to its port 38900 (register: true), or just asks for the MAC (register: false). setPilot registers every 20 s.",
               template: #"{"phoneIp": "1.2.3.4", "phoneMac": "AAAAAAAAAAAA", "register": false}"#),
        Method(name: "pulse", kind: .action,
               summary: "Identify blink: a brightness change (delta) for duration ms, then back. Keys medium confidence: delta, duration, cct, state. devices (a mask, below 256) blinks only those parts of a light of several (firmware 1.39; untested here).",
               template: #"{"delta": -50, "duration": 600}"#,
               advancedTemplate: #"{"delta": -50, "duration": 600, "devices": 1}"#),
        Method(name: "syncBroadcastPilot", kind: .action,
               summary: "Applies a broadcast pilot (group sync)."),
        Method(name: "syncAmbience", kind: .action, summary: "Ambience or music sync frame: orig, type, music, syncAreaId, transition. Needs a stream to do anything."),
        Method(name: "syncAccEvt", kind: .action, summary: "Accessory event sync."),
        Method(name: "syncScnrEvt", kind: .action, summary: "Scenario event sync."),
        Method(name: "camSelfTest", kind: .action, summary: "Diagnostic self-test.",
               caution: "Runs the bulb's diagnostic self-test."),
        Method(name: "setTest", kind: .action,
               summary: "Test harness: self_test, test_config, timeout, url, major_ver, minor_ver, build_ver.",
               caution: "A factory test harness; it takes a URL and version numbers."),

        // Writes
        Method(name: "setPilot", kind: .write,
               summary: "Sets the light: r g b c w (0–255), temp (1000–12000, clamped to the CCT range), sceneId, speed (only takes when sent alone), dimming, dimDelta, state, trans (fade ms), ratio (dual-head fittings, per pywizlight; untested here), devices (a mask of the parts of a light of several; firmware 1.39, untested here), and elm with a sceneId ≥ 266. Without state it switches the bulb on.",
               template: #"{"temp": 2700, "dimming": 50}"#),
        Method(name: "setState", kind: .write, summary: "Switches on or off, and nothing else (no fade: setPilot with state takes trans). Every part of a light of several: it takes no devices (firmware 1.39; untested here).",
               template: #"{"state": true}"#),
        Method(name: "setEffect", kind: .write,
               summary: "Effects and sync modes: pulse (pulse, duration, pulseCount, stepOff, preview), autobrightness (no sensor on this bulb), ambienceSync, musicSync, sportsSync. Shared keys: devices (a mask of a light's parts; only its lowest 8 bits count; firmware 1.39, untested here), type, state.",
               advancedTemplate: #"{"devices": 1}"#),
        Method(name: "setExtendedLightMode", kind: .write,
               summary: "Stores a scene in a permanent slot: id 1–20 (slot), elmId (the sceneId it plays as, ≥ 256), elm {modifier, support 17, steps of 13 numbers}, or delete: true. Firmware 1.39 is reported to need confTs (a number) as well to store one, and to do nothing if elmId and confTs are both what the slot has already: change confTs to store it again (untested here; the template has confTs only while \(AdvancedLight.settingName) is on).",
               template: #"{"id": 20, "elmId": 266, "elm": {"modifier": 1, "support": 17, "steps": [[0, 255, 60, 0, 0, 0, 0, 100, 2000, 2000, 0, 0, 0], [0, 0, 40, 255, 0, 0, 0, 100, 2000, 2000, 0, 0, 0]]}}"#,
               advancedTemplate: #"{"id": 20, "elmId": 266, "confTs": 1, "elm": {"modifier": 1, "support": 17, "steps": [[0, 255, 60, 0, 0, 0, 0, 100, 2000, 2000, 0, 0, 0], [0, 0, 40, 255, 0, 0, 0, 100, 2000, 2000, 0, 0, 0]]}}"#,
               caution: "Writes one of the bulb's stored scene slots, which may hold one of the WiZ app's custom scenes."),
        Method(name: "setSystemConfig", kind: .write,
               summary: "homeId, env and rgn (region), plus section version stamps.",
               caution: "Changes the bulb's home, environment or region, which the WiZ app and cloud rely on."),
        Method(name: "setUserConfig", kind: .write,
               summary: "The bulb's own settings (see getUserConfig); only the keys sent change. userConfigTs is required: 0 always applies; any other value applies unless it equals the stored one, and is stored. fadeIn, fadeOut (ms), dftDim (power-on %), startupMode (\"default\", \"wizclick\" or \"lastStatus\"), po and poRhy (after a power cut, restore the state and the Rhythm), minDimming, dim2WarmPoints (exactly five [kelvin, dimming] pairs), autoUpd.",
               template: #"{"userConfigTs": 0, "fadeIn": 450, "fadeOut": 500}"#,
               caution: "Changes the bulb's own settings for every app that uses it. Power-on settings only show at the next power-on."),
    ]
}
