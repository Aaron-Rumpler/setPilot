import AppKit
#if WIZ_ICLOUD
import CloudKit
#endif
import ServiceManagement
import SwiftUI

@main
struct SetPilotApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    /// One connection to the bulb, shared by the windows, the menu bar panel and Shortcuts.
    @State private var model = Shared.model

    init() {
        // Shortcuts and Siri learn the preset and custom scene names from this, at launch and when
        // they change.
        Shared.model.library.onChange = {
            ShortcutNames.update()
            SpotlightIndex.update(Shared.model.library)
            #if WIZ_APP_GROUPS
            WidgetPublisher.shared.libraryChanged()
            #endif
        }
        SetPilotShortcuts.updateAppShortcutParameters()
        SpotlightIndex.update(Shared.model.library)
        #if WIZ_APP_GROUPS
        // The command-line tool's way in, and the widgets' and controls' data (both only with a
        // development team: the Mac's App Group is named after it).
        CLIServer.shared.start(model: Shared.model)
        WidgetPublisher.shared.start(model: Shared.model)
        #endif
    }

    /// The bulb's state as VoiceOver says it on the menu bar icon.
    private static func spokenState(_ model: Model) -> String {
        switch model.link {
        case .none: "no bulb chosen"
        case .connecting: "connecting to the bulb"
        case .unreachable: "the bulb isn't answering"
        case .connected:
            model.isOn == true ? "bulb on" : model.isOn == false ? "bulb off" : "reading the bulb"
        }
    }

    var body: some Scene {
        Window("setPilot", id: "main") {
            ContentView(model: model).handoff(.controls).providesUndo(to: model)
                .flashingGuard(outside: true).accountSwitchPrompt().incomingItemsPrompt(model)
                .householdInvitationPrompt()
        }
            .windowResizability(.contentSize)
            // setpilot:// links go to the app delegate, not to opening this window.
            .handlesExternalEvents(matching: [])
            .commands {
                LightCommands(model: model)
                CommandGroup(replacing: .appInfo) { AboutButton() }
            }
        MenuBarExtra {
            MenuBarPanel(model: model).flashingGuard(elsewhere: true)
        } label: {
            // (lit only while it's answering)
            MenuBarIcon(isOn: model.link == .connected && model.isOn == true,
                        spoken: Self.spokenState(model))
                // The label exists from launch, even when no window opens (launched at login).
                .onAppear { model.startIfSaved() }
                .modifier(HandoffWindowOpener())
        }
        .menuBarExtraStyle(.window)
        // The guard sits outside the window's view so its list (which reads it) gets it too. Wide
        // enough for the list, the editor and the step inspector side by side.
        Window("Custom Scenes", id: "scenes") { CustomScenesWindow(model: model).flashingGuard() }
            .handlesExternalEvents(matching: []) // setpilot:// links go to the app delegate
            .defaultSize(width: 1060, height: 680)
        Window("CCT Scales", id: "scales") { CCTScalesWindow(model: model) }
            .handlesExternalEvents(matching: []) // setpilot:// links go to the app delegate
            .defaultSize(width: 720, height: 680)
        Window("Console", id: "console") { ConsoleWindow(model: model).flashingGuard() }
            .handlesExternalEvents(matching: []) // setpilot:// links go to the app delegate
            .defaultSize(width: 760, height: 760)
            .keyboardShortcut("k", modifiers: [.command, .option])
        Window("Light Show", id: "lightshow") {
            LightShowView(model: model).frame(minWidth: 640, minHeight: 440).handoff(.lightShow)
                .flashingGuard()
        }
            .handlesExternalEvents(matching: []) // setpilot:// links go to the app delegate
            .defaultSize(width: 960, height: 680)
            .keyboardShortcut("l", modifiers: [.command, .option])
        // Fixed width, any height from its minimum; only ever one, not minimised or full screen.
        Window("About setPilot", id: AboutWindow.id) { AboutWindow() }
            .handlesExternalEvents(matching: []) // setpilot:// links go to the app delegate
            .windowResizability(.contentSize)
            .defaultSize(width: AboutWindow.width, height: AboutWindow.defaultHeight)
            .defaultPosition(.center)
            .restorationBehavior(.disabled)
            .commandsRemoved() // (opened from the app menu, not the Window menu)
        Settings { SettingsView(model: model) }
            .windowResizability(.contentSize)
    }
}

/// Tells Shortcuts the preset and custom scene names once edits pause (renaming types a name a
/// letter at a time).
@MainActor
enum ShortcutNames {
    private static var pending: Task<Void, Never>?

    static func update() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            SetPilotShortcuts.updateAppShortcutParameters()
        }
    }
}

/// Opens the window Handoff asked for. On the menu bar item's label, which is there even when
/// no window is open.
private struct HandoffWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: HandoffRouter.shared.request, initial: true) { _, route in
            guard let route else { return }
            HandoffRouter.shared.request = nil
            switch route {
            case .controls: openWindow(id: "main")
            case .customScenes, .customScene: openWindow(id: "scenes")
            case .cctScales, .cctScale: openWindow(id: "scales")
            case .lightShow: openWindow(id: "lightshow")
            }
            NSApp.activate()
        }
    }
}

/// The menu bar bulb, lit when the bulb is on: its inside is the light colour (white in a dark
/// menu bar, clear in a light one) when on and the dark colour when off. The symbol is a template
/// drawn in the menu bar's foreground colour, so which symbol that takes depends on the appearance.
private struct MenuBarIcon: View {
    let isOn: Bool
    /// The bulb's state for VoiceOver (connecting and not answering too, not just on or off).
    let spoken: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: isOn == (colorScheme == .dark) ? "lightbulb.fill" : "lightbulb")
            .accessibilityLabel("setPilot, \(spoken)")
    }
}

/// The app lives in the menu bar. It has a Dock icon only while one of its windows is open, and
/// quitting from the app menu (⌘Q) just closes the windows; the menu bar panel's Quit really quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAtLogin = false
    /// Set by the menu bar panel's Quit button.
    static var reallyQuit = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // macOS marks a login-item launch in the "open application" event's properties.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
            // The command-line tool starts the app in the background the same way.
            || ProcessInfo.processInfo.arguments.contains("--background")
        NSApp.setActivationPolicy(launchedAtLogin ? .accessory : .regular)

        let centre = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // After the close/show has taken effect.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateDockIcon() } }
            }
        }
        // Any window made key, the menu bar panel's too: it opens without making the app active,
        // and its view's onAppear may run only the first time it's shown. A widget's or control's
        // tap that did nothing since is said (once: it's taken).
        centre.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                           queue: .main) { _ in
            MainActor.assumeIsolated { Shared.model.takeWidgetRefusal() }
        }
    }

    /// Handoff from another device: the menu bar item (always there) opens the window.
    func application(
        _ application: NSApplication, continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard let route = HandoffRoute(userActivity) else { return false }
        let info = userActivity.userInfo.map {
            Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in
                (k as? String).map { ($0, v) }
            })
        }
        HandoffRouter.shared.open(route, info: info)
        return true
    }

    #if WIZ_ICLOUD
    /// An invitation to a household library, opened from Messages or Mail.
    func application(_ application: NSApplication,
                     userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        CloudLibrary.shared.offer(metadata)
        HandoffRouter.shared.open(.controls) // the main window, where it's asked
    }

    /// A silent push. The Control zone's (the account's library changed on another device) has
    /// CloudLibrary look again; the sync engine's own are nothing to do here.
    func application(_ application: NSApplication,
                     didReceiveRemoteNotification userInfo: [String: Any]) {
        let info = userInfo as [AnyHashable: Any]
        Task { @MainActor in _ = await CloudLibrary.shared.remoteNotification(info) }
    }
    #endif

    /// setpilot:// links (Core/URLCommands.swift).
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                if let id = Self.widgetPreset(url) {
                    let mark = Shared.model.actionMark
                    do {
                        try await openPreset(id)
                    } catch let error as WizIntentError {
                        // (not a LocalizedError)
                        Shared.model.report(BulbReasons.statusLine(
                                                String(localized: error.localizedStringResource)),
                                            since: mark)
                    } catch {
                        Shared.model.report(BulbReasons.statusLine(error.localizedDescription),
                                            since: mark)
                    }
                } else {
                    await URLCommands.handle(url, model: Shared.model)
                }
            }
        }
    }

    /// A widget's or control's preset that the app asks about first (WidgetShared's
    /// OpenPresetWidgetIntent: the Mac's run in their extension, which opens the app with
    /// this link): asked about here, as from Spotlight, not refused as other links are. Only
    /// with the App Group's token (SharedStore.openTokenKey): without it, it's any link,
    /// refused as others are.
    private static func widgetPreset(_ url: URL) -> UUID? {
        guard url.scheme?.lowercased() == "setpilot",
              url.host()?.lowercased() == "open-preset" else { return nil }
        let items = URLCommands.queryItems(url)
        guard let token = SharedStore.openToken,
              items.first(where: { $0.name == "token" })?.value == token else { return nil }
        return items.first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Back from sleep: the bulb's connection made afresh (the network watcher may not see a
        // change, on a wired network say).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Shared.model.networkChanged() }
        }
        #if WIZ_ICLOUD
        // iCloud tells the sync engine about changes this way
        NSApp.registerForRemoteNotifications()
        #endif
        guard launchedAtLogin else { return }
        // Launched at login: just the menu bar item, no window. Close it now, before it's drawn if
        // possible, and again shortly after in case SwiftUI opens it late.
        closeWindows()
        for delay in [0.0, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { self.closeWindows() }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Really quit from the panel's Quit button, when macOS quits apps for logout, restart or
        // shut down (its quit event carries a reason, kAEQuitReason 'why?'), and when a script or
        // another app asks (osascript's quit, an installer's). ⌘Q and the Dock icon's Quit just
        // close the windows and leave the menu bar item.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let quitReason: AEKeyword = 0x7768_793F // 'why?'
        let systemQuit = event?.attributeDescriptor(forKeyword: quitReason) != nil
        let senderPID: AEKeyword = 0x7370_6964 // 'spid', keySenderPIDAttr
        let sender = event?.attributeDescriptor(forKeyword: senderPID).map { pid_t($0.int32Value) }
        let scripted = sender.map {
            $0 != ProcessInfo.processInfo.processIdentifier
                && NSRunningApplication(processIdentifier: $0)?.bundleIdentifier != "com.apple.dock"
        } ?? false
        if Self.reallyQuit || systemQuit || scripted { return .terminateNow }
        closeWindows()
        return .terminateCancel
    }

    /// Brought to the front: a widget's or control's tap that did nothing since is said.
    func applicationDidBecomeActive(_ notification: Notification) {
        Shared.model.takeWidgetRefusal()
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if WIZ_APP_GROUPS
        // Really quitting (not ⌘Q, which only closes the windows): the widgets' state stops here.
        WidgetPublisher.shared.appTerminating()
        #endif
    }

    /// Right-click on the Dock icon (there while a window is open): power
    /// and your favourite presets.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let model = Shared.model
        let menu = NSMenu()
        menu.autoenablesItems = false // the items say for themselves whether they can be used
        let power = NSMenuItem(title: model.isOn == true ? "Switch Off" : "Switch On",
                               action: #selector(dockPower(_:)), keyEquivalent: "")
        power.target = self
        // what the title says, even if the light changes meanwhile
        power.representedObject = model.isOn != true
        power.isEnabled = model.canControl
        menu.addItem(power)
        let presets = model.library.presets.favourites
        menu.addItem(.separator())
        if presets.isEmpty {
            let none = NSMenuItem(title: "No Favourites", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for preset in presets.prefix(20) {
            let item = NSMenuItem(title: preset.name, action: #selector(dockPreset(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id.uuidString
            item.isEnabled = model.canControl // (as power is)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func dockPower(_ item: NSMenuItem) {
        let model = Shared.model
        model.power(item.representedObject as? Bool ?? (model.isOn != true))
    }

    @objc private func dockPreset(_ item: NSMenuItem) {
        let model = Shared.model
        guard let id = (item.representedObject as? String).flatMap(UUID.init(uuidString:)),
              let preset = model.library.presets.first(where: { $0.id == id }) else { return }
        model.applyAsking(preset)
    }

    /// Keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Our normal windows (the main window, Settings, the console, scenes, scales and the light
    /// show), not the menu bar panel.
    private var appWindows: [NSWindow] {
        NSApp.windows.filter {
            $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized)
        }
    }

    private func closeWindows() {
        appWindows.forEach { $0.close() }
        updateDockIcon()
    }

    private func updateDockIcon() {
        let want: NSApplication.ActivationPolicy = appWindows.isEmpty ? .accessory : .regular
        guard NSApp.activationPolicy() != want else { return }
        NSApp.setActivationPolicy(want)
        if want == .regular { NSApp.activate() } // bring the window that just opened to the front
    }
}

struct SettingsView: View {
    let model: Model
    /// Waiting for approval counts as on, as `refreshLoginItem` has it.
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
                                     || SMAppService.mainApp.status == .requiresApproval
    @State private var loginItemNote: String?
    @AppStorage(ColourTemperature.adaptingWhiteKey) private var adaptingWhite =
        ColourTemperature.defaultAdaptingWhite
    @AppStorage(Stepping.snapKey) private var snaps = true
    @AppStorage(Flashing.warnKey) private var warnsFlashing = true
    @AppStorage(Flashing.askKey) private var asksFlashing = true
    @AppStorage(AdvancedLight.key) private var advancedLight = false
    @State private var importingHome = false
    /// The height of all the settings, for the window's size limits.
    @State private var contentHeight: CGFloat?

    var body: some View {
        Form {
            Section("General") {
                // A binding rather than onChange, so refreshing the status never re-registers.
                Toggle("Open at login (menu bar only)",
                       isOn: Binding(get: { openAtLogin }, set: { setOpenAtLogin($0) }))
                if let loginItemNote {
                    HStack {
                        Text(loginItemNote).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }

            Section {
                Toggle("Snap sliders to round numbers", isOn: $snaps)
            } header: {
                Text("Sliders")
            } footer: {
                Text("Steps of 5 for dimming, 50 K for temperatures, 32 for colour channels. To move in 1s anyway, hold Option while dragging (or with the arrow keys), or hold the knob still for a moment before dragging.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Note flashing light", isOn: $warnsFlashing)
                Toggle("Ask before playing it", isOn: $asksFlashing)
            } header: {
                Text("Flashing")
            } footer: {
                Text("For custom scenes and light shows that change the light more than 3 times a second, which can affect people sensitive to flashing light: a note on them, and a question before one plays. The bulb's stored scenes (Custom Mode 1–10) can't be checked, so they're asked about too.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Advanced light options", isOn: $advancedLight)
            } header: {
                Text("Scenes")
            } footer: {
                Text("For lights with patterns of their own (multi-zone strings, say): raw values for a custom scene's settings and each step's numbers, under Advanced in the scene editor, and a choice of parts for a light that has several, in the Device panel. A custom scene's speed is also sent with it; widgets and Control Center send no speed, unless a widget opens setPilot to ask about the preset first. Off, everything sends what it always has, but on a light with several parts that may be playing different scenes or speeds, a speed that may be faster for one of them is held back either way, while \(BulbReasons.askSetting) is on. A scene with a raw value of its own is asked about as one that may flash, or as one that flashes where its modifier is expected to be fast.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section {
                FadeSetting(model: model)
            } header: {
                Text("Fade")
            } footer: {
                Text("The fade (setPilot's trans) that the controls' Fade and Compose offer as the default. Switching the bulb off always uses its own fade-out.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            CloudSyncSection()
            DiagnosticsSection(model: model)
            LibraryTransferSection(model: model)
            Section {
                Button("Import from the WiZ App…") { importingHome = true }
            } header: {
                Text("WiZ App")
            } footer: {
                Text("Names your bulbs (by room) and sets their signing key from the WiZ app's home export.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // Testing aid: the white the colour-temperature colours are adapted to.
            Section("Colour temperature (testing)") {
                LabeledContent("Adapted to") {
                    HStack {
                        // Snaps to 50 K in the binding: `step:` would draw a tick per step.
                        Slider(value: Binding(get: { adaptingWhite },
                                              set: { adaptingWhite = ($0 / 50).rounded() * 50 }),
                               in: 3000...7000)
                        Text(verbatim: "\(Int(adaptingWhite)) K").monospacedDigit()
                            .frame(width: 64, alignment: .trailing)
                        Stepper("", value: $adaptingWhite, in: 3000...7000, step: 50).labelsHidden()
                    }
                }
                LabeledContent("Preview") {
                    HStack(spacing: 4) {
                        ForEach([2200.0, 2700, 3000, 3500, 4200, 5000, 6500], id: \.self) { k in
                            VStack(spacing: 2) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color(nsColor: ColourTemperature.colour(kelvin: k)))
                                    .frame(width: 44, height: 28)
                                    .id(adaptingWhite) // redraw when the setting changes
                                Text(verbatim: "\(Int(k))").font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Reset to \(String(Int(ColourTemperature.defaultAdaptingWhite))) K") {
                        adaptingWhite = ColourTemperature.defaultAdaptingWhite
                    }
                }
            }

            Section {
                LabeledContent("Version", value: BuildInfo.summary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        // A grouped Form scrolls by itself: its content's height sets the window's tallest.
        .scrollContentHeight { contentHeight = $0 }
        .frame(width: 520)
        .windowHeight(content: contentHeight, minimum: 320)
        .onAppear { refreshLoginItem() }
        .sheet(isPresented: $importingHome) {
            NavigationStack { HomeImportView(model: model) }
                .frame(minWidth: 480, minHeight: 420)
        }
    }

    private func setOpenAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        loginItemNote = nil // an earlier failure's; a new one sets it again
        do {
            if on, service.status != .enabled { try service.register() }
            // Waiting for approval counts as on (the toggle shows it so), so it can
            // be turned off too.
            if !on, service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            var why = error.localizedDescription
            while why.hasSuffix(".") || why.hasSuffix(" ") { why.removeLast() }
            loginItemNote = "Couldn't change the login item: \(why)"
        }
        refreshLoginItem()
    }

    private func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        openAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            loginItemNote = "Needs approval in System Settings › General › Login Items"
        } else if loginItemNote?.hasPrefix("Couldn't") != true {
            loginItemNote = nil
        }
    }
}
