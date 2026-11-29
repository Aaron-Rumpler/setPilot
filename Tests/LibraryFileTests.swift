import XCTest

/// Shared items (LibraryFile.shared) carry no bulb MAC: a preset's CCT scale goes in `scales`, and
/// joins the scales of the bulb chosen where it's added. Links and files from before, with the
/// scale under the sender's MAC, still read: an old link's scale joins the chosen bulb's too, an
/// old file's stays under its key. The library export keeps its MAC keys.
final class LibraryFileTests: XCTestCase {
    private let mac = "a8bb50aabbcc"
    private let otherMAC = "a8bb50ddeeff"

    private func scale(_ name: String = "Warm") -> CCTScale {
        CCTScale(name: name, points: [CCTScale.Point(kelvin: 2200, r: 40, w: 255), CCTScale.Point(kelvin: 6500, c: 255)])
    }

    private func encoded(_ file: LibraryFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(file)
    }

    private func top(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func readable(_ data: Data, verb: String = "add") throws -> LibraryFile {
        switch LibraryFile.check(data, verb: verb) {
        case .file(let file): return file
        case .problem(let why):
            XCTFail(why)
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func testSharedPresetCarriesItsScaleWithoutABulb() throws {
        let s = scale()
        let preset = Preset(name: "Evening", colour: .customCCT(scale: s.id, kelvin: 2700), dimming: 60, favourite: true)
        let data = try encoded(.shared(preset: preset, scale: s))
        let json = try top(data)
        XCTAssertEqual(json["setPilotLibrary"] as? Int, LibraryFile.sharedScalesFormat)
        XCTAssertEqual((json["cctScales"] as? [String: Any])?.count, 0, "no bulb's key")
        XCTAssertEqual((json["scales"] as? [Any])?.count, 1)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains(mac))
        // Read back here: the scale, the preset without its favourite.
        let read = try readable(data)
        XCTAssertEqual(read.scales, [s])
        XCTAssertTrue(read.cctScales.isEmpty)
        XCTAssertEqual(read.presets.count, 1)
        XCTAssertNil(read.presets.first?.favourite)
        XCTAssertEqual(read.allScales, [s])
        XCTAssertEqual(read.raw?.scales.count, 1)
    }

    func testSharedItemsWithoutAScaleStayInTheFirstFormat() throws {
        let scene = CustomScene.new(name: "Two")
        let files: [LibraryFile] = [
            .shared(scene: scene),
            .shared(preset: Preset(name: "Red", colour: .rgbcw(r: 255, g: 0, b: 0, c: 0, w: 0), dimming: 100)),
            .shared(preset: Preset(name: "Waves", colour: .custom(scene.id, speed: 120), dimming: 80), scene: scene),
        ]
        for file in files {
            let json = try top(try encoded(file))
            XCTAssertEqual(json["setPilotLibrary"] as? Int, 1)
            XCTAssertNil(json["scales"])
            XCTAssertEqual((json["cctScales"] as? [String: Any])?.count, 0)
        }
    }

    func testNewerFormatsAreRefused() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "setPilotLibrary": LibraryFile.newestFormat + 1, "presets": [Any](), "customScenes": [Any](), "cctScales": [String: Any](),
        ] as [String: Any])
        guard case .problem(let why) = LibraryFile.check(data, verb: "add") else { return XCTFail("taken") }
        XCTAssertTrue(why.contains("newer version"))
    }

    func testOnlyAScaleIsSomethingToAdd() throws {
        let file = LibraryFile(setPilotLibrary: LibraryFile.sharedScalesFormat, presets: [], customScenes: [], cctScales: [:], scales: [scale()])
        XCTAssertEqual(try readable(try encoded(file)).allScales.count, 1)
        let empty = LibraryFile(setPilotLibrary: LibraryFile.sharedScalesFormat, presets: [], customScenes: [], cctScales: [:], scales: [])
        guard case .problem = LibraryFile.check(try encoded(empty), verb: "add") else { return XCTFail("nothing to add, taken") }
    }

    func testScalesAreFiledUnderTheChosenBulb() throws {
        let s = scale(), mine = scale("Mine")
        // The file already has a scale for that bulb (not one setPilot shares, but read alike).
        let file = LibraryFile(setPilotLibrary: LibraryFile.sharedScalesFormat, presets: [], customScenes: [],
                               cctScales: [mac: [mine]], scales: [s])
        let read = try readable(try encoded(file))
        let filed = read.filingScales(under: mac.uppercased())
        XCTAssertNil(filed.scales)
        XCTAssertEqual(filed.cctScales[mac], [mine, s], "under the lower-case MAC, after the bulb's own")
        // Each scale's JSON, by place, for the fields a newer build added.
        let raw = try XCTUnwrap(filed.raw?.cctScales[mac])
        XCTAssertEqual(raw.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(CCTScale.self, from: raw[1]), s)
        XCTAssertEqual(filed.raw?.scales, [])
        XCTAssertEqual(filed.allScales.count, 2)
        // With no bulb chosen, they stay apart (and aren't added).
        let unfiled = read.filingScales(under: nil)
        XCTAssertEqual(unfiled.scales, [s])
        XCTAssertEqual(unfiled.cctScales, [mac: [mine]])
    }

    func testOldSharedLinksWithTheSendersMACStillRead() throws {
        // As shared before: the scale under the sender's bulb, in format 1.
        let s = scale()
        let preset = Preset(name: "Evening", colour: .customCCT(scale: s.id, kelvin: 2700), dimming: 60)
        let old = LibraryFile(presets: [preset], customScenes: [], cctScales: [otherMAC: [s]])
        let read = try readable(try encoded(old))
        XCTAssertEqual(read.setPilotLibrary, 1)
        XCTAssertEqual(read.cctScales, [otherMAC: [s]])
        XCTAssertNil(read.scales)
        // Filing has nothing to move: the scale stays under its key, as an old file's does.
        let filed = read.filingScales(under: mac)
        XCTAssertEqual(filed.cctScales, [otherMAC: [s]])
        XCTAssertNil(filed.cctScales[mac])
    }

    func testOldSharedLinksScaleIsFiledUnderTheChosenBulb() throws {
        // A link from before `scales`: format 1, the scale under the sender's bulb.
        let s = scale()
        let preset = Preset(name: "Evening", colour: .customCCT(scale: s.id, kelvin: 2700), dimming: 60)
        let old = LibraryFile(presets: [preset], customScenes: [], cctScales: [otherMAC: [s]])
        let taken = try readable(try encoded(old)).unkeyingOldSharedScales()
        XCTAssertEqual(taken.scales, [s])
        XCTAssertTrue(taken.cctScales.isEmpty)
        XCTAssertEqual(taken.raw?.scales.count, 1)
        XCTAssertNil(taken.raw?.cctScales[otherMAC])
        XCTAssertEqual(taken.presets, old.presets)
        // Then filed as a new link's: under the chosen bulb, with its JSON by place.
        let filed = taken.filingScales(under: mac)
        XCTAssertEqual(filed.cctScales, [mac: [s]])
        let raw = try XCTUnwrap(filed.raw?.cctScales[mac])
        XCTAssertEqual(try JSONDecoder().decode(CCTScale.self, from: raw[0]), s)
    }

    func testOnlyOldSingleBulbLinksAreUnkeyed() throws {
        let a = scale("A"), b = scale("B")
        // Two bulbs' scales: an export's shape, not a shared item's.
        let two = try readable(try encoded(LibraryFile(presets: [], customScenes: [], cctScales: [mac: [a], otherMAC: [b]])))
        XCTAssertEqual(two.unkeyingOldSharedScales().cctScales, [mac: [a], otherMAC: [b]])
        XCTAssertNil(two.unkeyingOldSharedScales().scales)
        // Format 2 is left as it is, keys and `scales` alike.
        let new = LibraryFile(setPilotLibrary: LibraryFile.sharedScalesFormat, presets: [], customScenes: [],
                              cctScales: [mac: [a]], scales: [b])
        let readNew = try readable(try encoded(new)).unkeyingOldSharedScales()
        XCTAssertEqual(readNew.cctScales, [mac: [a]])
        XCTAssertEqual(readNew.scales, [b])
        // No scales, or an empty list: nothing to move.
        let none = LibraryFile(presets: [Preset(name: "Red", colour: .rgbcw(r: 255, g: 0, b: 0, c: 0, w: 0), dimming: 100)],
                               customScenes: [], cctScales: [mac: []])
        let readNone = try readable(try encoded(none)).unkeyingOldSharedScales()
        XCTAssertEqual(readNone.cctScales, [mac: []])
        XCTAssertNil(readNone.scales)
    }

    func testLibraryExportKeepsItsBulbKeys() throws {
        // The whole library, as Export writes it (Library.exportFile): scales by bulb, format 1.
        let a = scale("A"), b = scale("B")
        let export = LibraryFile(presets: [], customScenes: [], cctScales: [mac: [a], otherMAC: [b]])
        let json = try top(try encoded(export))
        XCTAssertEqual(json["setPilotLibrary"] as? Int, 1)
        XCTAssertNil(json["scales"])
        XCTAssertEqual(Set((json["cctScales"] as? [String: Any] ?? [:]).keys), [mac, otherMAC])
        XCTAssertEqual(try readable(try encoded(export), verb: "import").cctScales, [mac: [a], otherMAC: [b]])
    }

    func testSummaryCounts() {
        XCTAssertEqual(LibraryFile.counted(presets: 1, scenes: 0, scales: 1), "1 preset and 1 CCT scale")
        XCTAssertEqual(LibraryFile.counted(presets: 2, scenes: 3, scales: 0), "2 presets and 3 custom scenes")
    }
}
