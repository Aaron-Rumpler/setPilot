import SwiftUI

extension Model {
    /// Rounds to whole numbers and triggers a send only on user edits (not on syncs/pushes).
    func binding(_ kp: ReferenceWritableKeyPath<Model, Double>) -> Binding<Double> {
        let field: PilotField = kp == \.dimming ? .dimming : kp == \.speed ? .speed : .colour
        return Binding(
            get: { self[keyPath: kp] },
            set: {
                var v = $0.rounded()
                if kp == \.speed { v = self.allowedSpeed(v) } // (not to a speed that makes a playing scene flash)
                guard v != self[keyPath: kp] else { // continuous sliders move in fractions
                    if kp == \.speed { self.noteHeldSpeed() } // held where it is: why, as nothing goes
                    return
                }
                self.noteUndoPoint() // before the change: how it was
                self[keyPath: kp] = v
                self.changed(field)
            }
        )
    }

    var powerBinding: Binding<Bool> {
        Binding(get: { self.isOn ?? false }, set: { self.power($0) })
    }

    var linkColour: Color {
        switch link {
        case .none: .secondary.opacity(0.5)
        case .connecting: .yellow
        case .connected: .green
        case .unreachable: .red
        }
    }

    var linkText: String {
        switch link {
        case .none: "No bulb chosen"
        case .connecting: "Connecting…"
        case .connected: "Connected" + (rssi.map { " · \($0 < 0 ? "\u{2212}" : "")\(abs($0)) dBm" } ?? "")
        case .unreachable: "Not answering"
        }
    }
}
