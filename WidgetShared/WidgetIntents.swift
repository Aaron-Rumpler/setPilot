import AppIntents
import Foundation
import WidgetKit

// Built into the iPhone app, the iPhone and Mac widget extensions (widgets and Control Center
// controls) and the tests; the Mac app doesn't have it.
//
// On iPhone the intents are LiveActivityIntents so the system runs them in the app's process, in
// the background, where the app's connection to the bulb lives (`WidgetPerformer.handler`, set at
// launch). On the Mac, and on iPhone if one ever runs in the extension instead, they send the
// request themselves with what the app left in the App Group (`QuickBulb`).

struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"
    static let defaultQuery = PresetQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ preset: Preset) {
        id = preset.id
        name = preset.name
    }
}

struct PresetQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PresetEntity] {
        // In the order asked (a widget's chosen presets keep theirs).
        let presets = WidgetPerformer.presets
        return identifiers.compactMap { id in presets.first { $0.id == id } }.map(PresetEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [PresetEntity] {
        WidgetPerformer.presets.map(PresetEntity.init)
    }
}

/// On iPhone the widgets' actions run in the app (a Live Activity intent), on its connection; the
/// Mac has no such thing, and runs them in the widget extension, which sends them itself.
#if os(iOS)
typealias WidgetActionIntent = LiveActivityIntent
#else
typealias WidgetActionIntent = AppIntent
#endif

enum WidgetCommand: Sendable {
    case applyPreset(UUID)
    case power(Bool?) // nil toggles
    case dimDelta(Int)
}

enum WidgetPerformer {
    /// Set by the app; nil in the extension.
    @MainActor static var handler: (@MainActor (WidgetCommand) async throws -> Void)?
    /// Set by the iPhone app: a preset tapped in a widget that it asks about first
    /// (OpenPresetWidgetIntent), started as from Spotlight. Nil in the extension.
    @MainActor static var opener: (@MainActor (UUID) async throws -> Void)?
    /// Set by the app: its own presets, for Shortcuts and Siri, which run in the app.
    /// Without it (the extension), those it left in the App Group, which a build without App
    /// Groups has none of.
    @MainActor static var library: (@MainActor () -> [Preset])?

    @MainActor static var presets: [Preset] { library?() ?? SharedStore.presets }

    @MainActor
    static func perform(_ command: WidgetCommand) async throws {
        if let handler {
            // In the app: it reloads what changed itself (WidgetPublisher), and WidgetKit the
            // widget that ran this.
            try await handler(command)
            return
        } else {
            do {
                try await QuickBulb.perform(command)
                #if os(macOS)
                SharedStore.clearRefusal() // worked: an earlier tap's reason isn't said later
                #endif
            } catch {
                #if os(macOS)
                // The system shows nothing of a control's error (a widget's either): the app says
                // why when it's next opened (a flashing preset on the Preset control, say). Not
                // for one the system stopped (near its time limit): there's no reason to give.
                if !(error is CancellationError) {
                    let why = (error as? WidgetError).map {
                        String(localized: $0.localizedStringResource)
                    } ?? error.localizedDescription
                    SharedStore.noteRefusal(why)
                }
                #endif
                throw error
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }
}

struct WidgetError: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
}

struct ApplyPresetWidgetIntent: WidgetActionIntent {
    static let title: LocalizedStringResource = "Apply Preset"
    static let isDiscoverable = false

    @Parameter(title: "Preset")
    var preset: PresetEntity?

    init() {}
    init(preset: PresetEntity?) { self.preset = preset }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let preset else {
            throw WidgetError(localizedStringResource: "Choose a preset for this control.")
        }
        try await WidgetPerformer.perform(.applyPreset(preset.id))
        return .result()
    }
}

/// A preset the app asks about first, from a widget: one that flashes, or one of the bulb's stored
/// scenes or a custom scene with numbers of its own (which may), while "Ask before playing it" is
/// on (SharedStore.asksFirst). A widget can't ask, so the tap opens the app, which does (as for
/// Spotlight), rather than failing. (Not the Preset control: it has one action, so it refuses one.)
/// On iPhone this runs in the app, which it opens (it's in both, as WatchLinkIntent is); the Mac's
/// widgets run their intents in the extension, so there it opens the app with a link
/// (setpilot://open-preset, with the App Group's token, taken by the app delegate in
/// setPilot/App.swift), which goes the same way.
struct OpenPresetWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Preset"
    static let isDiscoverable = false
    #if os(iOS)
    static let openAppWhenRun = true
    #endif

    @Parameter(title: "Preset")
    var preset: PresetEntity?

    init() {}
    init(preset: PresetEntity?) { self.preset = preset }

    #if os(iOS)
    @MainActor
    func perform() async throws -> some IntentResult {
        guard let preset else {
            throw WidgetError(localizedStringResource: "Choose a preset for this widget.")
        }
        // (Nil only in the extension, which has nothing to ask with: the app it
        // opens shows the light.)
        try await WidgetPerformer.opener?(preset.id)
        return .result()
    }
    #else
    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        // With the app's token: a link without it (from a web page, say) is refused as others are.
        let token = SharedStore.openToken ?? ""
        guard let preset, let url =
            URL(string: "setpilot://open-preset?id=\(preset.id.uuidString)&token=\(token)") else {
            throw WidgetError(localizedStringResource: "Choose a preset for this widget.")
        }
        return .result(opensIntent: OpenURLIntent(url))
    }
    #endif
}

struct PowerToggleIntent: SetValueIntent, WidgetActionIntent {
    static let title: LocalizedStringResource = "Switch the Bulb On or Off"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await WidgetPerformer.perform(.power(value))
        return .result()
    }
}

struct DimStepIntent: WidgetActionIntent {
    static let title: LocalizedStringResource = "Make Brighter or Dimmer"
    static let isDiscoverable = false

    @Parameter(title: "Step")
    var step: Int

    init() {}
    init(step: Int) { self.step = step }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await WidgetPerformer.perform(.dimDelta(step))
        return .result()
    }
}

/// Configuration for the preset control in Control Center.
struct PresetControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Preset"

    @Parameter(title: "Preset")
    var preset: PresetEntity?

    init() {}
}
