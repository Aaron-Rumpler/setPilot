import SwiftUI

/// Choosing the bulb (typed: no network search on iPhone), naming it, its details, and settings.
struct BulbSettingsView: View {
    /// A bulb from the WiZ import being given its address.
    @State private var locating: KnownBulb?
    @State private var locatingAddress = ""
    /// The title's name, kept while the alert closes (`locating` is cleared first).
    @State private var locatingName = "the bulb"
    let model: Model
    @AppStorage(Model.addressKey) private var saved = ""
    @State private var address = ""
    @State private var appeared = false
    @State private var name = ""
    @FocusState private var focused: Bool
    @FocusState private var nameFocused: Bool
    @AppStorage(Stepping.snapKey) private var snaps = true
    @AppStorage(Flashing.warnKey) private var warnsFlashing = true
    @AppStorage(Flashing.askKey) private var asksFlashing = true
    @AppStorage(AdvancedLight.key) private var advancedLight = false

    var body: some View {
        Form {
            Section {
                TextField("IP address or DNS name", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(connect)
                Button(saved.isEmpty ? "Connect" : "Connect to This Bulb", action: connect)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || (address == saved && model.link == .connected))
            } header: {
                Text("Bulb")
            } footer: {
                Text("setPilot doesn't search your network on iPhone or iPad. Enter the bulb's IP address (the Mac app and your router show it) or its DNS name. A name keeps working if the bulb's address changes.")
            }

            // Also for one from the WiZ import alone, whose address is entered here.
            if model.knownBulbs.count > 1
               || (model.knownBulbs.first.map { $0.address != saved } ?? false)
                || model.knownBulbs.contains(where: { $0.address.isEmpty }) {
                Section {
                    ForEach(model.namedBulbs) { bulb in
                        Button {
                            if bulb.address.isEmpty {
                                // From the WiZ import, not used here yet: its address is needed.
                                locating = bulb
                                locatingName = bulb.name.map { "“\($0)”" } ?? "the bulb"
                                locatingAddress = ""
                                return
                            }
                            address = bulb.address
                            // With its MAC, so a different bulb that now has
                            // the address isn't used.
                            use(bulb.address, mac: bulb.mac)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(bulb.name ?? bulb.address).foregroundStyle(.primary)
                                    if bulb.address.isEmpty {
                                        Text("Address not known yet: tap to enter it")
                                            .font(.caption).foregroundStyle(.secondary)
                                    } else if bulb.name != nil {
                                        Text(bulb.address).font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if bulb.address == saved {
                                    // as on the watch
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                        .accessibilityLabel("In use")
                                }
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forgetBulb(bulb) }
                        }
                    }
                } header: {
                    Text("Your Bulbs")
                } footer: {
                    Text("Bulbs you've used. Tap one to switch to it; the watch can switch too.")
                }
                .alert("Address of \(locatingName)",
                       isPresented: Binding(get: { locating != nil },
                                            set: { if !$0 { locating = nil } })) {
                    TextField("IP address or DNS name", text: $locatingAddress)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Use") {
                        let a = locatingAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let bulb = locating, !a.isEmpty {
                            address = a
                            // its MAC: a different bulb at that address isn't taken for it
                            use(a, mac: bulb.mac)
                        }
                        locating = nil
                    }
                    Button("Cancel", role: .cancel) { locating = nil }
                } message: {
                    Text("The Mac app's bulb search and your router show it.")
                }
            }

            if !saved.isEmpty {
                Section("Status") {
                    LabeledContent("Connection") {
                        HStack(spacing: 6) {
                            Circle().fill(model.linkColour).frame(width: 8, height: 8)
                                .accessibilityHidden(true) // the text beside it says the same
                            Text(model.linkText)
                        }
                    }
                    if let detail = model.addressDetail {
                        LabeledContent("Also known as", value: detail)
                    }
                    LabeledContent("Live updates") {
                        Text(!model.live ? "Off" : model.pushSeen ? "On" : "On (none yet)")
                    }
                    if !model.liveStatus.isEmpty {
                        Text(model.liveStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("Device") {
                    if let mac = model.chosenMAC {
                        LabeledContent("Name") {
                            TextField("Name", text: $name, prompt: Text("None"))
                                .focused($nameFocused)
                                .multilineTextAlignment(.trailing)
                                .submitLabel(.done)
                                .onSubmit { model.rename(mac: mac, to: name) }
                                .onChange(of: name) { _, new in model.rename(mac: mac, to: new) }
                        }
                    }
                    LabeledContent("MAC address", value: model.mac ?? "—")
                    LabeledContent("Module", value: model.module ?? "—")
                    LabeledContent("Firmware", value: model.firmware ?? "—")
                    if advancedLight, DevicesOverrideRow.shows(model) {
                        DevicesOverrideRow(model: model, showsTitle: true)
                    }
                    if let mac = model.chosenMAC {
                        NavigationLink {
                            SigningKeyView(model: model, mac: mac)
                        } label: {
                            LabeledContent("Signing", value: model.signingStatus)
                        }
                    }
                    NavigationLink("Device Info") { ConfigView(model: model) }
                        .disabled(model.link != .connected)
                    NavigationLink("Console") { ConsoleView(model: model) }
                }
            }

            Section {
                Toggle("Snap Sliders to Round Numbers", isOn: $snaps)
                    // The watch's Crown follows this: pass it on (as for a change to the presets).
                    .onChange(of: snaps) { model.library.onChange?() }
            } header: {
                Text("Sliders")
            } footer: {
                Text("Steps of 5 for dimming, 50 K for temperatures, 32 for colour channels. Touch and hold a slider for a moment before dragging to move it in 1s anyway, or tap a value to type it or fine-tune it.")
            }

            Section {
                Toggle("Note Flashing Light", isOn: $warnsFlashing)
                Toggle("Ask Before Playing It", isOn: $asksFlashing)
            } header: {
                Text("Flashing")
            } footer: {
                Text("For custom scenes and light shows that change the light more than 3 times a second, which can affect people sensitive to flashing light: a note on them, and a question before one plays. The bulb's stored scenes (Custom Mode 1–10) can't be checked, so they're asked about too.")
            }

            Section {
                Toggle("Advanced Light Options", isOn: $advancedLight)
            } header: {
                Text("Scenes")
            } footer: {
                Text("For lights with patterns of their own (multi-zone strings, say): raw values for a custom scene's settings and each step's numbers, under Advanced in the scene editor, and a choice of parts for a light that has several, under Device, above. A custom scene's speed is also sent with it. Off, everything sends what it always has, but on a light with several parts that may be playing different scenes or speeds, a speed that may be faster for one of them is held back either way, while \(BulbReasons.askSetting) is on. A scene with a raw value of its own is asked about as one that may flash, or as one that flashes where its modifier is expected to be fast.")
            }

            Section {
                FadeSetting(model: model)
            } header: {
                Text("Fade")
            } footer: {
                Text("The fade (setPilot's trans) that the controls' Fade and Compose offer as the default. Switching the bulb off always uses its own fade-out.")
            }

            CloudSyncSection()
            DiagnosticsSection(model: model)
            LibraryTransferSection(model: model)

            Section {
                NavigationLink("Import from the WiZ App") { HomeImportView(model: model) }
            } footer: {
                Text("Names your bulbs (by room) and sets their signing key from the WiZ app's home export.")
            }

            Section {
                NavigationLink("Shortcuts and Siri") { ShortcutsHelpView() }
            }

            Section {
                LabeledContent("Version", value: BuildInfo.summary).textSelection(.enabled)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Not on coming back from a screen pushed from here: that would undo what's typed.
            guard !appeared else { return }
            appeared = true
            address = saved
            name = model.currentName ?? ""
            if saved.isEmpty { focused = true }
        }
        // A typed address's MAC (and so its name) is only known once the bulb answers.
        .onChange(of: model.chosenMAC) { name = model.currentName ?? "" }
        // Chosen or renamed elsewhere (the watch, iCloud): follow it, unless it's being typed.
        .onChange(of: saved) { _, new in if !focused { address = new } }
        .onChange(of: model.currentName) { _, new in if !nameFocused { name = new ?? "" } }
    }

    private func connect() { use(address, mac: nil) }

    private func use(_ typedAddress: String, mac: String?) {
        let a = typedAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return }
        focused = false
        model.choose(a, mac: mac)
        name = model.currentName ?? ""
    }
}

/// The chosen bulb's signing key, for firmware that wants signed requests.
struct SigningKeyView: View {
    let model: Model
    let mac: String
    @State private var draft = ""
    @FocusState private var keyFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty || RequestSigning.normalised(draft) != nil
    }

    var body: some View {
        Form {
            Section {
                TextField("32 hex digits", text: $draft, axis: .vertical)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($keyFocused)
                    // A vertical field takes Return as a new line: Done ends editing instead.
                    .onChange(of: draft) { _, new in
                        if new.contains("\n") {
                            draft = new.replacingOccurrences(of: "\n", with: "")
                            keyFocused = false
                        }
                    }
            } footer: {
                if !valid {
                    Text("A signing key is 32 hex digits (0–9 and a–f).").foregroundStyle(.red)
                } else {
                    Text(SigningHelp.text)
                }
            }
            if model.signingKey(for: mac) != nil {
                Section {
                    Button("Remove Key", role: .destructive) {
                        model.setSigningKey(nil, for: mac)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle("Signing Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if model.setSigningKey(draft, for: mac) { dismiss() }
                }
                .disabled(!valid)
            }
        }
        .onAppear { draft = model.signingKey(for: mac) ?? "" }
    }
}

/// Every read the bulb answers, as it sent them.
struct ConfigView: View {
    let model: Model

    var body: some View {
        ScrollView {
            DeviceInfoView(model: model).padding()
        }
        .navigationTitle("Device Info")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.readConfig() }
    }
}

struct ShortcutsHelpView: View {
    var body: some View {
        List {
            Section {
                Text("setPilot's actions are in the Shortcuts app: apply a preset, switch the bulb on or off, set or change its brightness, set a colour, colour temperature or scene, change any of the colour, brightness and power at once (Set Light), play a custom scene, switch bulbs, and get the light's state. Use them from Siri, the Action button, or Control Center and the Lock Screen (add a Shortcuts control and pick the action). setPilot also has its own Control Center controls (power, a preset, brighter and dimmer), Home Screen and StandBy widgets, and a Lock Screen status widget. Links (setpilot://) do the same from Safari or other apps.")
            }
            Section("Siri phrases") {
                Text("“Apply a preset in setPilot”")
                Text("“Switch the light on with setPilot”")
                Text("“Make it brighter with setPilot”")
            }
        }
        .navigationTitle("Shortcuts and Siri")
        .navigationBarTitleDisplayMode(.inline)
    }
}
