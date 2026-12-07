import SwiftUI

@main
struct SetPilotMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: PhoneAppDelegate
    @State private var model = Shared.model
    @Environment(\.scenePhase) private var phase

    init() {
        // Here rather than in a view: the watch can wake the app in the background, with no UI.
        PhoneRelay.shared.start(model: Shared.model)
        Shared.model.library.onChange = {
            PhoneRelay.shared.libraryChanged()
            SpotlightIndex.update(Shared.model.library)
            QuickActions.update(Shared.model.library)
        }
        SpotlightIndex.update(Shared.model.library)
        LightShowLiveActivity.endLeftovers()
        Shared.model.startIfSaved()
        // Widgets and Control Center controls run their actions here, on the app's connection.
        // Through the shared runner, as Shortcuts are: one at a time with them, waiting for the
        // bulb as everything does, and done only once read back as asked (or why not).
        // Why one didn't go is also put in the app's status line (said by VoiceOver as it changes),
        // as for the opener below: the system shows nothing of a widget's or control's error.
        WidgetPerformer.handler = { command in
            // A preset deleted since the widget last updated: said as the widget would.
            if case .applyPreset(let id) = command,
               !Shared.model.library.presets.contains(where: { $0.id == id }) {
                Shared.model.say(BulbReasons.statusLine(BulbReasons.presetGone))
                throw WidgetError(localizedStringResource: "\(BulbReasons.presetGone)")
            }
            let script: ScriptCommand = switch command {
            case .applyPreset(let id): .preset(id.uuidString)
            case .power(let on): .power(on)
            case .dimDelta(let delta): .adjustBrightness(delta)
            }
            // A tap by a person, which can't be asked about here: a widget's preset the app asks
            // about first opens the app instead (OpenPresetWidgetIntent, below), so the runner
            // refuses one from a widget only if it became one since it was drawn, and one from the
            // Preset control always (judged once it knows the bulb's speed: an app the tap woke
            // hasn't read the light yet).
            let mark = Shared.model.actionMark
            let result = await Scripting.run(script, on: Shared.model)
            if let error = result.error {
                Shared.model.report(BulbReasons.statusLine(error.message), since: mark)
                throw WidgetError(localizedStringResource: "\(error.message)")
            }
        }
        // A widget's preset that's asked about first: the tap opened the app, which asks, as for
        // Spotlight (Core/Spotlight.swift). Why it doesn't go is said in the app, as the Mac does:
        // the system shows nothing of a widget's error.
        WidgetPerformer.opener = { id in
            let mark = Shared.model.actionMark
            do {
                try await openPreset(id)
            } catch let error as WizIntentError {
                // (not a LocalizedError)
                Shared.model.report(
                    BulbReasons.statusLine(String(localized: error.localizedStringResource)),
                    since: mark)
            } catch {
                Shared.model.report(BulbReasons.statusLine(error.localizedDescription), since: mark)
            }
        }
        // Shortcuts' and Siri's presets, from the library itself (there may be no App Group).
        WidgetPerformer.library = { Shared.model.library.presets }
        // Siri learns the preset and custom scene names from this (also refreshed whenever the
        // library changes).
        SetPilotShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                // setpilot:// links (Core/URLCommands.swift).
                .onOpenURL { url in Task { await URLCommands.handle(url, model: model) } }
        }
        .commands { LightCommands(model: model) } // an iPad's keyboard: ⇧⌘P, ⌘1–⌘9
        .onChange(of: phase) { _, new in
            if new == .active { model.resume() }
            // Pushes are lost while it's suspended: resume and
            // background wakes tell (Model.noteAwake).
            if new == .background { model.enteringBackground() }
            // The widgets with when the bulb was last heard, once, before the app's suspended.
            // At .inactive, just before .background: still in the foreground, so the reload
            // doesn't count against their budget.
            if new == .inactive { WidgetPublisher.shared.enteringBackground() }
        }
    }
}

final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MainActor.assumeIsolated {
            QuickActions.update(Shared.model.library)
            // Launched in the background (woken by the watch, say): the scene phase doesn't change
            // to say so, so as on going there.
            if application.applicationState == .background { Shared.model.enteringBackground() }
        }
        #if WIZ_ICLOUD
        // iCloud tells the sync engine about changes this way
        application.registerForRemoteNotifications()
        #endif
        return true
    }

    #if WIZ_ICLOUD
    /// A silent push. The Control zone's (the account's library changed on another device) has
    /// CloudLibrary look again; the sync engine's own are nothing to do here.
    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await CloudLibrary.shared.remoteNotification(userInfo) ? .newData : .noData
    }
    #endif

    /// The scene's delegate takes the Home Screen quick actions (QuickActions.swift).
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = PhoneSceneDelegate.self
        return config
    }
}
