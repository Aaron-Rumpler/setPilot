import SwiftUI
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
    /// The step inspector: open from the start beside the scene on the Mac; on iPhone (a sheet)
    /// when a step is tapped.
    #if os(macOS)
    @State private var showsStep = true
    #else
    @State private var showsStep = false
    #endif
    @AppStorage(Flashing.warnKey) private var warnsFlashing = true
    /// Settings › Advanced Light Options: the pattern mode and the advanced settings are shown
    /// (and sent) only while it's on.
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
                            // At speed 100, so the preview shows the steps as timed. Judged at the
                            // bulb's speed too, which it plays at until its own arrives. On the Mac, a
                            // number being typed reaches the step only once its field ends editing.
                            #if os(macOS)
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            #endif
                            DispatchQueue.main.async {
                                if let scene = model.library.customScene(sceneID) {
                                    confirmFlashing(scene.name, flashes: model.flashes(scene, speed: 100), unknown: model.cantJudge(scene)) { model.playAsked(scene, speed: 100) }
                                }
                            }
                        } label: {
                            Label(isPlaying ? "Play Again" : "Play on Bulb", systemImage: "play.fill")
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
                        // As it plays: its advanced settings only while they're sent.
                        let played = binding.wrappedValue.played(advanced: advanced)
                        if warnsFlashing, !played.canBeJudged {
                            Label(Flashing.unknownWarning, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else if warnsFlashing, Flashing.flashes(played) {
                            Label(Flashing.warning, systemImage: "exclamationmark.triangle.fill")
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
                    Picker("Timing", selection: timingChoice(binding)) {
                        ForEach(CustomScene.Timing.allCases, id: \.self) { Text($0.name).tag($0.rawValue) }
                        if advanced { Text("Pattern Mode").tag(Self.patternMode) }
                    }
                    if advanced, binding.wrappedValue.modifier != nil {
                        NumberRow(label: "Pattern Mode", value: patternModeValue(binding), range: CustomScene.modifiers)
                    }
                    Picker("Start At", selection: startStep(binding)) {
                        ForEach(binding.wrappedValue.steps.indices, id: \.self) { Text("Step \($0 + 1)").tag($0) }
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
                    LiveSlider(label: "Speed", range: ItemLimits.speed.asDouble, value: model.binding(\.speed))
                    LiveSlider(label: "Brightness", range: model.minDimming...100, unit: "%", value: model.binding(\.dimming))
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
                    Text("Up to \(CustomScene.maxSteps) steps. Level dims steps of only warm or cool white; most colours look much the same until it's very low. To dim the whole scene, use Brightness above.")
                }
                // Not disabled when locked: choosing a step only shows it (adding is, in the strip).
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
                    Button { showsStep.toggle() } label: { Label("Step", systemImage: "sidebar.trailing") }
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
                StepEditor(step: stepBinding(binding, id),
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

    /// The Timing picker's tag for a pattern mode of the scene's own (`CustomScene.modifier`).
    private static let patternMode = -1

    /// The Timing picker: one of the bulb's timings, or with Advanced Light Options on, a pattern
    /// mode (starting on the timing's). With it off, a pattern mode set before is kept, unsent.
    private func timingChoice(_ scene: Binding<CustomScene>) -> Binding<Int> {
        Binding(
            get: { advanced && scene.wrappedValue.modifier != nil ? Self.patternMode : scene.wrappedValue.timing.rawValue },
            set: { choice in
                if let timing = CustomScene.Timing(rawValue: choice) {
                    scene.wrappedValue.timing = timing
                    if advanced { scene.wrappedValue.modifier = nil }
                } else if scene.wrappedValue.modifier == nil {
                    scene.wrappedValue.modifier = scene.wrappedValue.timing.rawValue
                }
            }
        )
    }

    /// The pattern mode, while one's set.
    private func patternModeValue(_ scene: Binding<CustomScene>) -> Binding<Int> {
        Binding(
            get: { scene.wrappedValue.sentModifier },
            set: { scene.wrappedValue.modifier = CustomScene.modifiers.clamp($0) }
        )
    }

    /// The scene's other advanced settings (with Advanced Light Options on), tucked away unless
    /// it uses them.
    private func advancedSettings(_ scene: Binding<CustomScene>) -> some View {
        let s = scene.wrappedValue
        let inUse = s.gradient != nil || s.direction != nil || s.rand != nil || s.support != nil
        return DisclosureGroup(isExpanded: $showsAdvanced) {
            Picker("Gradient", selection: scene.gradient) {
                Text("Not Sent").tag(Int?.none)
                Text("On (1)").tag(Int?.some(1))
                Text("Off (0)").tag(Int?.some(0))
            }
            Picker("Direction", selection: scene.direction) {
                Text("Not Sent").tag(Int?.none)
                Text("Forwards (0)").tag(Int?.some(0))
                Text("Backwards (1)").tag(Int?.some(1))
            }
            OptionalNumberRow(label: "Random", value: scene.rand, range: ItemLimits.channel)
            OptionalNumberRow(label: "Light Types", value: scene.support, range: CustomScene.supportMasks,
                              prompt: String(CustomScene.defaultSupport))
            Text("Each is sent only when set. A plain bulb ignores Gradient, Direction and Random, but other lights, such as multi-zone strings, may use them: setPilot can't tell how fast a scene with them set to anything but the bulb's default (On, Forwards, 0) changes the light, so it asks about it as one that may flash. Light Types is a mask of the kinds of light that play the scene (17 when empty, which covers the plain bulb).")
                .font(.callout)
                .foregroundStyle(.secondary)
        } label: {
            LabeledContent("Advanced", value: inUse ? "In Use" : "None")
        }
        .onAppear { showsAdvanced = inUse }
    }

    /// Under Playback: how the steps are timed (as it plays).
    private func playbackNote(_ scene: CustomScene) -> String {
        let played = scene.played(advanced: advanced)
        return switch played.sentTiming {
        case .steps?: "Each step holds and fades for as long as it says."
        case .some: "The bulb uses these times for every step instead of their own."
        case nil: "Pattern mode \(played.sentModifier), one of the bulb's 0–107: how it uses the steps' times is up to the light, so setPilot can't tell how fast it changes the light, and asks about it as one that may flash."
        }
    }

    /// Whether the scene uses each step's own hold and fade, as it plays.
    private func ownTiming(_ scene: CustomScene) -> Bool { scene.played(advanced: advanced).ownTiming }

    /// The chosen step's place, or the first step's.
    private func selectedIndex(_ scene: CustomScene) -> Int? {
        guard !scene.steps.isEmpty else { return nil }
        return scene.steps.firstIndex { $0.id == selected } ?? 0
    }

    /// One step, looked up by its ID each time (the steps can change under it: iCloud, moves).
    private func stepBinding(_ scene: Binding<CustomScene>, _ id: UUID) -> Binding<CustomScene.Step> {
        let fallback = scene.wrappedValue.steps.first { $0.id == id } ?? CustomScene.Step()
        return Binding(
            get: { scene.wrappedValue.steps.first { $0.id == id } ?? fallback },
            set: { new in
                if let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) { scene.wrappedValue.steps[i] = new }
            }
        )
    }

    /// Every step as a chip (its colour, number and times); click one to edit it.
    private func stepStrip(_ scene: Binding<CustomScene>) -> some View {
        let steps = scene.wrappedValue.steps
        let current = selectedIndex(scene.wrappedValue)
        let start = min(max(scene.wrappedValue.startStep, 0), max(steps.count - 1, 0))
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                        Button {
                            selected = step.id
                            showsStep = true
                        } label: {
                            StepChip(step: step, number: i + 1, isStart: i == start, isSelected: i == current,
                                     ownTiming: ownTiming(scene.wrappedValue))
                        }
                        .buttonStyle(.plain)
                        .id(step.id)
                        .accessibilityLabel("Step \(i + 1)\(i == start ? ", the start" : "")")
                        .accessibilityValue(step.spokenSummary(ownTiming: ownTiming(scene.wrappedValue)))
                        .accessibilityHint("Shows the step's settings")
                        .accessibilityAddTraits(i == current ? .isSelected : [])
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
                .padding(.vertical, 4)
            }
            .onChange(of: selected) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id) }
            }
        }
    }

    /// Selects the step `offset` away from `id`, found as the steps are now (they can change under
    /// the view: iCloud).
    private func selectStep(_ scene: Binding<CustomScene>, from id: UUID, by offset: Int) {
        let steps = scene.wrappedValue.steps
        guard let i = steps.firstIndex(where: { $0.id == id }), steps.indices.contains(i + offset) else { return }
        selected = steps[i + offset].id
    }

    /// A copy of the chosen step, after it, and chosen.
    private func addStep(_ scene: Binding<CustomScene>) {
        guard scene.wrappedValue.steps.count < CustomScene.maxSteps else { return }
        let i = selectedIndex(scene.wrappedValue) ?? scene.wrappedValue.steps.count - 1
        var copy = scene.wrappedValue.steps.indices.contains(i) ? scene.wrappedValue.steps[i] : CustomScene.Step()
        copy.id = UUID()
        let at = min(i + 1, scene.wrappedValue.steps.count)
        scene.wrappedValue.steps.insert(copy, at: at)
        if scene.wrappedValue.startStep >= at, at < scene.wrappedValue.steps.count - 1 { scene.wrappedValue.startStep += 1 }
        selected = copy.id
    }

    /// The start step, kept to one of the steps.
    private func startStep(_ scene: Binding<CustomScene>) -> Binding<Int> {
        Binding(
            get: { min(max(scene.wrappedValue.startStep, 0), scene.wrappedValue.steps.count - 1) },
            set: { scene.wrappedValue.startStep = $0 }
        )
    }

    /// Not edited while the stored scenes are a newer build's: changes would be lost. The steps
    /// can still be chosen and looked at.
    private var locked: Bool { !model.library.canEdit(Library.customScenesKey) }

    private var isPlaying: Bool {
        model.mode == .scene && model.sceneId == Scenes.inlineCustom && model.knownCustomScene?.id == sceneID
    }

    private var sceneBinding: Binding<CustomScene>? {
        let lib = model.library
        guard let scene = lib.customScene(sceneID) else { return nil }
        return Binding(
            get: { lib.customScene(sceneID) ?? scene },
            set: { new in
                guard lib.canEdit(Library.customScenesKey) else { return } // (the views are disabled too)
                if let i = lib.customScenes.firstIndex(where: { $0.id == sceneID }) { lib.customScenes[i] = new }
            }
        )
    }

    /// The step's actions. Each looks the step up again by `id` when chosen, as the steps can
    /// change while the menu is open (iCloud).
    private func stepMenu(_ scene: Binding<CustomScene>, index: Int, id: UUID) -> some View {
        let i = index
        return Menu {
            Button("Duplicate") {
                // Checked again here: the steps can change while the menu is open.
                guard scene.wrappedValue.steps.count < CustomScene.maxSteps,
                      let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
                var copy = scene.wrappedValue.steps[i]
                copy.id = UUID()
                scene.wrappedValue.steps.insert(copy, at: i + 1)
                if scene.wrappedValue.startStep > i { scene.wrappedValue.startStep += 1 }
                selected = copy.id
            }
            .disabled(scene.wrappedValue.steps.count >= CustomScene.maxSteps)
            Button("Start Here") {
                if let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) { scene.wrappedValue.startStep = i }
            }
            .disabled(scene.wrappedValue.startStep == i)
            Button("Move Left") { move(scene, id, by: -1) }.disabled(i == 0)
            Button("Move Right") { move(scene, id, by: 1) }
                .disabled(i >= scene.wrappedValue.steps.count - 1)
            Button("Delete", role: .destructive) {
                guard scene.wrappedValue.steps.count > 1,
                      let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
                scene.wrappedValue.steps.remove(at: i)
                if scene.wrappedValue.startStep > i { scene.wrappedValue.startStep -= 1 }
                scene.wrappedValue.startStep = min(scene.wrappedValue.startStep, scene.wrappedValue.steps.count - 1)
                selected = scene.wrappedValue.steps[min(i, scene.wrappedValue.steps.count - 1)].id
            }
            .disabled(scene.wrappedValue.steps.count <= 1)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Step \(i + 1) actions")
    }

    /// Swaps a step with the one before (-1) or after (1), the start step going with its step.
    private func move(_ scene: Binding<CustomScene>, _ id: UUID, by offset: Int) {
        guard let i = scene.wrappedValue.steps.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard scene.wrappedValue.steps.indices.contains(j) else { return }
        scene.wrappedValue.steps.swapAt(i, j)
        let start = scene.wrappedValue.startStep
        if start == i { scene.wrappedValue.startStep = j } else if start == j { scene.wrappedValue.startStep = i }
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
    /// Advanced Light Options is on: the step's last two numbers are shown.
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
                .fill((step.colour.swatch?.color ?? .black).opacity(Double(max(step.level, 15)) / 100))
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
            IntSliderRow(label: "Cool white", value: $step.c, range: ItemLimits.channel, tint: ColourTemperature.color(kelvin: 6500))
            IntSliderRow(label: "Warm white", value: $step.w, range: ItemLimits.channel, tint: ColourTemperature.color(kelvin: 2700))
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
                ForEach(CustomScene.Step.holdJitters, id: \.self) { Text(Self.jitterName($0)).tag($0) }
            }
            Picker("Vary Fade", selection: $step.fadeJitter) {
                ForEach(CustomScene.Step.fadeJitters, id: \.self) { Text(Self.jitterName($0)).tag($0) }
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
                OptionalNumberRow(label: "Number 11", value: $step.extra1, range: ItemLimits.channel, prompt: "0")
                OptionalNumberRow(label: "Number 12", value: $step.extra2, range: ItemLimits.channel, prompt: "0")
                Text("The step's last two numbers, sent as 0 when empty. A plain bulb ignores them, but other lights may use them: setPilot can't tell how fast a scene with either above 0 changes the light, so it asks about it as one that may flash.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } label: {
                LabeledContent("Advanced", value: usesAdvanced ? "In Use" : "None")
            }
            .onAppear { showsAdvanced = usesAdvanced }
        }
    }

    @State private var showsVariation = false
    @State private var showsAdvanced = false

    private var usesAdvanced: Bool { step.extra1 != nil || step.extra2 != nil }

    /// Random variation, either way, each time the step plays.
    private static func jitterName(_ percent: Int) -> String {
        percent == 0 ? "None" : "Up to ±\(percent)%"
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
                .fill(step.dark ? Color.black : (step.colour.swatch?.color ?? .black).opacity(Double(max(step.level, 15)) / 100))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .overlay {
                    if step.dark { Image(systemName: "moon.fill").font(.caption2).foregroundStyle(.white.opacity(0.7)) }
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
            Text(verbatim: ownTiming ? "\(Self.seconds(step.hold)) + \(Self.seconds(step.fade))" : " ")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .help(ownTiming ? "Hold \(Self.seconds(step.hold)), then fade \(Self.seconds(step.fade))" : "")
    }

    /// "1.5s", "0.4s", "12s"; under a tenth of a second, "40ms" (not "0s"). Any Int: in seconds
    /// it's at most about 9.2e15, which Int() takes (as spokenSeconds).
    static func seconds(_ ms: Int) -> String {
        if ms > 0, ms < 100 { return "\(ms)ms" }
        let s = (Double(ms) / 100).rounded() / 10 // tenths first: 1999 is "2s", 9960 "10s"
        return s >= 10 || s == s.rounded() ? "\(Int(s.rounded()))s" : String(format: "%.1fs", s)
    }

    /// The same in words, for VoiceOver (which reads "1.5s" as letters): "1.5 seconds", "40 milliseconds".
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

    var body: some View {
        #if os(macOS)
        ChannelSlider(label: label, tint: kelvin ? nil : tint, range: range,
                      marks: kelvin ? [2200, 2700, 4200, 6500] : [], scale: kelvin ? .mired : .linear,
                      colourTemperatureStrip: kelvin, value: $value)
        #else
        MobileSlider(label: label, tint: tint, range: range, mired: kelvin, unit: unit, value: $value)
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
        LiveSlider(label: label, tint: tint, range: Double(range.lowerBound)...Double(range.upperBound), unit: unit,
                   kelvin: kelvin, value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }))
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
            MillisecondsField(label: label, value: $value, maximum: .max) // no limit (a step's hold or fade)
            Text("ms").foregroundStyle(.secondary)
        }
    }
}

/// A whole number from 0 to `range`'s end, typed (as MillisecondsRow).
struct NumberRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    @ScaledMetric private var labelWidth: CGFloat = 100

    var body: some View {
        HStack {
            Text(label).frame(minWidth: labelWidth, alignment: .leading)
            MillisecondsField(label: label, value: $value, maximum: range.upperBound)
        }
    }
}

/// The same for a setting that can be left unset (nil: not sent), shown with `prompt` when empty.
struct OptionalNumberRow: View {
    let label: String
    @Binding var value: Int?
    let range: ClosedRange<Int>
    var prompt = "Not Sent"
    @ScaledMetric private var labelWidth: CGFloat = 100

    var body: some View {
        HStack {
            Text(label).frame(minWidth: labelWidth, alignment: .leading)
            OptionalNumberField(label: label, value: $value, maximum: range.upperBound, prompt: prompt)
        }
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

    /// The colour, then the times when the scene uses them: "pale blue, hold 1 second, fade 0.5 seconds".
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
                   remapping: Dictionary(zip(scene.steps.map(\.id), copy.steps.map(\.id)), uniquingKeysWith: { a, _ in a }))
        let i = customScenes.firstIndex { $0.id == scene.id }.map { $0 + 1 } ?? customScenes.endIndex
        customScenes.insert(copy, at: i)
        return copy
    }
}
