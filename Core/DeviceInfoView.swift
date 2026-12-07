import SwiftUI

/// Every read the bulb answers over UDP, each a collapsible section with its reply as the bulb
/// sent it (or the error, flagged in the header). The light and identity start open.
struct DeviceInfoView: View {
    let model: Model
    @State private var expanded = BulbAPI.deviceInfoExpanded

    /// The ones the bulb answered first; ones it errored on (or didn't answer)
    /// after them, in order.
    private var methods: [String] { BulbAPI.deviceInfo.erroredLast(model.infoErrors) }
    private var allExpanded: Bool { methods.allSatisfy(expanded.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                summary
                Spacer()
                Button(allExpanded ? "Collapse All" : "Expand All") {
                    expanded = allExpanded ? [] : Set(methods)
                }
                Button {
                    Pasteboard.copy(allText)
                } label: {
                    Label("Copy All", systemImage: "doc.on.doc")
                }
                .disabled(model.info.isEmpty)
                .help("Copy every reply, each under its method's name")
            }
            .buttonStyle(.borderless)
            .font(.callout)

            ForEach(methods, id: \.self) { method in
                section(method)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        let read = methods.filter { model.info[$0] != nil && !model.infoReading.contains($0) }.count
        let failed = methods.filter { model.infoErrors[$0] != nil }.count
        HStack(spacing: 6) {
            if read < methods.count {
                ProgressView().controlSize(.small)
                Text(verbatim: "Reading… \(read) of \(methods.count)")
            } else if failed > 0 {
                Text(verbatim: "\(failed) of \(methods.count) had no reply or an error")
            } else {
                Text(verbatim: "All \(methods.count) read")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func section(_ method: String) -> some View {
        let isOpen = expanded.contains(method)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if isOpen { expanded.remove(method) } else { expanded.insert(method) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 12)
                        Text(verbatim: method)
                            .font(.headline.monospaced())
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(method)
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .help(BulbAPI.method(method)?.summary ?? "")

                // Being read again: that, rather than the last read's error.
                if model.info[method] == nil || model.infoReading.contains(method) {
                    ProgressView().controlSize(.mini)
                } else if let error = model.infoErrors[method] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Spacer()
                if let text = model.info[method] {
                    Button {
                        Pasteboard.copy(text)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy this reply")
                    .accessibilityLabel("Copy \(method)")
                }
            }
            if isOpen, let text = model.info[method] {
                Text(JSONHighlighter.highlight(text))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
            }
        }
    }

    /// Every reply read so far, in order, each under its method's name.
    private var allText: String {
        methods.compactMap { m in model.info[m].map { "\(m)\n\($0)" } }.joined(separator: "\n\n")
    }
}

extension Array where Element == String {
    /// The methods with no error first, then the ones with one, each in their own order.
    func erroredLast(_ errors: [String: String]) -> [String] {
        filter { errors[$0] == nil } + filter { errors[$0] != nil }
    }
}

/// Advanced Light Options: the Device panel's parts (Model.devicesOverride, setPilot's
/// `devices`), from how the light is laid out (Model.layout): a box for each of a light's
/// separately addressable parts, or why there's none. For this session only.
struct DevicesOverrideRow: View {
    let model: Model
    /// Its name above it (where no row label gives one: iPhone).
    var showsTitle = false

    /// Whether there's anything to say for the light: not for one of one part and one zone, nor
    /// while it's being read (each connection reads it again), only once reading it has failed,
    /// or while parts are ticked, which changes still go to.
    static func shows(_ model: Model) -> Bool {
        guard let layout = model.layout else {
            return model.infoErrors["getModelConfig"] != nil || model.devicesOverride != nil
        }
        return layout.addressing != .single
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsTitle { Text("Parts").accessibilityAddTraits(.isHeader) }
            switch model.layout?.addressing {
            case nil:
                if let chosen = model.devicesOverride {
                    note(unread(chosen))
                    Button("Send to Every Part") { model.chooseParts(nil) }
                        // (in a Form row, only the button: not the note above it)
                        .buttonStyle(.borderless)
                } else {
                    note("setPilot couldn't read how the light is laid out (getModelConfig), so its changes go to all of it. Opening Device Info reads it again.")
                }
            case .notReported?:
                note("The light doesn't say how many separately addressable parts it has, so setPilot's changes go to all of it.")
            case .parts(let parts)?:
                ForEach(0..<parts, id: \.self) { part in
                    Toggle("Part \(part + 1)", isOn: chosen(part)).tickBox()
                }
                note("This light has \(parts) separately addressable parts. Ticked, setPilot's own changes (\(Self.followers)) go only to those, until setPilot quits, another bulb is chosen or \(AdvancedLight.settingName) is turned off; none ticked, every part changes. The controls show the first part ticked. While the parts may be playing different scenes or speeds (from each time setPilot connects or may have missed the light's updates, after a change to only some, or when their updates differ), setPilot holds back a speed that may be faster for one of them (with different scenes, any but the slowest), until a change of its own with no part ticked is read back as sent, or every part is heard to agree. If one part refuses a change, only the last part's answer is reported to come back, so the refusal may not be said.")
            case .zonesByScene(let zones)?:
                note("This light is one part with \(zones) zones. As firmware 1.39 is reported to behave (untested here), every change colours them all alike, and only a custom scene laid along the light colours them apart.")
                if model.layout?.blends == false {
                    note("It doesn't blend colours, so a scene's gradient and gradientStatic do nothing on it.")
                }
            case .single?:
                EmptyView()
            }
        }
    }

    /// Where setPilot's own changes come from, which follow the parts ticked, and those that don't.
    #if os(macOS)
    private static let followers = "from the controls, scenes, presets, light shows, Shortcuts, links, AppleScript and the command line, and a widget's preset that opens setPilot to be asked about first; not the console's, nor those of widgets and Control Center that play straight away, which go to every part"
    #else
    private static let followers = "from the controls, scenes, presets, light shows, widgets, Control Center, Shortcuts, Siri, links and the watch; not the console's"
    #endif

    /// While the layout isn't known, with parts still ticked (`chosen`, a mask) from before.
    private func unread(_ chosen: Int) -> String {
        let failed = model.infoErrors["getModelConfig"] != nil
        let n = chosen.nonzeroBitCount
        let parts = n == 1 ? "the part" : "the \(n) parts"
        return failed
            ? "setPilot couldn't read how the light is laid out (getModelConfig), so its changes still go to \(parts) ticked before. Opening Device Info reads it again."
            : "setPilot is reading how the light is laid out; until then, its changes still go to \(parts) ticked before."
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Whether `part` (0 the first) is ticked.
    private func chosen(_ part: Int) -> Binding<Bool> {
        Binding(get: { (model.devicesOverride ?? 0) & (1 << part) != 0 }, set: { on in
            let mask = model.devicesOverride ?? 0
            let new = on ? mask | (1 << part) : mask & ~(1 << part)
            model.chooseParts(new == 0 ? nil : new)
        })
    }
}
