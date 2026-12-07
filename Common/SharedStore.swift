import Foundation

/// What an app shares with its widgets and controls, in the App Group's user defaults: the
/// bulb's last state, the presets (with their custom scenes' swatches), and what a widget's
/// action needs to send itself (the bulb's address, each preset's ready-made setPilot
/// parameters, which ones to ask about first, and the controls' fade). The Mac's actions always
/// send it themselves; the iPhone's only when the system runs the action in the extension. On the
/// Mac, also the token its widgets' links to the app carry and why a tap did nothing; on the watch,
/// how presets are used (for the complications' relevance) and the controls' taps still waiting to
/// be sent (`WatchLinkInbox`). Without the App Group (it needs the entitlement) this falls back to
/// the process's own defaults, and widgets just show nothing useful.
enum SharedStore {
    #if os(macOS)
    /// On the Mac, Team-ID prefixed (no provisioning profile needed), from the Info.plist key the
    /// build fills in; nil in an ad-hoc build, which has no team.
    static let group: String? = {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "SetPilotAppGroup") as? String
        else { return nil }
        let team = id.prefix { $0 != "." }
        return team.count == 10
               && team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) ? id : nil
    }()
    #else
    static let group: String? = "group.nz.aaronrumpler.setPilot"
    #endif
    #if WIZ_APP_GROUPS
    static let defaults = group.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    #else
    // Built without App Groups (Account.xcconfig): nothing is shared, widgets show placeholders.
    static let defaults = UserDefaults.standard
    #endif

    /// Whether the App Group is there to share through (not in a Mac build without a team).
    #if WIZ_APP_GROUPS
    static let isShared = group != nil
    #else
    static let isShared = false
    #endif

    static let snapshotKey = "shared.snapshot"
    static let presetsKey = "shared.presets"
    static let presetParamsKey = "shared.presetParams"
    /// The presets a widget tap doesn't play itself while the app asks before a scene that
    /// flashes: it opens the app, which asks first. Their IDs (none with the question off).
    static let flashingPresetsKey = "shared.flashingPresets"
    /// Those of them that play one of the bulb's stored scenes, or a custom scene whose advanced
    /// settings make its timing unknown (which may flash: they can't be judged): their IDs.
    static let storedPresetsKey = "shared.storedPresets"
    /// Whether the app asked before a scene that flashes when it last listed them (true if not
    /// known): with it off, a preset is listed only as the Mac app quits.
    static let asksKey = "shared.asks"
    static let addressKey = "shared.address"
    static let customScenesKey = "shared.customScenes"
    /// The controls' fade (trans, ms), if any, for widget actions that send themselves.
    static let controlsTransKey = "shared.controlsTrans"
    /// A random token the Mac app keeps here, which its widgets' and controls' links to it carry
    /// (setpilot://open-preset): only they can read it, so a link from anywhere else, without
    /// it, is refused as other links are.
    static let openTokenKey = "shared.openToken"
    static var openToken: String? { defaults.string(forKey: openTokenKey) }

    static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static var snapshot: LightSnapshot? { load(snapshotKey) }
    static var presets: [Preset] { load(presetsKey) ?? [] }
    static var customScenes: [CustomSceneSummary] { load(customScenesKey) ?? [] }
    /// Whether a widget's tap on a preset opens the app to be asked about it (flashingPresetsKey).
    static func asksFirst(_ id: UUID) -> Bool {
        (defaults.stringArray(forKey: flashingPresetsKey) ?? []).contains(id.uuidString)
    }

    /// Why a widget's or control's tap that ran outside the app (the Mac's run in their
    /// extension) did nothing, with when: the system shows nothing of it, so the app says it in
    /// its status line when it's next opened.
    static let refusalKey = "shared.refusal"

    static func noteRefusal(_ text: String, at date: Date = .now) {
        defaults.set(["text": text, "at": date.timeIntervalSince1970], forKey: refusalKey)
    }

    /// A later tap worked: an earlier one's reason is no longer what the light shows.
    static func clearRefusal() {
        defaults.removeObject(forKey: refusalKey)
    }

    /// The reason noted, once, if it's recent enough to be about a tap the person remembers.
    static func takeRefusal(at now: Date = .now) -> String? {
        guard let noted = defaults.dictionary(forKey: refusalKey) else { return nil }
        defaults.removeObject(forKey: refusalKey)
        guard let text = noted["text"] as? String, let at = noted["at"] as? Double,
              now.timeIntervalSince1970 - at < 600 else { return nil }
        return text
    }

    /// A preset's swatch, with custom scenes looked up in the shared summaries.
    static func swatch(_ colour: LightColour) -> RGB? {
        if case let .custom(id, _) = colour { return customScenes.first { $0.id == id }?.swatch }
        return colour.swatch
    }
}
