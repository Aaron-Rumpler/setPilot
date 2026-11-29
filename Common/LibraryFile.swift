import Foundation

/// Presets, custom scenes and CCT scales as one JSON file, to move them between devices without
/// iCloud (which needs a paid account), or to share a preset or custom scene (SharedItem).
/// Here, not in Core, so the tests reach it.
struct LibraryFile: Codable, Sendable {
    /// Marks the file as setPilot's, and its format: 1, or `sharedScalesFormat` for a shared item
    /// with `scales`.
    var setPilotLibrary = 1
    var presets: [Preset]
    var customScenes: [CustomScene]
    /// Per bulb, keyed by lower-case MAC: the whole library (Export), where the key puts each
    /// scale back on its bulb. A shared item from a build before `scales` has its scale here too,
    /// under the sender's bulb (still read, so links already sent open).
    var cctScales: [String: [CCTScale]]
    /// A shared item's scales, with no bulb (no MAC leaves the device in a link or file): put
    /// with the scales of the bulb chosen where it's added (`filingScales(under:)`).
    var scales: [CCTScale]? = nil
    /// Each item as it was in the file read, by place: a newer build's fields are taken from it
    /// when it's merged (Library.takeExtras). Not written.
    var raw: Raw?

    struct Raw: Sendable {
        var presets: [Data] = []
        var customScenes: [Data] = []
        var cctScales: [String: [Data]] = [:]
        var scales: [Data] = []
    }

    private enum CodingKeys: String, CodingKey { case setPilotLibrary, presets, customScenes, cctScales, scales }

    /// The format of a shared item with `scales`: a build that knows only 1 would add its preset
    /// without the scale, so it's told the item is from a newer version instead. Everything else
    /// (the library export too) stays 1, which every build reads.
    static let sharedScalesFormat = 2
    /// The newest format this build reads.
    static let newestFormat = sharedScalesFormat

    /// A preset to share, with the custom scene or CCT scale it uses: no favourite (that's the
    /// sender's), and the scale with no bulb.
    static func shared(preset: Preset, scene: CustomScene? = nil, scale: CCTScale? = nil) -> LibraryFile {
        var p = preset
        p.favourite = nil // someone else's favourites are theirs
        let scales = scale.map { [$0] }
        return LibraryFile(setPilotLibrary: scales == nil ? 1 : sharedScalesFormat, presets: [p],
                           customScenes: scene.map { [$0] } ?? [], cctScales: [:], scales: scales)
    }

    /// A custom scene to share.
    static func shared(scene: CustomScene) -> LibraryFile {
        LibraryFile(presets: [], customScenes: [scene], cctScales: [:])
    }

    /// Every scale in the file: each bulb's, and a shared item's.
    var allScales: [CCTScale] { cctScales.values.flatMap { $0 } + (scales ?? []) }

    /// The file with a shared item's `scales` put with `mac`'s scales (the bulb chosen where it's
    /// added), each with its JSON as read, to be merged (and renumbered) as that bulb's. Without
    /// a bulb, they stay in `scales`, and aren't added.
    func filingScales(under mac: String?) -> LibraryFile {
        guard let mac, let shared = scales, !shared.isEmpty else { return self }
        var file = self
        let key = mac.lowercased()
        let list = file.cctScales[key] ?? []
        if var raw = file.raw {
            // By place, as the list is: each part made as long as its list first.
            func fitted(_ data: [Data], _ count: Int) -> [Data] {
                Array(data.prefix(count)) + Array(repeating: Data(), count: max(count - data.count, 0))
            }
            raw.cctScales[key] = fitted(raw.cctScales[key] ?? [], list.count) + fitted(raw.scales, shared.count)
            raw.scales = []
            file.raw = raw
        }
        file.cctScales[key] = list + shared
        file.scales = nil
        return file
    }

    /// A link shared by a build before `scales` (format 1) carries its scale under the sender's
    /// MAC, a bulb this device doesn't have: with one bulb's scales only, they're moved to
    /// `scales`, to be filed under the bulb chosen here as a newer link's are. Only for a link,
    /// which only sharing makes: an exported library is keyed by MAC on purpose, and an old shared
    /// file can't be told from an export of one preset and one scale, so files are left as they are.
    func unkeyingOldSharedScales() -> LibraryFile {
        guard setPilotLibrary == 1, scales == nil, cctScales.count == 1, let only = cctScales.first,
              !only.value.isEmpty else { return self }
        var file = self
        if var raw = file.raw {
            raw.scales = raw.cctScales[only.key] ?? []
            raw.cctScales[only.key] = nil
            file.raw = raw
        }
        file.scales = only.value
        file.cctScales = [:]
        return file
    }

    /// The file in `data`, with each item's JSON as it came (`raw`); nil if it won't decode.
    static func read(_ data: Data) -> LibraryFile? {
        guard var file = try? JSONDecoder().decode(LibraryFile.self, from: data) else { return nil }
        if let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            // In the order decoded, so each is found by its item's place.
            func items(_ value: Any?) -> [Data] {
                (value as? [Any] ?? []).map {
                    JSONSerialization.isValidJSONObject($0) ? (try? JSONSerialization.data(withJSONObject: $0)) ?? Data() : Data()
                }
            }
            var raw = Raw(presets: items(top["presets"]), customScenes: items(top["customScenes"]), scales: items(top["scales"]))
            for (mac, list) in top["cctScales"] as? [String: Any] ?? [:] { raw.cctScales[mac] = items(list) }
            file.raw = raw
        }
        return file
    }

    /// The format a file says it's in, read on its own: a newer file may not decode as this one.
    /// Any number (2.5 is newer too), but not true (an NSNumber as well, told apart by CF's type).
    static func format(of data: Data) -> Double? {
        guard let n = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["setPilotLibrary"] as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    /// A file opened to add, or imported in Settings (`verb`: "add" or "import"), or why it can't
    /// be (the two say it alike).
    enum Checked {
        case file(LibraryFile)
        case problem(String)
    }

    static func check(_ data: Data, verb: String) -> Checked {
        // A later format may mean something else by the same keys: don't guess. Read first, since
        // a newer file may not decode here at all.
        let format = LibraryFile.format(of: data)
        if let format, format > Double(newestFormat) {
            return .problem("That's from a newer version of setPilot. Update setPilot here to \(verb) it.")
        }
        guard let file = LibraryFile.read(data) else {
            // setPilot's, but not readable here: likely newer (a colour this version lacks, say).
            return .problem(format != nil
                ? "That couldn't be read: it may be from a newer version of setPilot. Update setPilot here to \(verb) it."
                : "That isn't a setPilot preset, scene or library.")
        }
        guard !file.presets.isEmpty || !file.customScenes.isEmpty || !file.allScales.isEmpty else {
            return .problem("There's nothing in that to \(verb).")
        }
        return .file(file)
    }

    /// "2 presets and 1 CCT scale": zero counts left out.
    static func counted(presets: Int, scenes: Int, scales: Int) -> String {
        func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
        let parts = [(presets, "preset"), (scenes, "custom scene"), (scales, "CCT scale")].filter { $0.0 > 0 }.map { count($0.0, $0.1) }
        guard let last = parts.last else { return "" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }
}
