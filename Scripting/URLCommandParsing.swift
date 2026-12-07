import Foundation

// The setpilot:// URL scheme, for launchers and automation tools:
//
//   setpilot://power?on=toggle
//   setpilot://x-callback-url/scene?name=Ocean&speed=150&x-success=…&x-error=…
//
// The same commands as Shortcuts and the command-line tool (Core/Commands.swift): only what the
// app's controls do. Web pages can open these links too (after the browser asks), which is one
// reason there are no raw bulb methods here.
//
// With x-callback-url, x-success gets `state` (the light as JSON, as `setpilot get --json`
// prints it but without the bulb's MAC and address), or for list links `items` (bulbs by name
// only); x-error gets `errorCode` and `errorMessage`. A callback is opened only if it's an http
// or https link or the answer Shortcuts' Open X-Callback URL adds itself; any other isn't
// (`callbackAnswer`).

enum URLCommands {
    /// The command a URL asks for, or why it isn't one.
    static func command(from url: URL) -> Result<ScriptCommand, ScriptError> {
        guard url.scheme?.lowercased() == "setpilot" else {
            return .failure(bad("Not a setpilot:// link."))
        }
        // setpilot://power?… or setpilot://x-callback-url/power?…
        var action = url.host()?.lowercased() ?? ""
        if action == "x-callback-url" {
            action = url.pathComponents.dropFirst().first?.lowercased() ?? ""
        }
        let items = queryItems(url)
        func value(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name }?.value
        }
        // A number that's there but isn't one is an error, not left out without a word.
        var invalid: String?
        func int(_ name: String) -> Int? {
            guard let v = value(name) else { return nil }
            if let n = Int(v.trimmingCharacters(in: .whitespaces)) { return n }
            if invalid == nil { invalid = name }
            return nil
        }
        _ = int("fade") // checked here, used by the caller
        func flag(_ name: String) -> Bool? {
            switch value(name)?.lowercased() {
            case "1", "true", "yes", "on": true
            case "0", "false", "no", "off": false
            default: nil
            }
        }
        // "switch on" for colour, temperature and scenes: only true means anything (false leaves
        // it as it is); anything else is an error, not ignored without a word. (Power's own `on`
        // takes "toggle" too.)
        let switchOn: Bool? = flag("on") == true ? true : nil
        var unknownAction = false

        let parsed: Result<ScriptCommand, ScriptError> = {
        switch action {
        case "get", "state":
            return .success(.get)
        case "power":
            switch value("on")?.lowercased() {
            case nil, "toggle": return .success(.power(nil))
            default:
                guard let on = flag("on") else {
                    return .failure(bad("on is true, false or toggle."))
                }
                return .success(.power(on))
            }
        case "brightness", "dimming", "dim":
            guard let level = int("level") ?? int("value") else {
                return .failure(bad("Give level=1–100."))
            }
            return .success(.brightness(level))
        case "brighter", "dimmer":
            // 1–100: the action says which way (a negative step would go the other).
            let step = int("step") ?? 10
            guard (1...100).contains(step) else { return .failure(bad("The step is 1–100.")) }
            return .success(.adjustBrightness(action == "brighter" ? step : -step))
        case "colour", "color", "rgb", "rgbcw":
            let r = int("r") ?? 0, g = int("g") ?? 0, b = int("b") ?? 0, c = int("c") ?? 0,
                w = int("w") ?? 0
            return .success(.colour(r: r, g: g, b: b, c: c, w: w, power: switchOn))
        case "temperature", "temp", "kelvin":
            guard let k = int("kelvin") ?? int("k") ?? int("value") else {
                return .failure(bad("Give kelvin=…."))
            }
            return .success(.temperature(k, scale: value("scale"), power: switchOn))
        case "scene":
            guard let name = value("name") ?? value("id") else {
                return .failure(bad("Give name=… (or id=…)."))
            }
            return .success(.scene(name, speed: int("speed"), power: switchOn))
        case "custom-scene", "customscene":
            guard let name = value("name") ?? value("id") else {
                return .failure(bad("Give name=… (or id=…)."))
            }
            return .success(.customScene(name, power: switchOn))
        case "speed":
            guard let s = int("value") ?? int("speed") else {
                return .failure(bad("Give value=10–200."))
            }
            return .success(.speed(s))
        case "preset":
            guard let name = value("name") ?? value("id") else {
                return .failure(bad("Give name=… (or id=…)."))
            }
            return .success(.preset(name))
        case "set":
            // Several at once: rgb=r,g,b[,c,w] | temp (with scale) | scene | custom; speed,
            // brightness, power=on|off.
            var rgb: [Int]?
            if let text = value("rgb") {
                let parts = text.split(separator: ",", omittingEmptySubsequences: false)
                    .map { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard parts.allSatisfy({ $0 != nil }) else {
                    return .failure(bad("rgb is r,g,b (and optionally c,w), each 0–255."))
                }
                rgb = parts.compactMap { $0 }
            }
            let power = flag("power")
            if value("power") != nil, power == nil { return .failure(bad("power is on or off.")) }
            return .success(.set(ScriptChange(rgbcw: rgb, temp: int("temp") ?? int("kelvin"),
                                              scale: value("scale"),
                                              scene: value("scene"), customScene: value("custom"),
                                              speed: int("speed"),
                                              brightness: int("brightness"), power: power)))
        case "list":
            guard let kind = value("what").flatMap({ ScriptList(rawValue: $0.lowercased()) }) else {
                return .failure(bad("Give what=presets, scenes, custom-scenes, scales or bulbs."))
            }
            return .success(.list(kind))
        case "switch", "bulb":
            guard let bulb = value("bulb") ?? value("name") else {
                return .failure(bad("Give bulb=… (a name, MAC or address)."))
            }
            return .success(.switchBulb(bulb))
        default:
            unknownAction = true
            return .failure(bad("Unknown action “\(action)”."))
        }
        }()
        // The action first (an unknown one says so), then a number that isn't one (not "Give …"
        // for it), then what doesn't go with it, said rather than ignored: `on` only where it
        // switches the bulb on, a fade only on changes.
        if !unknownAction, let invalid {
            return .failure(bad("\(invalid) has to be a whole number."))
        }
        guard case .success(let command) = parsed else { return parsed }
        let switches: Set<String> = ["colour", "color", "rgb", "rgbcw", "temperature", "temp",
                                     "kelvin", "scene", "custom-scene", "customscene"]
        if value("on") != nil, action != "power" {
            if !switches.contains(action) {
                return .failure(bad(action == "set"
                                    ? "Use power=on with set, not on=."
                                    : "on doesn't go with \(action)."))
            }
            if flag("on") == nil { return .failure(bad("on is true or false.")) }
        }
        if value("fade") != nil, !command.changes {
            return .failure(bad("A fade doesn't go with \(action)."))
        }
        // A speed only where it's taken (a custom scene's goes with set).
        if value("speed") != nil, !["scene", "speed", "set"].contains(action) {
            return .failure(bad(["custom-scene", "customscene"].contains(action)
                ? "speed doesn't go with \(action): use set?custom=…&speed=…."
                : "speed doesn't go with \(action)."))
        }
        return parsed
    }

    /// The query, with "+" as a space as many launchers encode one (before the percent-decoding,
    /// so an encoded "+", %2B, stays a "+").
    static func queryItems(_ url: URL) -> [URLQueryItem] {
        let encoded =
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
        return encoded.map { item in
            URLQueryItem(name: item.name.removingPercentEncoding ?? item.name,
                         value: item.value.map {
                             $0.replacingOccurrences(of: "+", with: "%20")
                                 .removingPercentEncoding ?? $0
                         })
        }
    }

    private static func bad(_ message: String) -> ScriptError {
        ScriptError(code: .badArguments, message: message)
    }

    /// The fade a link asks for (fade=ms, for any change), if any.
    static func fade(from url: URL) -> Int? {
        queryItems(url).first {
            $0.name.lowercased() == "fade"
        }?.value.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Callbacks are an allowlist: setPilot opens an x-success or x-error only if it's a web link
    /// (http or https, with a host) or the answer Shortcuts' Open X-Callback URL adds itself
    /// (`isShortcutsCallback`). Every other callback isn't opened.
    static func isWebCallback(_ callback: URLComponents, scheme: String) -> Bool {
        (scheme == "http" || scheme == "https") && !(callback.host ?? "").isEmpty
    }

    /// The Shortcuts app's schemes, and those of the Workflow app it grew from ("shortcuts",
    /// "shortcuts-production", "workflow" and any other "shortcuts-…" or "workflow-…"): a callback
    /// under any of them is opened only in the form `isShortcutsCallback` takes.
    static func isShortcutsScheme(_ scheme: String) -> Bool {
        let s = scheme.lowercased()
        return s == "shortcuts" || s == "workflow" || s.hasPrefix("shortcuts-")
               || s.hasPrefix("workflow-")
    }

    /// Whether a callback under one of Shortcuts' schemes is the one its Open X-Callback URL adds
    /// itself (<scheme>://x-callback-url/ic-success/<UUID>, or ic-error for x-error), so that
    /// action gets its answer. Any other link under those schemes isn't opened.
    static func isShortcutsCallback(_ callback: URLComponents, key: String) -> Bool {
        let step = key == "x-success" ? "ic-success" : "ic-error"
        guard callback.host?.lowercased() == "x-callback-url",
              callback.user == nil, callback.password == nil, callback.port == nil,
              callback.query == nil, callback.fragment == nil else { return false }
        let parts = callback.path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0].isEmpty && parts[1] == step
            && UUID(uuidString: String(parts[2])) != nil
    }

    /// What becomes of a link's x-success or x-error.
    enum Callback: Equatable {
        /// The link gave none.
        case absent
        /// It gave one that isn't opened; the reason is written as sentences, for the status line.
        case refused(String)
        /// The URL to open, with the result added.
        case open(URL)
    }

    /// The x-success or x-error URL with the result added, if the link gave one (and it may be
    /// opened). The state goes without the bulb's MAC and address: a web page needn't learn them.
    /// Its name is matched without regard to case, as every other parameter is (its value is
    /// taken as it is, without reading "+" as a space, so a callback keeps its own query).
    static func callback(for url: URL, result: ScriptResult) -> URL? {
        if case .open(let back) = callbackAnswer(for: url, result: result) { return back }
        return nil
    }

    /// As `callback(for:result:)`, telling a callback not given from one that isn't opened.
    static func callbackAnswer(for url: URL, result: ScriptResult) -> Callback {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let key = result.error == nil ? "x-success" : "x-error"
        guard let target = items.first(where: { $0.name.lowercased() == key })?.value,
              !target.trimmingCharacters(in: .whitespaces).isEmpty else { return .absent }
        guard var callback = URLComponents(string: target),
              let scheme = callback.scheme?.lowercased() else {
            return .refused("The \(key) link wasn't opened. It isn't a link setPilot can open.")
        }
        if isShortcutsScheme(scheme) {
            guard isShortcutsCallback(callback, key: key) else {
                return .refused("The \(key) link wasn't opened. setPilot opens a \(scheme): link only as the answer Shortcuts' Open X-Callback URL adds itself.")
            }
        } else if !isWebCallback(callback, scheme: scheme) {
            return .refused("The \(key) link wasn't opened. setPilot opens only web links (http or https) and Shortcuts' own answers as callbacks.")
        }
        var extra: [URLQueryItem] = []
        if let error = result.error {
            extra = [URLQueryItem(name: "errorCode", value: error.code.rawValue),
                     URLQueryItem(name: "errorMessage", value: error.message)]
        } else if let list = result.items {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let data = try? encoder.encode(list) {
                extra = [URLQueryItem(name: "items", value: String(decoding: data, as: UTF8.self))]
            }
        } else if var state = result.state {
            state.bulb.mac = nil
            state.bulb.address = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let data = try? encoder.encode(state) {
                extra = [URLQueryItem(name: "state", value: String(decoding: data, as: UTF8.self))]
            }
        }
        // Encoded here, "+", "&" and "=" too: URLComponents leaves a "+" as it is, which a page
        // reading the query (as setPilot's own links are read) would take for a space.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = extra.map { item in
            URLQueryItem(name: item.name.addingPercentEncoding(withAllowedCharacters: allowed)
                         ?? item.name,
                         value: item.value?.addingPercentEncoding(withAllowedCharacters: allowed))
        }
        callback.percentEncodedQueryItems = (callback.percentEncodedQueryItems ?? []) + encoded
        guard let back = callback.url else {
            return .refused("The \(key) link wasn't opened. It isn't a link setPilot can open.")
        }
        return .open(back)
    }
}
