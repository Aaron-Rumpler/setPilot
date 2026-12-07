import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A preset or custom scene to give to another device or person: as a small library file (AirDrop,
/// Messages, Files; it opens in setPilot) or as a setpilot://import link (Universal Clipboard,
/// a message). A preset brings the custom scene or CCT scale it uses with it; the scale goes
/// without its bulb's MAC (LibraryFile.scales), and joins the scales of the bulb chosen where
/// it's added.
struct SharedItem: Transferable {
    let file: LibraryFile
    let name: String
    /// The file as JSON (sorted keys), with the fields a newer build added to its items kept
    /// (Library.encoded): the device that takes it may be that build, or replace its own with it.
    let data: Data?

    @MainActor
    init(file: LibraryFile, name: String, from library: Library?) {
        self.file = file
        self.name = name
        if let library {
            data = library.encoded(file)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            data = try? encoder.encode(file)
        }
    }

    static let contentType = UTType(exportedAs: "nz.aaronrumpler.setpilot.item",
                                    conformingTo: .json)

    @MainActor
    static func preset(_ p: Preset, from library: Library) -> SharedItem {
        var scene: CustomScene?
        var scale: CCTScale?
        switch p.colour {
        case .custom(let id, _): scene = library.customScene(id)
        case .customCCT(let id, _): scale = library.scale(id)?.scale // not which bulb it's for
        default: break
        }
        return SharedItem(file: .shared(preset: p, scene: scene, scale: scale), name: p.name,
                          from: library)
    }

    /// With the library, the scene's newer-build fields go with it.
    @MainActor
    static func scene(_ s: CustomScene, from library: Library? = nil) -> SharedItem {
        SharedItem(file: .shared(scene: s), name: s.name, from: library)
    }

    /// The name, safe as a file's: no "/" or ":" (path characters), nor a dot or
    /// space at the start.
    var fileName: String {
        var safe =
            name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while let c = safe.first, c == "." || c.isWhitespace { safe.removeFirst() }
        while let c = safe.last, c.isWhitespace { safe.removeLast() }
        return safe.isEmpty ? "setPilot item" : safe
    }

    /// The item as a link: setpilot://import?item=<base64url of the file>.
    var link: URL? {
        guard let data else { return nil }
        let b64 = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "setpilot://import?item=\(b64)")
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: contentType) { item in
            guard let data = item.data else { throw CocoaError(.fileWriteUnknown) }
            // Pretty, as a file people may open.
            let json = try JSONSerialization.jsonObject(with: data)
            return try JSONSerialization.data(withJSONObject: json,
                                              options: [.prettyPrinted, .sortedKeys])
        }
        .suggestedFileName { "\($0.fileName).setpilot" }
        ProxyRepresentation { item in item.link ?? URL(string: "setpilot://")! }
    }
}

/// Items shared with this device (a link or a file opened in setPilot), waiting to be confirmed:
/// they're only added once you say so, since a web page can open links too.
@MainActor @Observable
final class IncomingItems {
    static let shared = IncomingItems()

    /// A file being asked about, with a token of its own, so a question closing clears only the
    /// file it asked about (not the next one, or one another window has just shown).
    struct Offer: Identifiable {
        let id = UUID()
        let file: LibraryFile
        /// From Import… in Settings, rather than shared with this device.
        var imported = false
    }

    var pending: Offer? {
        didSet {
            if pending != nil { showWindow() } else if oldValue != nil, !waiting.isEmpty {
                // closed: the next
                let next = waiting.removeFirst()
                DispatchQueue.main.async { // once this question's gone
                    MainActor.assumeIsolated {
                        // Another opened in the moment between: this one's still first.
                        if self.pending == nil {
                            self.pending = next
                        } else { self.waiting.insert(next, at: 0) }
                    }
                }
            }
        }
    }
    private var waiting: [Offer] = []
    /// Why something opened here couldn't be added.
    var problem: String? { didSet { if problem != nil { showWindow() } } }
    /// What an import from Settings added, once its question is answered: in an alert, as an
    /// import without clashes says it (Settings may be over the status line).
    var imported: String? { didSet { if imported != nil { showWindow() } } }

    /// The question is asked in the main window: opened for it on the Mac, where the app may be
    /// in the menu bar only.
    private func showWindow() {
        #if os(macOS)
        HandoffRouter.shared.open(.controls)
        #endif
    }

    /// From a setpilot://import link.
    func take(link url: URL) {
        guard let b64 = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(
                  where: { $0.name == "item" })?.value
        else { problem = "That link has nothing to add in it."; return }
        var s =
            b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s) else {
            problem = "That link is incomplete: it may have been cut short."
            return
        }
        take(data: data)
    }

    /// From a .setpilot file opened in setPilot (AirDrop, Files).
    func take(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            take(data: try Data(contentsOf: url))
        } catch {
            problem = "Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    /// A shared item: its scale, in `scales`, joins the chosen bulb's when it's added.
    private func take(data: Data) {
        switch LibraryFile.check(data, verb: "add", shared: true) {
        case .file(let file): offer(file)
        case .problem(let why): problem = why
        }
    }

    /// Asks about a file to add: now, or after the one still being asked about.
    func offer(_ file: LibraryFile, imported: Bool = false) {
        let offer = Offer(file: file, imported: imported)
        if pending != nil { waiting.append(offer) } else { pending = offer }
    }

    /// Done asking about `offer`: cleared only if it's still the one being asked about.
    func finish(_ offer: Offer) {
        if pending?.id == offer.id { pending = nil }
    }

    /// The items by name, or for more than a few (a whole library), how many of each.
    static func summary(of f: LibraryFile) -> String {
        let scales = f.allScales
        let names = f.presets.map(\.name) + f.customScenes.map(\.name) + scales.map(\.name)
        guard names.count > 4 else { return names.map { "“\($0)”" }.joined(separator: ", ") }
        return LibraryFile.counted(presets: f.presets.count, scenes: f.customScenes.count,
                                   scales: scales.count)
    }
}

extension View {
    /// Asks before adding items shared with this device.
    func incomingItemsPrompt(_ model: Model) -> some View {
        modifier(IncomingItemsPrompt(model: model))
    }
}

private struct IncomingItemsPrompt: ViewModifier {
    let model: Model
    /// The text kept while the alert closes (problem is cleared first).
    @State private var shownProblem = ""
    /// The same for an import's result.
    @State private var shownImported = ""
    /// The question as it was asked, kept while the alert closes (once added, every item would
    /// count as already here).
    @State private var shown: Kept?

    private struct Question {
        var clashes: Int
        var summary: String
    }

    private struct Kept {
        var id: UUID
        var question: Question
    }

    private func question(for offer: IncomingItems.Offer) -> Question {
        if let shown, shown.id == offer.id { return shown.question }
        return Question(clashes: model.library.clashes(offer.file, bulb: model.chosenMAC),
                        summary: IncomingItems.summary(of: offer.file))
    }

    func body(content: Content) -> some View {
        let incoming = IncomingItems.shared
        // presenting: the file is handed to the buttons, so it doesn't matter whether dismissing
        // clears the binding before or after their actions run; the setter clears only this file.
        let presented = incoming.pending
        let clashes = (presented.map { question(for: $0) } ?? shown?.question)?.clashes ?? 0
        content.alert(clashes > 0 ? "You already have some of these" : "Add to setPilot?",
                      isPresented: Binding(get: { incoming.pending != nil },
                                           set: { if !$0, let presented { close(presented) } }),
                      presenting: presented) { offer in
            if question(for: offer).clashes > 0 {
                Button("Replace Mine") { add(offer, .replace) }
                Button("Keep Both") { add(offer, .keepBoth) }
                Button("Add Only the New Ones") { add(offer, .skip) }
            } else {
                Button("Add") { add(offer, .replace) }
            }
            Button("Cancel", role: .cancel) { close(offer) }
        } message: { offer in
            let q = question(for: offer)
            if q.clashes > 0 {
                Text("\(q.summary): \(q.clashes == 1 ? "one is" : "\(q.clashes) are") already here. Replace yours with these, keep both (the new ones as copies), or add only the ones you don't have?")
            } else {
                Text("\(q.summary).")
            }
        }
        // An import's result: shown once no question is being asked.
        .onChange(of: incoming.imported) { _, text in if let text { shownImported = text } }
        .alert(incoming.imported ?? shownImported,
               isPresented: Binding(get: { incoming.imported != nil && incoming.pending == nil },
                                    set: { if !$0 { incoming.imported = nil } })) {
            Button("OK") { incoming.imported = nil }
        }
        .onChange(of: incoming.problem) { _, text in if let text { shownProblem = text } }
        .alert("Couldn't add it",
               isPresented: Binding(get: { incoming.problem != nil },
                                    set: { if !$0 { incoming.problem = nil } })) {
            Button("OK") { incoming.problem = nil }
        } message: {
            Text(incoming.problem ?? shownProblem)
        }
    }

    private func add(_ offer: IncomingItems.Offer, _ clash: Library.Clash) {
        keep(offer)
        let added = model.library.merge(offer.file, bulb: model.chosenMAC, clash: clash,
                                        verb: offer.imported ? "Imported" : "Added")
        if offer.imported {
            // Said as an import without clashes says it, in an alert (a sentence), once this
            // question's gone.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { IncomingItems.shared.imported = added + "." }
            }
        } else {
            model.say(added) // a status line: no full stop
        }
        IncomingItems.shared.finish(offer)
    }

    private func close(_ offer: IncomingItems.Offer) {
        keep(offer)
        IncomingItems.shared.finish(offer)
    }

    private func keep(_ offer: IncomingItems.Offer) {
        if shown?.id != offer.id { shown = Kept(id: offer.id, question: question(for: offer)) }
    }
}
