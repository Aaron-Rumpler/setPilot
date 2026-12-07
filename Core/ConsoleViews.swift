import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The console's parts, shared by the Mac's Console window and the iPhone's Console screen.

enum Pasteboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// The console's settings (ConsoleComposer's; ConsoleLog loads a request into the first five).
enum ConsoleKey {
    static let method = "consoleMethod"
    static let params = "consoleParams"
    static let raw = "consoleRaw"
    static let rawMode = "consoleRawMode"
    static let sendParams = "consoleSendParams"
    static let keepOff = "consoleDontSwitchOn"
    static let retry = "consoleRetry"
    static let fullReply = "consoleFullReply"
}

/// Method, params, send, reply; or (raw mode) a whole message, sent exactly as typed.
struct ConsoleComposer: View {
    let model: Model
    @Environment(\.confirmFlashing) private var confirmFlashing
    @AppStorage(ConsoleKey.method) private var method = "getPilot"
    @AppStorage(ConsoleKey.params) private var params = "{}"
    @AppStorage(ConsoleKey.rawMode) private var rawMode = false
    /// Off: the request has no params key at all.
    @AppStorage(ConsoleKey.sendParams) private var sendParams = true
    @AppStorage(ConsoleKey.raw) private var raw = ConsoleComposer.defaultRaw
    /// The raw message to start with (ConsoleLog stores into the same key).
    static let defaultRaw = #"{"method": "getPilot", "params": {}}"#
    @AppStorage(ConsoleKey.keepOff) private var keepOff = false
    @AppStorage(ConsoleKey.retry) private var retry = true
    @AppStorage(ConsoleKey.fullReply) private var fullReply = false
    @State private var confirming: String?
    /// The message the caution above is about.
    @State private var cautionFor: Message?

    /// The message as it's being sent, to check it's what was asked about (another window, which
    /// shares these settings, may have edited it meanwhile).
    private struct Message: Equatable {
        let rawMode: Bool, raw: String, method: String, params: String, sendParams: Bool,
            keepOff: Bool
    }
    private var message: Message {
        Message(rawMode: rawMode, raw: raw, method: method, params: params, sendParams: sendParams,
                keepOff: keepOff)
    }

    private var trimmedMethod: String { method.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsed: Result<[String: Any], JSONText.ParamsError> { JSONText.parseParams(params) }
    /// The raw message, if it's a JSON object. Not one with a key repeated: JSONSerialization
    /// keeps one of them and the bulb's parser may take the other, so it's checked as text.
    /// Nor one with an escape in a key, which may decode to a repeat (or to sceneId).
    private var rawObject: [String: Any]? {
        rawRepeatsKey || rawEscapesKey ? nil : Net.json(Data(raw.utf8))
    }
    private var rawRepeatsKey: Bool { JSONText.hasRepeatedKey(raw) }
    private var rawEscapesKey: Bool { JSONText.hasEscapedKey(raw) }
    /// The method being sent: the one typed, or the one in the raw message (if any).
    private var currentMethod: String {
        rawMode ? (rawObject?["method"] as? String ?? "") : trimmedMethod
    }
    private var known: BulbAPI.Method? { BulbAPI.method(currentMethod) }
    /// What to say before sending: the method's caution, or for raw text that won't parse here
    /// (the bulb's own parser may still take it), that of any cautioned method named in it. With
    /// an escape, a method may be spelt unseen: a caution that says so.
    private var caution: String? {
        guard rawMode, rawObject == nil else { return known?.caution }
        if let named = BulbAPI.all.first(where: {
            $0.caution != nil && raw.contains($0.name)
        })?.caution {
            return named
        }
        return rawEscapesKey || raw.contains("\\u")
            ? "setPilot can't read this message, so it can't tell what it changes on the bulb."
            : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if rawMode {
                    Text("Raw message").font(.headline)
                } else {
                    TextField("Method", text: $method)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .frame(maxWidth: 260)
                }
                methodMenu
                Toggle("Raw", isOn: Binding(get: { rawMode }, set: { setRawMode($0) }))
                    .help("Edit the whole message and send it exactly as typed, without wrapping it in method and params")
                    #if os(iOS)
                    .toggleStyle(.button)
                    #endif
                Spacer()
                if model.consoleWaiting != nil { ProgressView().controlSize(.small) }
                Button {
                    send()
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help("Send to the bulb (⌘↩)")
            }

            methodInfo

            #if os(macOS)
            // Drag the divider to give the editor or the reply more room.
            VSplitView {
                VStack(alignment: .leading, spacing: 10) { editorPane }
                    .frame(minHeight: 110)
                    .padding(.bottom, 8)
                VStack(alignment: .leading, spacing: 6) { reply }
                    .frame(minHeight: 80)
                    .padding(.top, 8)
            }
            #else
            editorPane
            Divider()
            reply
            #endif
        }
        .padding(14)
        .confirmationDialog(currentMethod.isEmpty ? "Send this message?" : "Send \(currentMethod)?",
                            isPresented: Binding(get: { confirming != nil },
                                                 set: { if !$0 { confirming = nil } })) {
            Button("Send", role: .destructive) {
                send(confirmed: true, flashOK: true, asked: cautionFor)
            }
        } message: {
            Text(confirming ?? "")
        }
    }

    /// The params (or raw message) editor and its options.
    @ViewBuilder private var editorPane: some View {
        if rawMode || sendParams {
            JSONEditor(text: rawMode ? $raw : $params, label: rawMode ? "Raw message" : "Params")
                .frame(minHeight: 70)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
        } else {
            Text(verbatim: "No params: the request is \(JSONText.compact(["method": trimmedMethod])) and nothing else.")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
        }
        HStack(spacing: 14) {
            if !rawMode {
                Toggle("Params", isOn: $sendParams)
                    .help("Send a params object (switch off to leave the key out of the request altogether)")
            }
            if rawMode || sendParams { parseStatus }
            Spacer()
            if !rawMode && trimmedMethod == "setPilot" {
                Toggle("Don't switch on", isOn: $keepOff)
                    .help(#"A setPilot without "state" switches the bulb on. While the bulb is off, this adds "state": false, as the app's own controls do, so the change waits for the bulb to be switched on"#)
            }
            Toggle("Retry", isOn: $retry)
                .disabled(rawMode && currentMethod.isEmpty)
                .help("Send again until the bulb answers (up to 5 times over about 4 s, as for the app's own one-off commands); needs a method to recognise the reply")
            Menu("Format") {
                Button("Indented") { format(compact: false) }
                Button("Compact") { format(compact: true) }
            } primaryAction: {
                format(compact: false)
            }
            .fixedSize()
            .disabled(rawMode ? rawObject == nil : !sendParams || (try? parsed.get()) == nil)
            .help("Tidy the JSON into indented form (or, from the menu, onto one line)")
        }
        .font(.callout)
        #if os(iOS)
        .toggleStyle(.button) // a row of switches doesn't fit on a phone
        #endif
    }

    private var canSend: Bool {
        guard model.link != .none else { return false }
        if rawMode { return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !trimmedMethod.isEmpty && (!sendParams || (try? parsed.get()) != nil)
    }

    /// Carries the request across: into one message when turning raw on, and back into method
    /// and params when turning it off (if the message has them).
    private func setRawMode(_ on: Bool) {
        if on {
            if !sendParams {
                raw = JSONText.pretty(["method": trimmedMethod])
            } else if let p = try? parsed.get() {
                raw = JSONText.pretty(["method": trimmedMethod, "params": p] as [String: Any])
            } else {
                // the name escaped
                raw = "{\"method\": \(JSONText.compact(trimmedMethod)), \"params\": \(params)}"
            }
        } else if let obj = rawObject, let m = obj["method"] as? String {
            method = m
            sendParams = obj["params"] != nil
            if let p = obj["params"] as? [String: Any] {
                params = p.isEmpty ? "{}" : JSONText.pretty(p)
            } else if let other = obj["params"] {
                // not an object: kept as typed, for the check to flag
                params = JSONText.pretty(other)
            } else {
                params = "{}"
            }
        }
        rawMode = on
    }

    private var methodMenu: some View {
        Menu {
            ForEach(BulbAPI.Kind.allCases, id: \.self) { kind in
                Section(kind.rawValue) {
                    ForEach(BulbAPI.all.filter { $0.kind == kind }) { m in
                        Button(m.name) { choose(m) }
                    }
                }
            }
        } label: {
            Label("Methods", systemImage: "list.bullet")
        }
        .fixedSize()
        .help("Known methods, with params to start from")
    }

    @ViewBuilder private var methodInfo: some View {
        Group {
            if let known {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(known.kind.badge)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(badgeColour(known.kind).opacity(0.18), in: Capsule())
                            .foregroundStyle(badgeColour(known.kind))
                        Text(known.summary).foregroundStyle(.secondary)
                    }
                    if let caution = known.caution {
                        Label(caution, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } else if !currentMethod.isEmpty {
                Text("Not a method the bulb takes over UDP, as far as setPilot knows: it's sent as typed.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private func badgeColour(_ kind: BulbAPI.Kind) -> Color {
        switch kind {
        case .read: .blue
        case .action: .teal
        case .write: .orange
        }
    }

    @ViewBuilder private var parseStatus: some View {
        if rawMode {
            if let obj = rawObject {
                if obj["method"] is String {
                    Label("Valid JSON", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Label("No method: sent as typed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if rawRepeatsKey {
                Label("A key is repeated: sent exactly as typed",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if rawEscapesKey {
                Label("A key has an escape in it: sent exactly as typed",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else {
                Label("Not a JSON object: sent exactly as typed",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } else {
            switch parsed {
            case .success:
                Label("Valid JSON", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .failure(let error):
                Label(error.message, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(error.message)
            }
        }
    }

    /// The reply to show: just its `result` (or `error`), or the whole message with Full reply on.
    /// Anything that isn't JSON is shown as it came.
    private var shownReply: (text: String, isJSON: Bool)? {
        if let failure = model.consoleFailure { return (failure, false) }
        guard let text = model.consoleReply else { return nil }
        guard let obj = Net.json(Data(text.utf8)) else { return (text, false) }
        if fullReply { return (JSONText.pretty(obj), true) }
        if let result = obj["result"] { return (JSONText.pretty(result), true) }
        if let error = obj["error"] { return (JSONText.pretty(["error": error]), true) }
        return (JSONText.pretty(obj), true)
    }

    @ViewBuilder private var reply: some View {
        HStack {
            Text("Reply").font(.headline)
            Spacer()
            Toggle("Full reply", isOn: $fullReply)
                .help("Show the whole message the bulb sent, not just its result")
                #if os(iOS)
                .toggleStyle(.button)
                #endif
            if let shown = shownReply {
                Button {
                    Pasteboard.copy(shown.text)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }
        }
        .font(.callout)
        ScrollView {
            Group {
                if let shown = shownReply {
                    if model.consoleFailure != nil {
                        Text(shown.text).foregroundStyle(.red)
                    } else if shown.isJSON {
                        Text(JSONHighlighter.highlight(shown.text))
                    } else {
                        Text(shown.text)
                    }
                } else if let waiting = model.consoleWaiting {
                    Text(verbatim: waiting.isEmpty
                         ? "Waiting for a reply…"
                         : "Waiting for \(waiting)…").foregroundStyle(.secondary)
                } else {
                    Text("Nothing sent from here yet").foregroundStyle(.tertiary)
                }
            }
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 60)
    }

    private func choose(_ m: BulbAPI.Method) {
        // With a light's parts, say, while Advanced Light Options is on.
        let text = AdvancedLight.isOn ? m.advancedTemplate ?? m.template : m.template
        let template = (try? JSONText.parseParams(text).get()) ?? [:]
        if rawMode {
            raw = JSONText.pretty(["method": m.name, "params": template] as [String: Any])
        } else {
            method = m.name
            params = template.isEmpty ? "{}" : JSONText.pretty(template)
            if !template.isEmpty { sendParams = true } // the template is what was asked for
        }
    }

    private func format(compact: Bool) {
        func text(_ v: Any) -> String { compact ? JSONText.compact(v) : JSONText.pretty(v) }
        if rawMode {
            if let obj = rawObject { raw = text(obj) }
        } else if let p = try? parsed.get() {
            params = p.isEmpty ? "{}" : text(p)
        }
    }

    /// The scene playing, if a speed for it can't be judged (Scripting.playingUnjudged).
    private var playingUnjudged: String? { Scripting.playingUnjudged(model) }

    /// `asked`: the message a question was about, once answered: sent only if it's unchanged.
    private func send(confirmed: Bool = false, flashOK: Bool = false, asked: Message? = nil) {
        guard canSend else { return }
        let message = self.message
        if let asked, asked != message {
            model.consoleFailure = "The message was edited while being asked about; send it again"
            return
        }
        // A setPilot with an inline scene that flashes, or a speed that makes the custom scene
        // playing flash: asked about first, as anywhere in the app.
        // Raw text that won't parse here (or repeats a key) but has a scene in it: the bulb's own
        // parser may still take it, and what it would play can't be judged, so asked about anyway.
        // So is any with an escaped key or a \u anywhere: it may spell either, unseen. And any that
        // names a method that may flash: its speed or pulse can't be judged from unparsed text.
        if !flashOK, rawMode, rawObject == nil,
           rawEscapesKey || raw.contains("\\u") || raw.contains("elm") || raw.contains("sceneId")
            || ["setPilot", "setEffect", "syncBroadcastPilot"]
                .contains(where: { raw.contains($0) }) {
            confirmFlashing("", flashes: true, unknown: true, unparsed: true) {
                send(confirmed: confirmed, flashOK: true, asked: message)
            }
            return
        }
        if !flashOK, currentMethod == "setPilot" {
            let params = rawMode
                ? rawObject?["params"] as? [String: Any]
                : (sendParams ? try? parsed.get() : nil)
            let speed = Flashing.judgedSpeed(params?["speed"])
            // One of the bulb's stored scenes plays instead of any inline elm, and can't be judged.
            // Nor can any other ID that isn't built in, sent without an elm object: the bulb plays
            // whatever it keeps under it (a stored scene, or the inline one last sent).
            if let id = (params?["sceneId"] as? NSNumber)?.intValue,
               Scenes.isStoredSlot(id)
                   || (!Scenes.isBuiltIn(id) && !(params?["elm"] is [String: Any])) {
                confirmFlashing(Scenes.name(id), flashes: true, unknown: true) {
                    send(confirmed: confirmed, flashOK: true, asked: message)
                }
                return
            }
            // An elm that isn't an object, or whose steps can't be read, can't be judged either,
            // nor one with a field other than the bulb's default, which a light may play in ways
            // the steps don't show (Flashing.canJudge), unless its modifier is known to be fast.
            // One that can is judged at the fastest speed (as a light show's are): once sent it's
            // no custom scene setPilot knows, so a speed sent later can't be judged against it.
            if let p = params, let elm = p["elm"] {
                let object = elm as? [String: Any]
                let unknown = !(object.map { Flashing.judged(elm: $0, speed: 200) } ?? false)
                if unknown || object.map({ Flashing.flashes(elm: $0, speed: 200) }) == true {
                    confirmFlashing("", flashes: true, unknown: unknown) {
                        send(confirmed: confirmed, flashOK: true, asked: message)
                    }
                    return
                }
            }
            let light = ["sceneId", "elm", "r", "g", "b", "c", "w", "temp"]
            if let p = params, let speed, !light.contains(where: { p[$0] != nil }) {
                if let name = Scripting.playingFlashes(at: speed, model) {
                    confirmFlashing(name, flashes: true,
                                    unknown: Scripting.playingCantJudge(at: speed, model)) {
                        send(confirmed: confirmed, flashOK: true, asked: message)
                    }
                    return
                }
                if let name = playingUnjudged {
                    confirmFlashing(name, flashes: true, unknown: true) {
                        send(confirmed: confirmed, flashOK: true, asked: message)
                    }
                    return
                }
            }
        }
        // setEffect's pulse effect, and a broadcast pilot with a scene in it, may flash or start a
        // stored scene. Not confirmed on firmware, so asked about as "may flash": the safe side.
        if !flashOK, currentMethod == "setEffect" || currentMethod == "syncBroadcastPilot" {
            var params: Any?
            if rawMode {
                params = rawObject?["params"]
            } else if sendParams { params = try? parsed.get() }
            // At any depth (a broadcast pilot may be nested).
            func has(_ value: Any?, _ test: (String, Any) -> Bool) -> Bool {
                if let dict = value as? [String: Any] {
                    return dict.contains { test($0.key, $0.value) || has($0.value, test) }
                }
                if let list = value as? [Any] { return list.contains { has($0, test) } }
                return false
            }
            let mayFlash: Bool
            if currentMethod == "setEffect" {
                mayFlash = has(params) { key, value in
                    key == "pulse" || key == "pulseCount"
                        || (key == "type" && (value as? String) == "pulse")
                }
            } else {
                mayFlash = has(params) { key, _ in key == "sceneId" || key == "elm" }
            }
            if mayFlash {
                confirmFlashing("", flashes: true, unknown: true) {
                    send(confirmed: confirmed, flashOK: true, asked: message)
                }
                return
            }
            // A broadcast speed with no light in it changes the custom scene playing, as a
            // setPilot's does, so it's checked the same way.
            if currentMethod == "syncBroadcastPilot" {
                var speeds: [Int] = []
                let light = ["r", "g", "b", "c", "w", "temp"]
                let lit = has(params) { key, value in
                    if key == "speed", let s = Flashing.judgedSpeed(value) { speeds.append(s) }
                    return light.contains(key)
                }
                if !lit,
                   let speed = speeds.first(where: { Scripting.playingFlashes(at: $0, model) != nil }),
                   let name = Scripting.playingFlashes(at: speed, model) {
                    confirmFlashing(name, flashes: true,
                                    unknown: Scripting.playingCantJudge(at: speed, model)) {
                        send(confirmed: confirmed, flashOK: true, asked: message)
                    }
                    return
                }
                if !lit, !speeds.isEmpty, let name = playingUnjudged {
                    confirmFlashing(name, flashes: true, unknown: true) {
                        send(confirmed: confirmed, flashOK: true, asked: message)
                    }
                    return
                }
            }
        }
        if !confirmed, let caution {
            confirming = caution
            cautionFor = message
            return
        }
        if rawMode {
            model.sendRawText(raw, retry: retry)
        } else if !sendParams {
            model.sendRaw(trimmedMethod, nil, keepOff: keepOff, retry: retry)
        } else if let p = try? parsed.get() {
            model.sendRaw(trimmedMethod, p, keepOff: keepOff, retry: retry)
        }
    }
}

/// The log: newest first, filterable, each entry copyable or loadable into the console.
struct ConsoleLog: View {
    let model: Model
    @AppStorage("logShowPushes") private var showPushes = true
    @AppStorage("logShowRegistration") private var showRegistration = true
    @AppStorage(ConsoleKey.method) private var method = "getPilot"
    @AppStorage(ConsoleKey.params) private var params = "{}"
    @AppStorage(ConsoleKey.raw) private var raw = ConsoleComposer.defaultRaw
    @AppStorage(ConsoleKey.rawMode) private var rawMode = false
    @AppStorage(ConsoleKey.sendParams) private var sendParams = true
    @AppStorage(Model.logLimitKey) private var limit = 1000
    /// Rows indented over several lines, rather than one line each.
    @AppStorage("logPretty") private var pretty = false
    /// After "Edit in Console" has loaded a request (the iPhone switches to the console with it).
    var onEdit: () -> Void = {}

    private var shown: [LogEntry] {
        model.log.filter { e in
            (showPushes || e.kind != .push) && (showRegistration || e.method != "registration")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Log").font(.headline)
                Text(verbatim: "\(shown.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Toggle("Live updates", isOn: $showPushes)
                    .help("Show syncPilot pushes")
                Toggle("Registration", isOn: $showRegistration)
                    .help("Show the registration sent every 20 s for live updates, and its replies")
                Toggle("Indented", isOn: $pretty)
                    .help("Show each message indented over several lines")
                #if os(macOS)
                keepPicker
                copyAll
                clear
                #else
                Menu {
                    keepPicker
                    copyAll
                    clear
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                #endif
            }
            .font(.callout)
            #if os(iOS)
            .toggleStyle(.button)
            #endif
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            if shown.isEmpty {
                Text("Nothing yet. Requests, replies and live updates appear here as they happen.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.reversed())) { entry in
                            LogRow(entry: entry, pretty: pretty) { load(entry) }
                                .contextMenu { menu(entry) }
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var keepPicker: some View {
        Picker("Keep", selection: Binding(get: { limit }, set: { new in
            limit = new
            model.trimLog()
        })) {
            ForEach(Model.logLimitChoices, id: \.self) { Text(verbatim: "\($0) entries").tag($0) }
        }
        .fixedSize()
        .help("How many entries the log keeps; the oldest go first")
    }

    private var copyAll: some View {
        Button("Copy All") { Pasteboard.copy(model.logText(shown)) }
            .disabled(shown.isEmpty)
    }

    private var clear: some View {
        Button("Clear", role: .destructive) { model.log.removeAll() }
            .disabled(model.log.isEmpty)
    }

    @ViewBuilder private func menu(_ entry: LogEntry) -> some View {
        Button("Copy") {
            Pasteboard.copy(entry.text)
        }
        if entry.kind != .failure {
            Button("Edit in Console") { load(entry) }
        }
    }

    /// Puts a message into the console: a request as method and params (or as a raw message, in
    /// raw mode or if it has no method); anything else (a reply, a push) as a raw message. The raw
    /// message is the text as it went, laid out over lines; one that parsing would change (a key
    /// given twice, say) goes in exactly as it was sent, in raw mode.
    private func load(_ entry: LogEntry) {
        if entry.kind == .sent, !entry.parsingChangesIt, var obj = Net.json(Data(entry.text.utf8)),
           obj["hmac"] != nil {
            // setPilot's own signed request (raw text isn't signed): its signature was for when it
            // was sent, and raw mode doesn't sign, so it's left out rather than sent stale.
            obj["hmac"] = nil
            obj["env"] = nil // added for signing only
            if var params = obj["params"] as? [String: Any] {
                params["sigTs"] = nil
                obj["params"] = params
            }
            raw = JSONText.pretty(obj)
        } else if entry.parsingChangesIt || Net.json(Data(entry.text.utf8)) == nil {
            raw = entry.text
        } else {
            raw = JSONLayout.indented(entry.text)
        }
        if let request = entry.request {
            method = request.method
            let other = Net.json(Data(entry.text.utf8))?["params"]
            if let p = request.params {
                sendParams = true
                params = p.isEmpty ? "{}" : JSONText.pretty(p)
            } else if let other {
                // Not an object: kept as sent, for the check to flag (as leaving Raw mode does).
                sendParams = true
                params = JSONText.pretty(other)
            } else {
                sendParams = false
                params = "{}"
            }
        } else {
            rawMode = true
        }
        onEdit()
    }
}

struct LogRow: View {
    let entry: LogEntry
    var pretty = false
    /// Loads the message into the console (nil: no button, e.g. for failures).
    var onLoad: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date.formatted(LogEntry.timeFormat))
                .foregroundStyle(.secondary)
            Image(systemName: symbol)
                .foregroundStyle(colour)
                .frame(width: 14)
                .accessibilityLabel(label)
            Group {
                if entry.kind == .failure {
                    Text(entry.text).foregroundStyle(.red)
                } else {
                    // Indented, only the space between tokens changes: every key and value shows
                    // as it went (a key given twice, twice).
                    Text(JSONHighlighter.highlight(pretty && Net.json(Data(entry.text.utf8)) != nil
                                                   ? JSONLayout.indented(entry.text)
                                                   : entry.text))
                }
            }
            .lineLimit(pretty ? nil : 4)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            if entry.kind != .failure, let onLoad {
                Button(action: onLoad) {
                    Image(systemName: "square.and.arrow.up.on.square")
                }
                .buttonStyle(.borderless)
                .help("Put this message into the console")
                .accessibilityLabel("Edit in Console")
            }
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private var symbol: String {
        switch entry.kind {
        case .sent: "arrow.up.right"
        case .received: "arrow.down.left"
        case .push: "dot.radiowaves.left.and.right"
        case .failure: "xmark"
        }
    }

    private var colour: Color {
        switch entry.kind {
        case .sent: .blue
        case .received: .green
        case .push: .teal
        case .failure: .red
        }
    }

    private var label: String {
        switch entry.kind {
        case .sent: "Sent"
        case .received: "Received"
        case .push: "Live update"
        case .failure: "Failed"
        }
    }
}

#if os(macOS)
/// A plain-text editor for JSON, coloured as you type (NSTextView: SwiftUI's TextEditor can't be
/// coloured before macOS 26). Smart quotes and dashes are off, so what's typed stays valid JSON.
struct JSONEditor: NSViewRepresentable {
    @Binding var text: String
    /// What VoiceOver calls it: the params, or in Raw mode the whole message.
    var label = "Params"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.setAccessibilityLabel(label)
        view.string = text
        Self.colour(view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        (scroll.documentView as? NSTextView)?.setAccessibilityLabel(label)
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        // Replaced from outside (Raw switched, Format, Edit in Console): the undo steps were for
        // the text before, and applied to this one would garble it or go out of range.
        // (Text edits' undo steps aren't registered against one target we can name, and the
        // console window has nothing else to undo.)
        view.undoManager?.removeAllActions()
        Self.colour(view)
    }

    /// Colours the text with temporary attributes (display only; the text stays plain).
    static func colour(_ view: NSTextView) {
        guard let layout = view.layoutManager else { return }
        let all = NSRange(location: 0, length: (view.string as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for (range, kind) in JSONHighlighter.tokens(view.string) {
            layout.addTemporaryAttribute(.foregroundColor, value: nsColour(kind),
                                         forCharacterRange: NSRange(location: range.lowerBound,
                                                                    length: range.count))
        }
    }

    private static func nsColour(_ kind: JSONHighlighter.Kind) -> NSColor {
        switch kind {
        case .key: .systemBlue
        case .string: .systemRed
        case .number: .systemPurple
        case .literal: .systemPink
        case .punctuation: .secondaryLabelColor
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: JSONEditor
        init(_ parent: JSONEditor) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard let view = note.object as? NSTextView else { return }
            JSONEditor.colour(view)
            parent.text = view.string
        }
    }
}
#endif

#if os(iOS)
/// A plain-text editor for JSON, coloured as you type. Smart quotes and dashes are off, so what's
/// typed stays valid JSON.
struct JSONEditor: UIViewRepresentable {
    @Binding var text: String
    /// What VoiceOver calls it: the params, or in Raw mode the whole message.
    var label = "Params"

    /// Follows the text size as it changes (read here, so a change updates the view).
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Callout's size (16 pt at the default), scaled for the text size now.
    static var font: UIFont {
        UIFontMetrics(forTextStyle: .callout)
            .scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .regular))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = OwnUndoTextView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.textContainerInset = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        view.accessibilityLabel = label
        view.text = text
        Self.colour(view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.accessibilityLabel = label
        // The text size changed: coloured again in the new size.
        _ = typeSize
        if view.font?.pointSize != Self.font.pointSize {
            view.font = Self.font
            Self.colour(view)
        }
        guard view.text != text else { return }
        view.text = text
        // As on the Mac: undo steps from the old text would go out of range in the new.
        view.undoManager?.removeAllActions()
        Self.colour(view)
    }

    /// Recolours in place, so the text, selection and any marked (composing) text are kept.
    static func colour(_ view: UITextView) {
        let storage = view.textStorage
        let font = Self.font // scaled once for this pass
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttributes([.font: font, .foregroundColor: UIColor.label], range: all)
        for (range, kind) in JSONHighlighter.tokens(storage.string)
            where range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: uiColour(kind),
                                 range: NSRange(location: range.lowerBound, length: range.count))
        }
        storage.endEditing()
        view.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
    }

    private static func uiColour(_ kind: JSONHighlighter.Kind) -> UIColor {
        switch kind {
        case .key: .systemBlue
        case .string: .systemRed
        case .number: .systemPurple
        case .literal: .systemPink
        case .punctuation: .secondaryLabel
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: JSONEditor
        init(_ parent: JSONEditor) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            JSONEditor.colour(view)
            parent.text = view.text
        }
    }
}
/// A text view with an undo manager of its own: replacing its text clears only its own undo, not
/// the window's (which holds the light's changes).
private final class OwnUndoTextView: UITextView {
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
}

#endif
