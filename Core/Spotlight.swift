import AppIntents
import CoreSpotlight
import Foundation

// Presets and custom scenes in Spotlight: find one by name, and tapping it applies the preset or
// plays the scene. Tapping an item from an app always opens the app (the system's rule), so it
// opens as it was, without going to the scene's editor. The App Shortcuts (Apply Preset, Play
// Custom Scene) run from Spotlight without opening it.

extension PresetEntity: IndexedEntity {}

extension CustomSceneEntity: IndexedEntity {}

/// A custom scene from Spotlight (or Shortcuts' Open): plays it.
struct OpenCustomSceneIntent: OpenIntent {
    static let title: LocalizedStringResource = "Play Custom Scene"
    static let description = IntentDescription("Plays a custom scene on the bulb, switching it on.")
    static let isDiscoverable = false // Spotlight's; Shortcuts has the actions of these names

    @Parameter(title: "Custom Scene") var target: CustomSceneEntity

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        // Started by a person, so asked about first if it flashes (in the app, which this opens).
        let model = Shared.model
        let tapped = Date.now // its time counts from the tap, not from the end of this wait
        // Judged once the light's been read: by a stale speed, one that flashes at the real one
        // would go unasked, and be refused.
        if let error = await Scripting.readyToJudge(model) {
            throw WizIntentError(localizedStringResource: "\(error.message)")
        }
        if let scene = model.library.customScene(target.id), model.flashes(scene), Flashing.asks {
            // Once confirmed, through the shared runner (it waits for a bulb the launch is still
            // connecting to, and the status says why if it doesn't go).
            let id = target.id.uuidString
            // Keyed, so a second tap before it's answered isn't asked (and played) twice; prefixed,
            // so it can't be taken for a preset's ID.
            FlashingRequests.shared.ask(scene.name, unknown: model.cantJudge(scene),
                                        key: "scene:" + id) {
                // As asked about: not if it's been edited or deleted meanwhile.
                guard model.library.customScene(target.id) == scene else {
                    model.say("“\(scene.name)” was changed or deleted while being asked about; start it again")
                    return
                }
                Task {
                    let mark = model.actionMark
                    if let error = await Scripting.run(.customScene(id, power: true),
                                                       confirmed: true,
                                                       askedAbout: .customScene(scene),
                                                       on: model).error {
                        model.report(BulbReasons.statusLine(error.message), since: mark)
                    }
                }
            }
            return .result()
        }
        _ = try await script(.customScene(target.id.uuidString, power: true), asked: tapped)
        return .result()
    }
}

/// A preset from Spotlight (or Shortcuts' Open): applies it.
struct OpenPresetIntent: OpenIntent {
    static let title: LocalizedStringResource = "Apply Preset"
    static let description = IntentDescription(
        "Sets the bulb to one of your setPilot presets, switching it on if it's off.")
    static let isDiscoverable = false // Spotlight's; Shortcuts has the actions of these names

    @Parameter(title: "Preset") var target: PresetEntity

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await openPreset(target.id)
        return .result()
    }
}

/// A preset a person started from outside the app's windows, opening the app (Spotlight; a widget,
/// for one the app asks about first, WidgetShared/WidgetIntents.swift): asked about if it flashes,
/// or may (in the app, which this opens), applied otherwise.
@MainActor
func openPreset(_ id: UUID) async throws {
    let model = Shared.model
    let tapped = Date.now // its time counts from the tap, not from the end of this wait
    // Judged once the light's been read, as for a custom scene.
    if let error = await Scripting.readyToJudge(model) {
        throw WizIntentError(localizedStringResource: "\(error.message)")
    }
    if let preset = model.library.presets.first(where: { $0.id == id }), model.asksFirst(preset) {
        model.applyAsking(preset)
        return
    }
    // Not asked about: through the runner, which waits for a bulb the launch
    // is still connecting to.
    _ = try await script(.preset(id.uuidString), asked: tapped)
}

@MainActor
enum SpotlightIndex {
    private static let indexedKey = "spotlightIndexed"
    private static var pending: Task<Void, Never>?

    /// Indexes the presets and custom scenes as they are now, and takes out ones since deleted.
    /// Waits for edits to pause (a rename types a letter at a time).
    static func update(_ library: Library) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let presets = library.presets.map(PresetEntity.init)
            let scenes = library.customScenes.map { CustomSceneEntity(id: $0.id, name: $0.name) }
            let index = CSSearchableIndex.default()
            let before = Set((UserDefaults.standard.stringArray(forKey: indexedKey) ?? [])
                                 .compactMap(UUID.init(uuidString:)))
            let now = Set(presets.map(\.id) + scenes.map(\.id))
            let gone = Array(before.subtracting(now))
            // Kept as indexed until they're out of the index, so a failed removal is tried again.
            var stillIndexed: [UUID] = []
            if !gone.isEmpty {
                do {
                    try await index.deleteAppEntities(identifiedBy: gone, ofType: PresetEntity.self)
                    try await index.deleteAppEntities(identifiedBy: gone,
                                                      ofType: CustomSceneEntity.self)
                } catch {
                    stillIndexed = gone
                }
            }
            try? await index.indexAppEntities(presets)
            try? await index.indexAppEntities(scenes)
            // Added to what's noted now, not replacing it: a newer run (this one cancelled
            // meanwhile, or not) may have noted its own, and what this one indexed must be noted
            // too, or a deleted item it added would stay in the index.
            let removed = Set(gone).subtracting(stillIndexed)
            let noted = Set((UserDefaults.standard.stringArray(forKey: indexedKey) ?? [])
                                .compactMap(UUID.init(uuidString:)))
            let indexed = noted.union(before).subtracting(removed).union(now)
            UserDefaults.standard.set(indexed.map(\.uuidString), forKey: indexedKey)
        }
    }
}

/// Tells Siri when presets are applied, so Siri Suggestions, the Lock Screen and the Smart Stack
/// can offer them at the times you use them.
@MainActor
enum SiriDonation {
    static func applied(_ preset: Preset) {
        let intent = ApplyPresetIntent(preset: PresetEntity(preset))
        Task { _ = try? await IntentDonationManager.shared.donate(intent: intent) }
    }
}
