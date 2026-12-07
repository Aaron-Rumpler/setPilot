import AppKit
import SwiftUI

/// The menu bar item's panel: status, power, and the same light controls as the window.
struct MenuBarPanel: View {
    let model: Model
    @AppStorage(Model.addressKey) private var ip = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BulbPicker(model: model)

            HStack(spacing: 8) {
                Circle()
                    .fill(model.linkColour)
                    .frame(width: 8, height: 8)
                Text(model.linkText).font(.callout).foregroundStyle(.secondary)
                Spacer()
                ProgressView()
                    .controlSize(.small)
                    .opacity(model.pending ? 1 : 0)
                    .help("Waiting for the bulb to confirm")
                    .accessibilityLabel("Waiting for the bulb to confirm")
                    .accessibilityHidden(!model.pending)
                ComposeToggle(model: model)
                    .disabled(!model.canControl)
                Toggle("Power", isOn: model.powerBinding)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!model.canControl)
            }

            if model.canControl {
                if !model.library.presets.isEmpty {
                    PresetGrid(model: model, columns: 4, featuredOnly: true)
                    Divider()
                }
                LightControls(model: model, compact: true)
                // What became of the last change, as the window's status line says it: a Mac used
                // from the menu bar alone has no other.
                if let mismatch = model.mismatch {
                    Label(mismatch, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(mismatch)
                } else if !model.status.isEmpty {
                    Text(model.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(model.status)
                }
            } else {
                Text(ip.isEmpty ? "Choose a bulb above"
                     : model.link == .unreachable ? (model.status.isEmpty
                         ? BulbReasons.statusLine(BulbReasons.notAnswering) : model.status)
                     : "Waiting for the bulb to answer")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 14) {
                Button("Open setPilot") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Button("Settings…") {
                    openSettings()
                    NSApp.activate()
                }
                Spacer()
                Button("Quit setPilot") {
                    AppDelegate.reallyQuit = true
                    NSApp.terminate(nil)
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 400)
        // (VoiceOver: as it changes. With the main window open too, each is said once.)
        .announcesStatus(of: model)
        .onAppear {
            model.startIfSaved()
            model.takeWidgetRefusal() // (the panel opens without bringing the app to the front)
        }
    }
}

extension Model {
    /// Why a widget's or control's tap did nothing, if one did since the app was last looked at:
    /// they run in their extension, which leaves it in the App Group (SharedStore.noteRefusal).
    /// In the status line, as the iPhone's are.
    func takeWidgetRefusal() {
        if let why = SharedStore.takeRefusal() { say(BulbReasons.statusLine(why)) }
    }
}
