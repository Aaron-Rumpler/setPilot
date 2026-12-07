import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Edits one custom scene: its name and steps (1–12), with a Play button.
struct CustomSceneEditor: View {
    @Environment(\.confirmFlashing) private var confirmFlashing
    let model: Model
    let sceneID: UUID
    /// The step being edited (the first, until one is chosen).
    @State private var selected: UUID?
    /// The step a dragged step is over, which it would take the place of.
    @State private var dropTarget: UUID?
    /// The step inspector: open from the start beside the scene on the Mac; on iPhone (a sheet)
    /// when a step is tapped.
    #if os(macOS)
    @State private var showsStep = true
    #else
    @State private var showsStep = false
    #endif
    @AppStorage(Flashing.warnKey) private var warnsFlashing = true
    /// Settings › Advanced Light Options: the raw values are shown (and sent) only while it's on.
    @AppStorage(AdvancedLight.key) private var advanced = false
    @State private var showsAdvanced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let binding = sceneBinding {
            Form {
                if let note = model.library.newerNote(Library.customScenesKey) {
                    Section { Label(note, systemImage: "info.circle").foregroundStyle(.secondary) }
                }
                Section {
                    NameField(name: binding.name, untitled: "Untitled Scene")
                        .disabled(locked)
                    HStack {
                        Button {
                            // At speed 100, so the preview shows the steps as timed. Judged at
                            // the bulb's speed too, which it plays at until its own arrives.
                            // On the Mac, a number being typed reaches the step only once
                            // its field ends editing.
                            #if os(macOS)
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            #endif
                            DispatchQueue.main.async {
                                if let scene = model.library.customScene(sceneID) {
                                    confirmFlashing(scene.name,
                                                    flashes: model.flashes(scene, speed: 100),
                                                    unknown: model.cantJudge(scene, speed: 100)) {
                                        model.playAsked(scene, speed: 100)
                                    }
                                }
                            }
                        } label: {
                            Label(isPlaying ? "Play Again" : "Play on Bulb",
                                  systemImage: "play.fill")
                        }
                        .disabled(!model.canControl)
                        if isPlaying {
                            Label("Playing", systemImage: "waveform")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        // As it plays: its raw values only while they're sent.
                        let played = binding.wrappedValue.played(advanced: advanced)
                        if warnsFlashing, !played.judged(atSpeed: 100) {
                            Label(Flashing.unknownWarning,
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else if warnsFlashing, Flashing.flashes(played) {
                            // By its modifier alone (not its steps): expected, not tested.
                            Label(!played.canBeJudged && played.knownFast(atSpeed: 100)
                                  ? Flashing.expectedWarning
                                  : Flashing.warning,
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else if warnsFlashing, Flashing.flashes(played, speed: 200) {
                            // As timed it doesn't; played faster (a speed over 100) it can.
                            Label(Flashing.fasterWarning, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        Text("The bulb steps through these in order and repeats. Changes take effect the next time it's played. The bulb can't store or read back setPilot's scenes, so they're kept on this device.")
                    }
                }
                Section {
                    Picker("Timing", selection: binding.timing) {
                        ForEach(CustomScene.Timing.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Picker("Start At", selection: startStep(binding)) {
                        // Only the steps that are played (the first 12) can be the start.
                        ForEach(0..<binding.wrappedValue.sentSteps, id: \.self) {
                            Text("Step \($0 + 1)").tag($0)
                        }
                    }
                    if advanced { advancedSettings(binding) }
                } header: {
                    Text("Playback")
                } footer: {
                    Text(playbackNote(binding.wrappedValue))
                }
                .disabled(locked)
                // Live, while previewing: the two settings that apply to a playing scene.
                Section {
                    LiveSlider(label: "Speed", range: ItemLimits.speed.asDouble,
                               value: model.binding(\.speed))
                    LiveSlider(label: "Brightness", range: model.minDimming...100, unit: "%",
                               value: model.binding(\.dimming))
                } header: {
                    Text("Preview")
                } footer: {
                    Text("Sent straight away, as with the main controls. Speed only applies while a scene is playing.")
                }
                .disabled(!model.canControl)
                // The steps as a strip of chips; only the chosen one's settings below, so moving
                // between steps doesn't mean scrolling past every other step's.
                Section {
                    stepStrip(binding)
                } header: {
                    Text("Steps")
                } footer: {
                    Text(stepsNote(binding.wrappedValue))
                }
                // Not disabled when locked: choosing a step only shows it (adding
                // is, in the strip).
            }
            .formStyle(.grouped)
            .navigationTitle(binding.wrappedValue.name)
            // The chosen step's settings, beside the scene (on iPhone, a sheet).
            .inspector(isPresented: $showsStep) {
                // Locked, the step's settings and actions are disabled, not Previous and Next.
                Form { stepSection(binding) }
                    .formStyle(.grouped)
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
            }
            .toolbar {
                ToolbarItem {
                    Button {
                        showsStep.toggle()
                    } label: { Label("Step", systemImage: "sidebar.trailing") }
                        .help("Show or hide the chosen step's settings")
                }
            }
        } else {
            Text("No scene selected").foregroundStyle(.secondary)
        }
    }

    /// The chosen step: its place, previous and next, its actions, and its settings.
    @ViewBuilder private func stepSection(_ binding: Binding<CustomScene>) -> some View {
        if let i = selectedIndex(binding.wrappedValue) {
            let id = binding.wrappedValue.steps[i].id
            Section {
                StepEditor(
                    step: stepBinding(binding, id),
                    kelvinRange: Int(model.tempRange.lowerBound)...Int(model.tempRange.upperBound),
                    levelRange: ItemLimits.percent,
                    ownTiming: ownTiming(binding.wrappedValue),
                    advanced: advanced)
                    .disabled(locked)
                    .id(id)
            } header: {
                HStack(spacing: 10) {
                    Text("Step \(i + 1) of \(binding.wrappedValue.steps.count)")
                    Spacer()
                    Button {
                        selectStep(binding, from: id, by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(i == 0)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Previous step (⌘[)")
                    .accessibilityLabel("Previous step")
                    Button {
                        selectStep(binding, from: id, by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(i >= binding.wrappedValue.steps.count - 1)
                    .keyboardShortcut("]", modifiers: .command)
                    .help("Next step (⌘])")
                    .accessibilityLabel("Next step")
                    stepMenu(binding, index: i, id: id)
                        .disabled(locked)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    /// elm's own fields (with Advanced Light Options on), tucked away unless the scene has a raw
    /// value for one: a box each, ticked to send a raw value.
    private func advancedSettings(_ scene: Binding<CustomScene>) -> some View {
        let s = scene.wrappedValue
        return DisclosureGroup(isExpanded: $showsAdvanced) {
            ForEach(ElmField.allCases, id: \.self) { field in
                RawValueRow(label: field.rawValue,
                            value: Binding(get: { scene.wrappedValue[raw: field] },
                                           set: { scene.wrappedValue[raw: field] = $0 }),
                            plain: s.plainValue(field), replaces: field.setPilotSends,
                            rejection: s[raw: field]
                                .flatMap { field.rejection($0, steps: s.sentSteps) },
                            about: field.about)
            }
            Text("Tick one to send a number of your own: for modifier, support and initStep in place of setPilot's, and for the others, which setPilot leaves out, as well. gradient and gradientStatic go as true, or false for 0. Each is sent only while \(AdvancedLight.settingName) is on. What each does is as firmware 1.39 plays it; a multi-zone light's is untested here. At speed 0, a multi-zone light plays every scene from a random step, whatever its modifier (one of a single part as a fixed layout; each of several parts a step at a time), so while this option's on setPilot sends the speed with the scene as well as after it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("A value other than setPilot's (or the bulb's default, for one it leaves out) means setPilot can't tell how fast the scene changes the light, so it's asked about as one that may flash, and a faster speed for it playing is held back. With modifier \(Flashing.fastSpeeds), a multi-zone light is expected to change about 3 times a second or more (not tested here), so the scene is asked about as one that flashes quickly.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if model.layout?.blends == false {
                Text("This light doesn't blend colours, so gradient and gradientStatic do nothing on it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } label: {
            LabeledContent("Advanced", value: s.raw == nil ? "None" : "In Use")
        }
        .onAppear { showsAdvanced = s.raw != nil }
    }

    /// Under Playback: how the steps are timed (as it plays).
    private func playbackNote(_ scene: CustomScene) -> String {
        let played = scene.played(advanced: advanced)
        if let modifier = played[raw: .modifier], modifier != scene.timing.rawValue {
            return "A modifier of \(modifier) is sent in place of this timing (under Advanced): how the light uses the steps' times with it is up to the light."
        }
        let timing = scene.timing == .steps
            ? "Each step holds and fades for as long as it says."
            : "The bulb uses these times for every step instead of their own."
        // Hidden while the option's off: said, so they aren't forgotten.
        guard !advanced, scene.usesAdvanced else { return timing }
        return timing + " This scene has raw values of its own, which aren't sent while \(AdvancedLight.settingName) is off."
    }

    /// Whether the scene uses each step's own hold and fade, as it plays.
    private func ownTiming(_ scene: CustomScene) -> Bool {
        scene.played(advanced: advanced).ownTiming
    }

    /// The chosen step's place, or the first step's.
    private func selectedIndex(_ scene: CustomScene) -> Int? {
        guard !scene.steps.isEmpty else { return nil }
        return scene.steps.firstIndex { $0.id == selected } ?? 0
    }

    /// One step, looked up by its ID each time (the steps can change under it: iCloud, moves).
    private func stepBinding(_ scene: Binding<CustomScene>,
                             _ id: UUID) -> Binding<CustomScene.Step> {
        let fallback = scene.wrappedValue.steps.first { $0.id == id } ?? CustomScene.Step()
        return Binding(
            get: { scene.wrappedValue.steps.first { $0.id == id } ?? fallback },
            set: { new in
                if let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) {
                    scene.wrappedValue.steps[i] = new
                }
            }
        )
    }

    /// Every step as a chip (its colour, number and times); click one to edit it, drag one onto
    /// another to move it there, or right-click (on iPhone, touch and hold) one for its actions.
    /// Add stays in view at the end, outside the scrolling chips.
    private func stepStrip(_ scene: Binding<CustomScene>) -> some View {
        let steps = scene.wrappedValue.steps
        let current = selectedIndex(scene.wrappedValue)
        // (a raw initStep's, if sent)
        let start = scene.wrappedValue.played(advanced: advanced).playedStart
        return HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 8) {
                        ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                            reorderable(scene, id: step.id) {
                                Button {
                                    selected = step.id
                                    showsStep = true
                                } label: {
                                    StepChip(step: step, number: i + 1, isStart: i == start,
                                             isSelected: i == current,
                                             ownTiming: ownTiming(scene.wrappedValue))
                                }
                                .buttonStyle(.plain)
                            }
                            // One past the steps that go (from a file or a newer build):
                            // shown, but not played.
                            .opacity(i >= CustomScene.maxSteps ? 0.4 : 1)
                            .help(i >= CustomScene.maxSteps ? "Not played: a scene plays its first \(CustomScene.maxSteps) steps" : "")
                            .contextMenu { stepActions(scene, id: step.id).disabled(locked) }
                            .id(step.id)
                            .accessibilityLabel("Step \(i + 1)\(i == start ? ", the start" : "")\(i >= CustomScene.maxSteps ? ", not played" : "")")
                            .accessibilityValue(
                                step.spokenSummary(ownTiming: ownTiming(scene.wrappedValue)))
                            .accessibilityHint("Shows the step's settings")
                            .accessibilityAddTraits(i == current ? .isSelected : [])
                            // For VoiceOver: moving a step without dragging it.
                            .accessibilityActions {
                                if !locked {
                                    if i > 0 {
                                        Button("Move Left") { moveStep(scene, step.id, by: -1) }
                                    }
                                    if i < steps.count - 1 {
                                        Button("Move Right") { moveStep(scene, step.id, by: 1) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: selected) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id) }
                }
            }
            Button {
                addStep(scene)
            } label: {
                Image(systemName: "plus")
                    .font(.title3)
                    .frame(width: 44, height: 64)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(steps.count >= CustomScene.maxSteps || locked)
            .help("Add a step after the chosen one (a copy of it)")
            .accessibilityLabel("Add step")
        }
    }

    /// A chip that can be dragged onto another, to take that one's place; outlined while one is
    /// over it. Not while locked.
    @ViewBuilder private func reorderable<Chip: View>(_ scene: Binding<CustomScene>, id: UUID,
                                                      @ViewBuilder chip: () -> Chip) -> some View {
        if locked {
            chip()
        } else {
            chip()
                .overlay {
                    if dropTarget == id {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor,
                                          style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    }
                }
                .draggable(StepDrag(id: id))
                .dropDestination(for: StepDrag.self) { items, _ in
                    guard let dragged = items.first,
                          let to =
                              scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else {
                        return false
                    }
                    return moveStep(scene, dragged.id, to: to)
                } isTargeted: { over in
                    if over { dropTarget = id } else if dropTarget == id { dropTarget = nil }
                }
        }
    }

    /// Selects the step `offset` away from `id`, found as the steps are now (they can change under
    /// the view: iCloud).
    private func selectStep(_ scene: Binding<CustomScene>, from id: UUID, by offset: Int) {
        let steps = scene.wrappedValue.steps
        guard let i = steps.firstIndex(where: { $0.id == id }),
              steps.indices.contains(i + offset) else { return }
        selected = steps[i + offset].id
    }

    /// A copy of the chosen step, after it, and chosen.
    private func addStep(_ scene: Binding<CustomScene>) {
        if let i = selectedIndex(scene.wrappedValue) {
            duplicateStep(scene, scene.wrappedValue.steps[i].id)
        } else {
            insert(scene, CustomScene.Step(), at: 0)
        }
    }

    /// A copy of the step, after it, and chosen. A newer build's fields on the step go with it,
    /// as with a duplicated scene.
    private func duplicateStep(_ scene: Binding<CustomScene>, _ id: UUID) {
        guard scene.wrappedValue.steps.count < CustomScene.maxSteps,
              let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
        var copy = scene.wrappedValue.steps[i]
        copy.id = UUID()
        // Before it's added (and saved).
        model.library.copyElementExtras(in: scene.wrappedValue.id, list: "steps", from: id,
                                        to: copy.id)
        insert(scene, copy, at: i + 1)
    }

    /// A new step just before or after the step, chosen.
    private func insertStep(_ scene: Binding<CustomScene>, beside id: UUID, after: Bool) {
        guard let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
        insert(scene, CustomScene.Step(), at: after ? i + 1 : i)
    }

    /// Puts `step` in at `index` and chooses it, the start step (and a raw initStep) staying with
    /// its step. Up to the most steps, checked here as the steps can change while a menu is open
    /// (iCloud).
    private func insert(_ scene: Binding<CustomScene>, _ step: CustomScene.Step, at index: Int) {
        var s = scene.wrappedValue
        guard s.steps.count < CustomScene.maxSteps else { return }
        let before = s.steps.map(\.id)
        let at = min(max(index, 0), s.steps.count)
        let start = s.sentStart
        s.steps.insert(step, at: at)
        s.startStep = start >= at && at < s.steps.count - 1 ? start + 1 : start
        s.keepRawStart(stepsBefore: before)
        scene.wrappedValue = s
        selected = step.id
    }

    /// Deletes the step, never the last one. If it was the chosen one, the step now in its place
    /// is chosen. The start step (and a raw initStep) stays with its step, or its place: the
    /// step it starts on as played (`sentStart`).
    private func deleteStep(_ scene: Binding<CustomScene>, _ id: UUID) {
        var s = scene.wrappedValue
        guard s.steps.count > 1, let i = s.steps.firstIndex(where: { $0.id == id }) else { return }
        let before = s.steps.map(\.id)
        let chosen = selectedIndex(s).map { s.steps[$0].id }
        let start = s.sentStart
        s.steps.remove(at: i)
        s.startStep = start > i ? start - 1 : min(start, s.steps.count - 1)
        s.keepRawStart(stepsBefore: before)
        scene.wrappedValue = s
        selected = chosen == id ? s.steps[min(i, s.steps.count - 1)].id : chosen
    }

    /// Moves the step to place `to`, the start (and a raw initStep) and the chosen step staying
    /// with their steps. The start is the step it starts on as played (`sentStart`); moved past
    /// the steps played, it's the last of them. Whether it moved.
    @discardableResult
    private func moveStep(_ scene: Binding<CustomScene>, _ id: UUID, to: Int) -> Bool {
        var s = scene.wrappedValue
        guard let i = s.steps.firstIndex(where: { $0.id == id }), s.steps.indices.contains(to),
              to != i else { return false }
        let before = s.steps.map(\.id)
        let start = s.steps[s.sentStart].id
        let chosen = selectedIndex(s).map { s.steps[$0].id }
        s.steps.insert(s.steps.remove(at: i), at: to)
        s.startStep = min(s.steps.firstIndex { $0.id == start } ?? 0, CustomScene.maxSteps - 1)
        s.keepRawStart(stepsBefore: before)
        scene.wrappedValue = s
        selected = chosen
        return true
    }

    /// Moves the step one place left (-1) or right (1).
    private func moveStep(_ scene: Binding<CustomScene>, _ id: UUID, by offset: Int) {
        guard let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
        moveStep(scene, id, to: i + offset)
    }

    /// The start step, as it plays: one of the steps that are played (a raw initStep's, while
    /// Advanced Light Options is on and it's one of those). Set, a raw initStep goes with it
    /// (CustomScene.setStart).
    private func startStep(_ scene: Binding<CustomScene>) -> Binding<Int> {
        Binding(
            get: { scene.wrappedValue.played(advanced: advanced).playedStart },
            set: { scene.wrappedValue.setStart($0) }
        )
    }

    /// Under the steps: how many go, and about Level.
    private func stepsNote(_ scene: CustomScene) -> String {
        let count = scene.steps.count > CustomScene.maxSteps
            ? "Only the first \(CustomScene.maxSteps) steps are played; the dimmed ones after them aren't sent."
            : "Up to \(CustomScene.maxSteps) steps."
        return count + " Level dims steps of only warm or cool white; most colours look much the same until it's very low. To dim the whole scene, use Brightness above."
    }

    /// Not edited while the stored scenes are a newer build's: changes would be lost. The steps
    /// can still be chosen and looked at.
    private var locked: Bool { !model.library.canEdit(Library.customScenesKey) }

    private var isPlaying: Bool {
        model.mode == .scene && model.sceneId == Scenes.inlineCustom
            && model.knownCustomScene?.id == sceneID
    }

    private var sceneBinding: Binding<CustomScene>? {
        let lib = model.library
        guard let scene = lib.customScene(sceneID) else { return nil }
        return Binding(
            get: { lib.customScene(sceneID) ?? scene },
            set: { new in
                // (the views are disabled too)
                guard lib.canEdit(Library.customScenesKey) else { return }
                if let i = lib.customScenes.firstIndex(where: { $0.id == sceneID }) {
                    lib.customScenes[i] = new
                }
            }
        )
    }

    /// The chosen step's actions, as a menu.
    private func stepMenu(_ scene: Binding<CustomScene>, index: Int, id: UUID) -> some View {
        Menu {
            stepActions(scene, id: id)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Step \(index + 1) actions")
    }

    /// A step's actions, in the chosen step's menu and each chip's context menu. Each looks the
    /// step up again by `id` when chosen, as the steps can change while the menu is open (iCloud).
    @ViewBuilder private func stepActions(_ scene: Binding<CustomScene>, id: UUID) -> some View {
        let steps = scene.wrappedValue.steps
        let i = steps.firstIndex { $0.id == id } ?? 0
        let full = steps.count >= CustomScene.maxSteps
        Button("Duplicate") { duplicateStep(scene, id) }.disabled(full)
        Button("Insert Step Before") { insertStep(scene, beside: id, after: false) }.disabled(full)
        Button("Insert Step After") { insertStep(scene, beside: id, after: true) }.disabled(full)
        Divider()
        Button("Make Start Step") {
            if let j = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) {
                startStep(scene).wrappedValue = j
            }
        }
        // (one after those played: never played)
        .disabled(i == startStep(scene).wrappedValue || i >= CustomScene.maxSteps)
        Divider()
        Button("Move Left") { moveStep(scene, id, by: -1) }.disabled(i == 0)
        Button("Move Right") { moveStep(scene, id, by: 1) }.disabled(i >= steps.count - 1)
        Divider()
        Button("Delete", role: .destructive) { deleteStep(scene, id) }.disabled(steps.count <= 1)
    }
}

/// One keyframe: colour (RGBCW, a temperature, or dark), level, hold and fade, and how much the
/// hold and fade vary.
struct StepEditor: View {
    @Binding var step: CustomScene.Step
    /// The bulb's colour-temperature range (from getModelConfig; 2200–6500 K until it's known).
    var kelvinRange = 2200...6500
    /// The step's level: 0–100. It scales the channels before the bulb's dimming, so the bulb's
    /// minimum dimming doesn't apply to it.
    var levelRange = ItemLimits.percent
    /// The scene uses each step's hold and fade (not one of the bulb's fixed timings).
    var ownTiming = true
    /// Advanced Light Options is on: the step's raw values are shown.
    var advanced = false

    var body: some View {
        HStack {
            Picker("Colour", selection: $step.kind) {
                Text("RGBCW").tag(CustomScene.Step.Kind.rgbcw)
                Text("Temperature").tag(CustomScene.Step.Kind.temperature)
                Text("Dark").tag(CustomScene.Step.Kind.dark)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            RoundedRectangle(cornerRadius: 5)
                .fill((step.colour.swatch?.color ?? .black)
                          .opacity(Double(max(step.level, 15)) / 100))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                .frame(width: 36, height: 22)
                .accessibilityElement()
                .accessibilityLabel("Step colour")
                .accessibilityValue(step.spokenColour)
        }
        if step.dark {
            Text("No light: every channel at 0.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if step.useTemp {
            IntSliderRow(label: "Temperature", value: $step.temp, range: kelvinRange, kelvin: true,
                         tint: ColourTemperature.color(kelvin: Double(step.temp)))
        } else {
            IntSliderRow(label: "Red", value: $step.r, range: ItemLimits.channel, tint: .red)
            IntSliderRow(label: "Green", value: $step.g, range: ItemLimits.channel, tint: .green)
            IntSliderRow(label: "Blue", value: $step.b, range: ItemLimits.channel, tint: .blue)
            IntSliderRow(label: "Cool white", value: $step.c, range: ItemLimits.channel,
                         tint: ColourTemperature.color(kelvin: 6500))
            IntSliderRow(label: "Warm white", value: $step.w, range: ItemLimits.channel,
                         tint: ColourTemperature.color(kelvin: 2700))
        }
        if !step.dark {
            IntSliderRow(label: "Level", value: $step.level, range: levelRange, unit: "%")
        }
        Group {
            MillisecondsRow(label: "Hold", value: $step.hold)
            MillisecondsRow(label: "Fade", value: $step.fade)
        }
        .disabled(!ownTiming)
        // Tucked away unless the step uses it.
        DisclosureGroup(isExpanded: $showsVariation) {
            Picker("Vary Hold", selection: $step.holdJitter) {
                ForEach(CustomScene.Step.holdJitters, id: \.self) {
                    Text(Self.jitterName($0)).tag($0)
                }
            }
            Picker("Vary Fade", selection: $step.fadeJitter) {
                ForEach(CustomScene.Step.fadeJitters, id: \.self) {
                    Text(Self.jitterName($0)).tag($0)
                }
            }
            if step.jitters {
                Picker("How Often", selection: $step.jitterChance) {
                    ForEach(CustomScene.Step.jitterChances, id: \.self) {
                        Text($0 == 100 ? "Every Time" : "\($0)% of the Time").tag($0)
                    }
                }
            }
        } label: {
            LabeledContent("Random Variation", value: step.jitters ? "On" : "None")
        }
        .onAppear { showsVariation = step.jitters }
        if advanced {
            DisclosureGroup(isExpanded: $showsAdvanced) {
                let plain = step.plainElm
                ForEach(0..<CustomScene.Step.numbers, id: \.self) { place in
                    RawValueRow(label: "[\(place)] \(Self.numberNames[place])",
                                value: Binding(get: { step[raw: place] },
                                               set: { step[raw: place] = $0 }),
                                plain: plain[place], about: Self.numberAbout[place],
                                spoken: "\(Self.numberNames[place]), number \(place)")
                }
                Text("The 13 numbers sent for this step. Tick one to send a number of your own in place of setPilot's, only while \(AdvancedLight.settingName) is on. The bulb rejects none of them (it keeps a temperature step's kelvin to its range). A number other than setPilot's means setPilot can't tell how fast the scene changes the light, so it's asked about as one that may flash.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } label: {
                LabeledContent("Advanced", value: step.raw == nil ? "None" : "In Use")
            }
            .onAppear { showsAdvanced = step.raw != nil }
        }
    }

    @State private var showsVariation = false
    @State private var showsAdvanced = false

    /// What each of a step's 13 numbers is, as setPilot sends them (CustomScene.Step.plainElm).
    private static let numberNames = ["Mode", "Red", "Green", "Blue", "Warm", "Cool", "Kelvin",
                                      "Level", "Hold", "Fade", "Variation", "Unused", "Zone Span"]
    /// What the less obvious ones do (as firmware 1.39 plays them).
    private static let numberAbout: [Int: String] = [
        0: "0 for a colour step, 1 for a temperature step, as setPilot sends them. Other values may be taken either way, by firmware.",
        10: "The step's Random Variation, packed into one number: how often its hold and fade vary at random, and by how much each may.",
        11: "Not read by the light.",
        12: "With modifier 0 or 100 on a multi-zone light: how many zones this step covers (0 counts as 1). Nothing else reads it.",
    ]

    /// Random variation, either way, each time the step plays.
    private static func jitterName(_ percent: Int) -> String {
        percent == 0 ? "None" : "Up to ±\(percent)%"
    }
}

/// A step dragged in the scene editor's strip, by its ID. A type of setPilot's own, so it's only
/// dropped on another step (not as text in another app).
struct StepDrag: Codable, Sendable, Transferable {
    let id: UUID

    static let contentType = UTType(exportedAs: "nz.aaronrumpler.setpilot.step",
                                    conformingTo: .data)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType)
    }
}

/// A step in the scene editor's strip: its colour (at its level), number and times.
struct StepChip: View {
    let step: CustomScene.Step
    let number: Int
    var isStart = false
    var isSelected = false
    /// The scene uses each step's own times (otherwise they're not shown).
    var ownTiming = true

    var body: some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 6)
                .fill(step.dark ? Color.black
                          : (step.colour.swatch?.color ?? .black)
                              .opacity(Double(max(step.level, 15)) / 100))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .overlay {
                    if step.dark {
                        Image(systemName: "moon.fill").font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isStart {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Color.accentColor, in: Circle())
                            .padding(2)
                            .help("The scene starts here")
                    }
                }
                .frame(width: 52, height: 30)
            Text(verbatim: "\(number)").font(.caption.weight(.semibold))
            Text(verbatim: ownTiming
                 ? "\(Self.seconds(step.hold)) + \(Self.seconds(step.fade))"
                 : " ")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
                     .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .help(ownTiming
              ? "Hold \(Self.seconds(step.hold)), then fade \(Self.seconds(step.fade))"
              : "")
    }

    /// "1.5s", "0.4s", "12s"; under a tenth of a second, "40ms" (not "0s"). Any Int: in seconds
    /// it's at most about 9.2e15, which Int() takes (as spokenSeconds).
    static func seconds(_ ms: Int) -> String {
        if ms > 0, ms < 100 { return "\(ms)ms" }
        let s = (Double(ms) / 100).rounded() / 10 // tenths first: 1999 is "2s", 9960 "10s"
        return s >= 10 || s == s.rounded() ? "\(Int(s.rounded()))s" : String(format: "%.1fs", s)
    }

    /// The same in words, for VoiceOver (which reads "1.5s" as letters):
    /// "1.5 seconds", "40 milliseconds".
    static func spokenSeconds(_ ms: Int) -> String {
        if ms > 0, ms < 100 { return ms == 1 ? "1 millisecond" : "\(ms) milliseconds" }
        let s = (Double(ms) / 100).rounded() / 10
        let number = s >= 10 || s == s.rounded() ? "\(Int(s.rounded()))" : String(format: "%.1f", s)
        return number == "1" ? "1 second" : "\(number) seconds"
    }
}

/// A name field that doesn't leave a name empty: emptied and left, it's given `untitled`
/// (a blank row and picker item otherwise).
struct NameField: View {
    @Binding var name: String
    let untitled: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $name)
            .focused($focused)
            .onChange(of: focused) { _, now in if !now { fill() } }
            .onDisappear { fill() }
    }

    private func fill() {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = untitled }
    }
}

/// A labelled slider row, the same as the main controls' (Mac: `ChannelSlider`, with a number field
/// and stepper; iPhone: `MobileSlider`, with − and + and the value popover): round-step snapping,
/// fine drags, typing a value. `kelvin` gives it the mired scale and colour-temperature track.
struct LiveSlider: View {
    let label: String
    var tint: Color? = nil
    let range: ClosedRange<Double>
    var unit = ""
    var kelvin = false
    @Binding var value: Double
    /// Called with true when a drag of the knob starts, and false when it ends.
    var onEditingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        #if os(macOS)
        ChannelSlider(label: label, tint: kelvin ? nil : tint, range: range,
                      marks: kelvin ? [2200, 2700, 4200, 6500] : [],
                      scale: kelvin ? .mired : .linear,
                      colourTemperatureStrip: kelvin, value: $value,
                      onEditingChanged: onEditingChanged)
        #else
        MobileSlider(label: label, tint: tint, range: range, mired: kelvin, unit: unit,
                     value: $value,
                     onEditingChanged: onEditingChanged)
        #endif
    }
}

/// `LiveSlider` for a whole number.
struct IntSliderRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit = ""
    var kelvin = false
    var tint: Color? = nil

    var body: some View {
        LiveSlider(label: label, tint: tint,
                   range: Double(range.lowerBound)...Double(range.upperBound), unit: unit,
                   kelvin: kelvin,
                   value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }))
    }
}

/// A time in milliseconds, typed.
struct MillisecondsRow: View {
    let label: String
    @Binding var value: Int
    /// At least this wide, so the rows line up; wider with larger text (iPhone and iPad).
    @ScaledMetric private var labelWidth: CGFloat = 100

    var body: some View {
        HStack {
            Text(label).frame(minWidth: labelWidth, alignment: .leading)
            // no limit (a step's hold or fade)
            MillisecondsField(label: label, value: $value, maximum: .max)
            Text("ms").foregroundStyle(.secondary)
        }
    }
}

/// Advanced Light Options: one raw number, with a box ticked to send it (nil: unticked, so
/// what's sent without it goes). Ticking it starts it on `plain`, what setPilot sends without it.
/// `rejection`: why the bulb rejects the value, if it does. `replaces`: whether setPilot sends
/// one of its own (a raw value goes in its place) or leaves it out (a raw value goes as well).
struct RawValueRow: View {
    let label: String
    @Binding var value: Int?
    let plain: Int
    var replaces = true
    var rejection: String? = nil
    /// What it does, in a few words, under it.
    var about: String? = nil
    /// Its name for VoiceOver, where `label` doesn't read well ("[3] Blue").
    var spoken: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // (The box fills the row up to the number, so the whole of it can be tapped.)
                Toggle(isOn: Binding(get: { value != nil },
                                     set: { value = $0 ? (value ?? plain) : Int?.none })) {
                    Text(label).fontDesign(.monospaced)
                }
                .tickBox()
                .accessibilityLabel(spoken ?? label)
                if value != nil {
                    RawNumberField(label: "Value of \(spoken ?? label)",
                                   value: Binding(get: { value ?? plain }, set: { value = $0 }))
                        .frame(maxWidth: 120)
                }
            }
            .help(hint)
            if let about {
                Text(about)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let rejection {
                Label(rejection, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var hint: String {
        replaces
            ? "Ticked, this is sent in place of setPilot's \(plain)"
            : "Ticked, this is sent too (setPilot leaves it out)"
    }
}

extension View {
    /// A Toggle as a tick box beside its label, on the Mac and iPhone alike (iOS has no checkbox
    /// style, and a Mac form puts a checkbox's label apart from it).
    func tickBox() -> some View { toggleStyle(TickBoxStyle()) }
}

struct TickBoxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                    .imageScale(.large)
                    .accessibilityHidden(true)
                configuration.label.foregroundStyle(.primary)
            }
            // The whole width it's given can be tapped, not only the box and its label; on
            // iPhone, at least a finger's height.
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// A whole number as typed, negative too (a raw value: the bulb's limits are said beside it,
/// not imposed), taken as it's typed, as MillisecondsField does. Left empty (or only "-"),
/// the value stays and is shown again once it's left.
struct RawNumberField: View {
    var label = "Number"
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        // (Its prompt short: the label, read by VoiceOver, is too long to show in the field.)
        TextField(label, text: $text, prompt: Text("Number"))
            .focused($focused)
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .fontDesign(.monospaced)
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation) // (with a minus sign, and Return to put it away)
            #endif
            .onAppear { text = String(value) }
            .onChange(of: text) { _, new in
                let negative = new.hasPrefix("-")
                let digits = new.filter { $0.isASCII && $0.isNumber } // what Int() can read
                let cleaned = (negative ? "-" : "") + digits
                if cleaned != new { text = cleaned; return }
                guard !digits.isEmpty else { return } // being typed
                // Saturating, as MillisecondsField: a long number pasted is at the limit.
                let size = digits.reduce(0) { (n: Int, d: Character) -> Int in
                    let (tens, over) = n.multipliedReportingOverflow(by: 10)
                    let (sum, past) = tens.addingReportingOverflow(d.wholeNumberValue ?? 0)
                    return over || past ? .max : sum
                }
                let n = negative ? -size : size
                if n != value { value = n }
                if String(n) != cleaned { text = String(n) }
            }
            .onChange(of: focused) { _, now in
                if !now, Int(text) != value { text = String(value) }
            }
            // Changed elsewhere: show it, unless it's what's typed.
            .onChange(of: value) { _, new in if Int(text) != new { text = String(new) } }
    }
}

/// A custom scene in a list: its swatch, name and number of steps.
struct CustomSceneRow: View {
    let scene: CustomScene

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill((scene.swatch?.color ?? .gray).gradient)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(scene.name)
                Text("\(scene.steps.count) step\(scene.steps.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        // The swatch in words: the first lit step's colour.
        .accessibilityElement(children: .combine)
        .accessibilityValue(scene.swatch.map { ColourNames.name($0) } ?? "")
    }
}

// Main actor: it uses StepChip's formatting, and only views ask.
@MainActor
extension CustomScene.Step {
    /// The step's colour in words, for VoiceOver: "warm white, 2700 K, level 60%", or "dark".
    var spokenColour: String {
        if dark { return "dark" }
        let words = colour.colourName ?? ""
        let colourText = useTemp ? "\(words), \(temp) K" : words
        return level < 100 ? "\(colourText), level \(level)%" : colourText
    }

    /// The colour, then the times when the scene uses them: "pale blue, hold 1
    /// second, fade 0.5 seconds".
    func spokenSummary(ownTiming: Bool) -> String {
        guard ownTiming else { return spokenColour }
        return "\(spokenColour), hold \(StepChip.spokenSeconds(hold)), fade \(StepChip.spokenSeconds(fade))"
    }
}

extension Library {
    @discardableResult
    func addCustomScene() -> CustomScene {
        let scene = CustomScene.new(name: uniqueSceneName("New Scene"))
        customScenes.append(scene)
        return scene
    }

    @discardableResult
    func duplicate(_ scene: CustomScene) -> CustomScene {
        var copy = scene
        copy.id = UUID()
        copy.name = uniqueSceneName(scene.name + " copy") // as a CCT scale's duplicate is named
        copy.steps = scene.steps.map { var s = $0; s.id = UUID(); return s }
        // Before it's added (and saved): a newer build's fields go with it.
        copyExtras(from: scene.id, to: copy.id,
                   remapping: Dictionary(zip(scene.steps.map(\.id), copy.steps.map(\.id)),
                                         uniquingKeysWith: { a, _ in a }))
        let i = customScenes.firstIndex { $0.id == scene.id }
            .map { $0 + 1 } ?? customScenes.endIndex
        customScenes.insert(copy, at: i)
        return copy
    }
}
