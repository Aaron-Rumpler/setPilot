import Foundation

extension LightChange {
    /// What sending this will send, for Compose (custom scenes' definitions shortened).
    /// `isOn` is the bulb's power now; `channels` gives a custom CCT scale's channels at a kelvin
    /// as JSON (`"r":…,"g":…`), or nil if they aren't known here.
    /// `owedSpeed`: a scene speed changed while the bulb was off, which goes with switching it on
    /// (Model's `owedSpeed`).
    /// While Advanced Light Options is on (AdvancedLight): `sceneSpeed`, the speed a custom scene's
    /// setPilot carries when the change has none of its own (the controls'), as
    /// `AdvancedLight.withSceneSpeed` adds it; and `devices`, the parts every setPilot goes to
    /// (`AdvancedLight.sentParts`). Both nil while it's off, when neither is sent.
    func preview(isOn: Bool?, owedSpeed: Int? = nil, sceneSpeed: Int? = nil, devices: Int? = nil,
                 channels: (UUID, Int) -> String?) -> String {
        var parts: [String] = []
        switch colour {
        case let .rgbcw(r, g, b, c, w)?:
            parts.append("\"r\":\(r),\"g\":\(g),\"b\":\(b),\"c\":\(c),\"w\":\(w)")
        case let .temp(k)?: parts.append("\"temp\":\(k)")
        case let .scene(id, _)?: parts.append("\"sceneId\":\(id)")
        case let .custom(_, own)?:
            parts.append("\"sceneId\":\(Scenes.inlineCustom),\"elm\":{…}")
            // With the scene, whether the bulb's to be off or not.
            if let sceneSpeed {
                parts.append("\"speed\":\(ItemLimits.speed.clamp(own ?? sceneSpeed))")
            }
        case let .customCCT(id, k)?:
            parts.append(channels(id, k) ?? "\"r\":…,\"g\":…,\"b\":…,\"c\":…,\"w\":…")
        case nil: break
        }
        if let d = dimming { parts.append("\"dimming\":\(d)") }
        // As Model.send: a fade goes with a change or with switching (on or off), never alone.
        if let f = fade, !parts.isEmpty || power != nil { parts.append("\"trans\":\(f)") }
        if power == true { parts.append("\"state\":true") }
        if power == false || (power == nil && isOn == false && !parts.isEmpty) {
            parts.append("\"state\":false")
        }
        if parts.isEmpty { return "Nothing to send" }
        func pilot(_ params: [String]) -> String {
            "setPilot {" + (params + (devices.map { ["\"devices\":\($0)"] } ?? []))
                .joined(separator: ",") + "}"
        }
        var text = pilot(parts)
        // As Model.send: no speed while it's (to be) off, as on its own it would switch it on.
        let off = power == false || (power == nil && isOn == false)
        switch colour {
        case let .scene(_, s?)?, let .custom(_, s?)?:
            if !off { text += "\nthen " + pilot(["\"speed\":\(s)"]) }
        case nil:
            // At the same moment when only switching on; after the change otherwise.
            if !off, let s = owedSpeed {
                text += "\n\(dimming == nil ? "and" : "then") " + pilot(["\"speed\":\(s)"])
            }
        default: break
        }
        return text
    }

    /// Something worth saying about this change before sending it, if anything.
    /// RGBCW with every channel at 0, which the bulb refuses.
    var allChannelsZero: Bool {
        if case .rgbcw(0, 0, 0, 0, 0)? = colour { return true }
        return false
    }

    static let allZeroNote =
        "The bulb refuses all five channels at 0: raise at least one to send this."

    /// `sceneSpeed` as for `preview`: non-nil while Advanced Light Options is on.
    func note(isOn: Bool?, sceneSpeed: Int? = nil) -> String? {
        if allChannelsZero { return Self.allZeroNote }
        if power == false, fade != nil {
            return "The bulb may ignore the fade when switching off and use its own fade-out. To fade out slowly, fade the brightness down instead."
        }
        if isOn == false && power == nil && (colour != nil || dimming != nil) {
            return "The bulb is off and stays off; the change shows when it's switched on."
        }
        switch colour {
        case .custom(_, _?)? where power != false && sceneSpeed != nil:
            return "With \(AdvancedLight.settingName) on, the speed goes with the scene, and again in a setPilot of its own just after, as the firmware may ignore it alongside anything else."
        case .scene(_, _?)? where power != false, .custom(_, _?)? where power != false:
            // (Not when it's to be off: no speed is sent after it then.)
            return "The speed goes in a setPilot of its own just after: the firmware ignores it alongside anything else."
        default:
            return nil
        }
    }

    var isEmpty: Bool { colour == nil && dimming == nil && power == nil }
}
