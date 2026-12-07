import XCTest

/// Library items read from outside (a file, a link, iCloud, the watch) or from what's stored keep
/// their numbers in range (ItemLimits), so none can make the app trap or hang; and the stored
/// format is as it was.
final class ItemLimitsTests: XCTestCase {
    private func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    func testPresetFromALinkWithHugeNumbers() throws {
        let data = try json([
            "id": UUID().uuidString, "name": "Evening", "dimming": 5000,
            "colour": ["rgbcw": ["r": 0, "g": 0, "b": 0, "c": Int.max, "w": Int.max]],
        ] as [String: Any])
        let preset = try JSONDecoder().decode(Preset.self, from: data)
        XCTAssertEqual(preset.colour, .rgbcw(r: 0, g: 0, b: 0, c: 255, w: 255))
        XCTAssertEqual(preset.dimming, 100)
        XCTAssertNil(preset.favourite)
        XCTAssertNotNil(preset.colour.swatch)
        XCTAssertNotNil(preset.colour.colourName)
    }

    func testColoursKeptInRange() throws {
        func colour(_ object: [String: Any]) throws -> LightColour {
            try JSONDecoder().decode(LightColour.self, from: json(object))
        }
        let id = UUID()
        XCTAssertEqual(try colour(["rgbcw": ["r": -4, "g": 300, "b": 128, "c": Int.min, "w": 0]]),
                       .rgbcw(r: 0, g: 255, b: 128, c: 0, w: 0))
        XCTAssertEqual(try colour(["temp": ["_0": 0]]), .temp(500))
        XCTAssertEqual(try colour(["temp": ["_0": 2700]]), .temp(2700))
        XCTAssertEqual(try colour(["scene": ["id": 4, "speed": 1000]]), .scene(id: 4, speed: 200))
        XCTAssertEqual(try colour(["scene": ["id": 4]]), .scene(id: 4, speed: nil))
        XCTAssertEqual(try colour(["custom": ["_0": id.uuidString, "speed": -5] as [String: Any]]),
                       .custom(id, speed: 10))
        XCTAssertEqual(
            try colour(["customCCT": ["scale": id.uuidString, "kelvin": Int.max] as [String: Any]]),
            .customCCT(scale: id, kelvin: 20_000))
    }

    func testStoredFormatUnchanged() throws {
        let id = UUID()
        let colours: [LightColour] = [.rgbcw(r: 1, g: 2, b: 3, c: 4, w: 5), .temp(2700),
                                      .scene(id: 4, speed: 150),
                                      .scene(id: 4, speed: nil), .custom(id, speed: 90),
                                      .customCCT(scale: id, kelvin: 3000)]
        for c in colours {
            let preset = Preset(name: "P", colour: c, dimming: 40, favourite: true)
            XCTAssertEqual(try JSONDecoder().decode(Preset.self,
                                                    from: JSONEncoder().encode(preset)), preset)
        }
        // The keys synthesised coding has always used.
        let temp = try object(LightColour.temp(2700))
        XCTAssertEqual((temp["temp"] as? [String: Any])?["_0"] as? Int, 2700)
        let custom = try object(LightColour.custom(id, speed: 90))
        XCTAssertEqual((custom["custom"] as? [String: Any])?["_0"] as? String, id.uuidString)
        XCTAssertEqual((custom["custom"] as? [String: Any])?["speed"] as? Int, 90)
    }

    func testCustomSceneStepsKeptInRange() throws {
        var step = try object(CustomScene.Step())
        step["r"] = 1000
        step["temp"] = 0
        step["level"] = -3
        step["hold"] = Int.max
        step["fade"] = -1
        step["holdJitter"] = -500 // not one of the list's: none, as it's sent
        step["fadeJitter"] = 30
        step["jitterChance"] = 7
        let read = try JSONDecoder().decode(CustomScene.Step.self, from: json(step))
        XCTAssertEqual(read.r, 255)
        XCTAssertEqual(read.temp, 500)
        XCTAssertEqual(read.level, 0)
        XCTAssertEqual(read.hold, Int.max) // no upper limit
        XCTAssertEqual(read.fade, 0) // only a lower one
        XCTAssertEqual(read.holdJitter, 0)
        XCTAssertEqual(read.fadeJitter, 0)
        XCTAssertEqual(read.jitterChance, 100)
        // Jitter from the lists is kept.
        step["holdJitter"] = 75
        step["fadeJitter"] = 50
        step["jitterChance"] = 10
        let listed = try JSONDecoder().decode(CustomScene.Step.self, from: json(step))
        XCTAssertEqual([listed.holdJitter, listed.fadeJitter, listed.jitterChance], [75, 50, 10])
    }

    func testStepTimesHaveNoUpperLimit() throws {
        // As long as an Int holds: kept as read, sent as they are, and judged without trapping.
        var step = try object(CustomScene.Step())
        for long in [1_000_000, 86_400_000, Int.max] {
            step["hold"] = long
            step["fade"] = long
            let read = try JSONDecoder().decode(CustomScene.Step.self, from: json(step))
            XCTAssertEqual([read.hold, read.fade], [long, long])
            XCTAssertEqual(Array(read.elm[8...9]), [long, long])
            let scene = CustomScene(name: "Slow",
                                    steps: [read,
                                            CustomScene.Step(r: 0, b: 255, hold: long, fade: long)])
            XCTAssertFalse(scene.flashes)
            XCTAssertFalse(scene.flashes(atSpeed: 200))
            // As the bulb gets it, and a console or light show cue would carry it (NSNumbers).
            let sent =
                try XCTUnwrap(JSONSerialization.jsonObject(with: json(scene.elm)) as? [String: Any])
            XCTAssertFalse(Flashing.flashes(elm: sent, speed: 200))
            // Stored as it was.
            XCTAssertEqual(try JSONDecoder().decode(CustomScene.self,
                                                    from: JSONEncoder().encode(scene)), scene)
        }
        // Below 0 is 0, read or sent.
        step["hold"] = Int.min
        step["fade"] = -1
        let read = try JSONDecoder().decode(CustomScene.Step.self, from: json(step))
        XCTAssertEqual([read.hold, read.fade], [0, 0])
        XCTAssertEqual(Array(CustomScene.Step(hold: -5, fade: Int.min).elm[8...9]), [0, 0])
    }

    func testCustomSceneStartsOnOneOfItsSteps() throws {
        var scene = try object(CustomScene.new(name: "Two"))
        scene["startStep"] = Int.max
        XCTAssertEqual(try JSONDecoder().decode(CustomScene.self, from: json(scene)).startStep, 1)
        scene["startStep"] = -4
        XCTAssertEqual(try JSONDecoder().decode(CustomScene.self, from: json(scene)).startStep, 0)
    }

    func testScaleFromAFileWithHugeNumbers() throws {
        let points: [[String: Any]] = [
            ["id": UUID().uuidString, "kelvin": 1, "r": Int.max, "g": 0, "b": 0, "c": 0,
             "w": Int.min],
            ["id": UUID().uuidString, "kelvin": Int.max, "r": 0, "g": 0, "b": 0, "c": 255, "w": 0],
        ]
        let scale = try JSONDecoder().decode(CCTScale.self,
                                             from: json(["id": UUID().uuidString, "name": "Odd",
                                                         "points": points] as [String: Any]))
        XCTAssertEqual(scale.points.map(\.kelvin), [500, 20_000])
        XCTAssertEqual(scale.points[0].r, 255)
        XCTAssertEqual(scale.points[0].w, 0)
        XCTAssertEqual(scale.range, 500...20_000)
        XCTAssertEqual(scale.channels(at: 500), CCTScale.Channels(r: 255, g: 0, b: 0, c: 0, w: 0))
        XCTAssertNotNil(scale.kelvin(matching: CCTScale.Channels(r: 0, g: 0, b: 0, c: 255, w: 0),
                                     near: 2700))
    }

    func testScaleWithVeryManyPointsKeepsTheFirst() throws {
        let points: [[String: Any]] = (0..<1000).map {
            ["id": UUID().uuidString, "kelvin": 500 + $0 * 10, "r": 0, "g": 0, "b": 0, "c": 0,
             "w": 255]
        }
        let scale = try JSONDecoder().decode(CCTScale.self,
                                             from: json(["id": UUID().uuidString, "name": "Many",
                                                         "points": points] as [String: Any]))
        XCTAssertEqual(scale.points.count, ItemLimits.scalePoints)
        XCTAssertEqual(scale.points.first?.kelvin, 500)
        XCTAssertEqual(scale.points.last?.kelvin, 500 + (ItemLimits.scalePoints - 1) * 10)
        // A scale the editor makes (up to ItemLimits.scalePoints points) is kept whole.
        let full = CCTScale(name: "Mine", points: (0..<ItemLimits.scalePoints)
                                .map { CCTScale.Point(kelvin: 2000 + $0 * 50, w: 255) })
        XCTAssertEqual(try JSONDecoder().decode(CCTScale.self, from: JSONEncoder().encode(full)),
                       full)
    }

    func testKelvinMatchingOnAFullScale() throws {
        // As many points as the editor makes, unevenly spaced, some pairs at the same kelvin, in
        // no order: the kelvin found is the nearest whose channels(at:) are the ones asked for.
        let points = (0..<ItemLimits.scalePoints).map { i in
            CCTScale.Point(kelvin: 1000 + (i * 37 % 128) * 120 + (i % 3 == 0 ? 0 : 7),
                           r: i * 7 % 256, g: i % 2 == 0 ? 0 : 255, b: i * 13 % 256, c: i,
                           w: 255 - i)
        }
        let scale = CCTScale(name: "Full", points: points)
        let range = try XCTUnwrap(scale.range)
        // Every kelvin's channels, from the points in order (so each lookup
        // doesn't sort them again).
        let ordered = CCTScale(name: "Ordered", points: scale.sorted)
        let table = range.map { ordered.channels(at: $0) }
        func slow(_ ch: CCTScale.Channels, near: Int) -> Int? {
            var best: Int?
            for (n, k) in range.enumerated() where table[n] == ch {
                if best == nil || abs(k - near) < abs(best! - near) { best = k }
            }
            return best
        }
        for (k, near) in [(range.lowerBound, 5000), (range.upperBound, 2000), (4321, 4000),
                          (9000, 9000), (12_345, 20_000)] {
            let ch = try XCTUnwrap(scale.channels(at: k))
            let found = scale.kelvin(matching: ch, near: near)
            XCTAssertNotNil(found)
            XCTAssertEqual(found, slow(ch, near: near))
            XCTAssertEqual(found.flatMap { scale.channels(at: $0) }, ch)
        }
        XCTAssertNil(scale.kelvin(matching: CCTScale.Channels(r: 300, g: 0, b: 0, c: 0, w: 0),
                                  near: 3000))
    }

    func testScaleInMemoryWithHugeNumbersDoesntTrapOrHang() {
        // As made some other way than reading (as read, it'd be in range): worked with in range.
        let scale = CCTScale(name: "Odd", points: [
            CCTScale.Point(kelvin: Int.min, r: Int.max, g: Int.min, b: 0, c: 0, w: Int.max),
            CCTScale.Point(kelvin: Int.max, r: Int.min, g: Int.max, b: 0, c: Int.max, w: 0),
        ])
        XCTAssertEqual(scale.range, 500...20_000)
        XCTAssertNotNil(scale.channels(at: 5000))
        XCTAssertNotNil(scale.channels(at: Int.max))
        // Tries at most the 19 501 kelvin values of the range, and finds none here.
        XCTAssertNil(scale.kelvin(matching: CCTScale.Channels(r: 1, g: 2, b: 3, c: 4, w: 5),
                                  near: 2700))
        _ = scale.extendedDownwards()
        XCTAssertNotNil(LightColour.rgbcw(r: 0, g: 0, b: 0, c: Int.max, w: Int.max).swatch)
        XCTAssertEqual(LightColour.rgbcw(r: 0, g: 0, b: 0, c: Int.max, w: Int.max).colourName,
                       ColourNames.name(kelvin: 4600))
    }

    func testBulbDefaultWithOddRange() {
        let factor = [Int](repeating: 0, count: 10)
        // A huge low end (not from a real bulb) is refused, not multiplied.
        XCTAssertNil(CCTScale.bulbDefault(cctRange: [2200, 9_000_000_000_000_000, 6500, 6500],
                                          renderFactor: factor))
        XCTAssertNil(CCTScale.bulbDefault(cctRange: [2200, 6500, 2700, 6500], renderFactor: factor))
        XCTAssertNil(CCTScale.bulbDefault(cctRange: [2200, 2700, 2700, 6500], renderFactor: factor))
        XCTAssertNotNil(CCTScale.bulbDefault(cctRange: [2200, 2700, 6500, 6500],
                                             renderFactor: factor))
    }

    func testScaleInRangeUnchanged() throws {
        // A scale in range comes back as it was.
        let scale = CCTScale(name: "Mine", points: [CCTScale.Point(kelvin: 2200, r: 10, w: 255),
                                                    CCTScale.Point(kelvin: 6500, c: 255)])
        XCTAssertEqual(try JSONDecoder().decode(CCTScale.self, from: JSONEncoder().encode(scale)),
                       scale)
        XCTAssertEqual(scale.channels(at: 4350),
                       CCTScale.Channels(r: 5, g: 0, b: 0, c: 127, w: 128))
    }

    func testWatchValuesKeptInRange() throws {
        let values = LightValues(mode: .scene, r: 10, g: 20, b: 30, c: 0, w: 0, temp: 2700,
                                 customKelvin: 3000, sceneId: 300, speed: 150, dimming: 50)
        XCTAssertEqual(try JSONDecoder().decode(LightValues.self,
                                                from: JSONEncoder().encode(values)), values)
        var odd = try object(values)
        odd["speed"] = 1e300
        odd["r"] = -5
        odd["dimming"] = 250
        odd["temp"] = 1e19
        let read = try JSONDecoder().decode(LightValues.self, from: json(odd))
        XCTAssertEqual(read.speed, 200)
        XCTAssertEqual(read.r, 0)
        XCTAssertEqual(read.dimming, 100)
        XCTAssertEqual(read.temp, 20_000)
        XCTAssertEqual(read.g, 20)
    }
}
