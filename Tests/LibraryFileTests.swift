import XCTest

/// Shared items (LibraryFile.shared) carry no bulb MAC: a preset's CCT scale goes in `scales`, and
/// joins the scales of the bulb chosen where it's added. Scales keyed by a bulb aren't taken from
/// a shared item. The library export keeps its MAC keys, and Import… reads them.
final class LibraryFileTests: XCTestCase {
    private let mac = "a8bb50aabbcc"
    private let otherMAC = "a8bb50ddeeff"

    private func scale(_ name: String = "Warm") -> CCTScale {
        CCTScale(name: name, points: [CCTScale.Point(kelvin: 2200, r: 40, w: 255),
                                      CCTScale.Point(kelvin: 6500, c: 255)])
    }

    private func encoded(_ file: LibraryFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(file)
    }

    private func top(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func readable(_ data: Data, verb: String = "add",
                          shared: Bool = false) throws -> LibraryFile {
        switch LibraryFile.check(data, verb: verb, shared: shared) {
        case .file(let file): return file
        case .problem(let why):
            XCTFail(why)
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func testSharedPresetCarriesItsScaleWithoutABulb() throws {
        let s = scale()
        let preset = Preset(name: "Evening", colour: .customCCT(scale: s.id, kelvin: 2700),
                            dimming: 60, favourite: true)
        let data = try encoded(.shared(preset: preset, scale: s))
        let json = try top(data)
        XCTAssertEqual(json["setPilotLibrary"] as? Int, 1)
        XCTAssertEqual((json["cctScales"] as? [String: Any])?.count, 0, "no bulb's key")
        XCTAssertEqual((json["scales"] as? [Any])?.count, 1)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains(mac))
        // Read back here: the scale, the preset without its favourite.
        let read = try readable(data, shared: true)
        XCTAssertEqual(read.scales, [s])
        XCTAssertTrue(read.cctScales.isEmpty)
        XCTAssertEqual(read.presets.count, 1)
        XCTAssertNil(read.presets.first?.favourite)
        XCTAssertEqual(read.allScales, [s])
        XCTAssertEqual(read.raw?.scales.count, 1)
    }

    func testSharedItemsWithoutAScaleCarryNone() throws {
        let scene = CustomScene.new(name: "Two")
        let files: [LibraryFile] = [
            .shared(scene: scene),
            .shared(preset: Preset(name: "Red", colour: .rgbcw(r: 255, g: 0, b: 0, c: 0, w: 0),
                                   dimming: 100)),
            .shared(preset: Preset(name: "Waves", colour: .custom(scene.id, speed: 120),
                                   dimming: 80), scene: scene),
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
            "setPilotLibrary": LibraryFile.newestFormat + 1, "presets": [Any](),
            "customScenes": [Any](), "cctScales": [String: Any](),
        ] as [String: Any])
        guard case .problem(let why) = LibraryFile.check(data, verb: "add") else {
            return XCTFail("taken")
        }
        XCTAssertTrue(why.contains("newer version"))
    }

    func testOnlyAScaleIsSomethingToAdd() throws {
        let file = LibraryFile(presets: [], customScenes: [], cctScales: [:], scales: [scale()])
        XCTAssertEqual(try readable(try encoded(file), shared: true).allScales.count, 1)
        let empty = LibraryFile(presets: [], customScenes: [], cctScales: [:], scales: [])
        guard case .problem = LibraryFile.check(try encoded(empty), verb: "add") else {
            return XCTFail("nothing to add, taken")
        }
    }

    func testScalesAreFiledUnderTheChosenBulb() throws {
        let s = scale(), mine = scale("Mine")
        // The file already has a scale for that bulb (not one setPilot makes, but
        // an import reads it).
        let file = LibraryFile(presets: [], customScenes: [], cctScales: [mac: [mine]], scales: [s])
        let read = try readable(try encoded(file))
        let filed = read.filingScales(under: mac.uppercased())
        XCTAssertNil(filed.scales)
        XCTAssertEqual(filed.cctScales[mac], [mine, s],
                       "under the lower-case MAC, after the bulb's own")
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

    func testSharedItemsLeaveOutScalesKeyedByABulb() throws {
        let s = scale()
        let preset = Preset(name: "Evening", colour: .customCCT(scale: s.id, kelvin: 2700),
                            dimming: 60)
        let keyed = LibraryFile(presets: [preset], customScenes: [], cctScales: [otherMAC: [s]])
        let read = try readable(try encoded(keyed), shared: true)
        XCTAssertTrue(read.cctScales.isEmpty)
        XCTAssertEqual(read.raw?.cctScales.isEmpty, true)
        XCTAssertNil(read.scales)
        XCTAssertEqual(read.presets, keyed.presets)
        // With nothing else in it, there's nothing to add.
        let only = LibraryFile(presets: [], customScenes: [], cctScales: [otherMAC: [s]])
        guard case .problem = LibraryFile.check(try encoded(only), verb: "add", shared: true) else {
            return XCTFail("taken")
        }
    }

    func testLibraryExportKeepsItsBulbKeys() throws {
        // The whole library, as Export writes it (Library.exportFile): scales by bulb, format 1.
        let a = scale("A"), b = scale("B")
        let export = LibraryFile(presets: [], customScenes: [],
                                 cctScales: [mac: [a], otherMAC: [b]])
        let json = try top(try encoded(export))
        XCTAssertEqual(json["setPilotLibrary"] as? Int, 1)
        XCTAssertNil(json["scales"])
        XCTAssertEqual(Set((json["cctScales"] as? [String: Any] ?? [:]).keys), [mac, otherMAC])
        XCTAssertEqual(try readable(try encoded(export), verb: "import").cctScales,
                       [mac: [a], otherMAC: [b]])
    }

    func testSummaryCounts() {
        XCTAssertEqual(LibraryFile.counted(presets: 1, scenes: 0, scales: 1),
                       "1 preset and 1 CCT scale")
        XCTAssertEqual(LibraryFile.counted(presets: 2, scenes: 3, scales: 0),
                       "2 presets and 3 custom scenes")
    }
}
