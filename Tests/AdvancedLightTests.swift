import XCTest

/// Advanced Light Options (AdvancedLight): a custom scene's advanced settings are sent only while
/// the option's on, so with it off every scene sends what it always has; and a scene whose
/// timing they make unknown is judged as one that may flash, wherever it's played (a custom
/// scene, an elm from the console or a light show, a speed for the one playing).
final class AdvancedLightTests: XCTestCase {
    /// Two steps that look different, each 5 s: never flashes as judged.
    private func slow() -> CustomScene {
        CustomScene(name: "Slow", steps: [
            CustomScene.Step(r: 255, g: 0, b: 0, hold: 3000, fade: 2000),
            CustomScene.Step(r: 0, g: 0, b: 255, hold: 3000, fade: 2000),
        ])
    }

    /// `base` (`slow`) with every advanced setting.
    private func advanced(_ base: CustomScene? = nil) -> CustomScene {
        var s = base ?? slow()
        s.modifier = 104
        s.gradient = 0
        s.direction = 1
        s.rand = 40
        s.support = 3
        s.steps[0].extra1 = 7
        s.steps[1].extra2 = 9
        return s
    }

    /// As sent: JSON, sorted, so two can be compared byte for byte.
    private func bytes(_ elm: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: elm, options: .sortedKeys)
    }

    /// An elm as it arrives from JSON (the console's, a light show cue's): numbers as NSNumber.
    private func parsed(_ elm: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: bytes(elm)) as? [String: Any])
    }

    private func step(red: Bool, extra1: Int = 0, extra2: Int = 0) -> [Int] {
        [0, red ? 255 : 0, 0, red ? 0 : 255, 0, 0, 0, 100, 3000, 2000, 0, extra1, extra2]
    }

    // MARK: What's sent

    func testOffSendsWhatItAlwaysHas() throws {
        // The bytes a scene has always sent.
        let expected: [String: Any] = ["modifier": 1, "support": 17, "steps": [
            [0, 255, 0, 0, 0, 0, 0, 100, 3000, 2000, 0, 0, 0],
            [0, 0, 0, 255, 0, 0, 0, 100, 3000, 2000, 0, 0, 0],
        ]]
        XCTAssertEqual(try bytes(slow().elm), try bytes(expected))
        XCTAssertEqual(try bytes(slow().played(advanced: false).elm), try bytes(expected))
        XCTAssertEqual(try bytes(slow().played(advanced: true).elm), try bytes(expected), "nothing set: the same on or off")
        // Every advanced setting, with the option off: none of them goes.
        let base = slow()
        XCTAssertEqual(try bytes(advanced(base).played(advanced: false).elm), try bytes(expected))
        XCTAssertEqual(advanced(base).played(advanced: false), base)
        XCTAssertFalse(advanced(base).played(advanced: false).usesAdvanced)
        XCTAssertTrue(advanced(base).usesAdvanced)
        // The timing and start step still go as they always have.
        var timed = advanced()
        timed.timing = .quick
        timed.startStep = 1
        let sent = timed.played(advanced: false).elm
        XCTAssertEqual(sent["modifier"] as? Int, 5)
        XCTAssertEqual(sent["initStep"] as? Int, 1)
        XCTAssertEqual(Set(sent.keys), ["modifier", "support", "steps", "initStep"])
    }

    func testOnSendsEachOnlyWhenSet() throws {
        let elm = advanced().played(advanced: true).elm
        XCTAssertEqual(elm["modifier"] as? Int, 104)
        XCTAssertEqual(elm["gradient"] as? Int, 0)
        XCTAssertEqual(elm["direction"] as? Int, 1)
        XCTAssertEqual(elm["rand"] as? Int, 40)
        XCTAssertEqual(elm["support"] as? Int, 3)
        let steps = try XCTUnwrap(elm["steps"] as? [[Int]])
        XCTAssertEqual(steps.map(\.count), [13, 13])
        XCTAssertEqual(Array(steps[0][11...12]), [7, 0])
        XCTAssertEqual(Array(steps[1][11...12]), [0, 9])
        // Only the ones set.
        var one = slow()
        one.rand = 0
        XCTAssertEqual(Set(one.played(advanced: true).elm.keys), ["modifier", "support", "steps", "rand"])
        // A step's numbers are kept to a byte as they go.
        var big = slow()
        big.steps[0].extra1 = 1000
        XCTAssertEqual(big.steps[0].elm[11], 255)
    }

    func testStoredFormatUnchangedAndKeptInRange() throws {
        // A scene with none set stores as it always has: no new keys.
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(slow())) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["id", "name", "steps", "startStep", "timing"])
        let step = try XCTUnwrap((plain["steps"] as? [[String: Any]])?.first)
        XCTAssertNil(step["extra1"])
        XCTAssertNil(step["extra2"])
        // Set, they round-trip.
        let all = advanced()
        XCTAssertEqual(try JSONDecoder().decode(CustomScene.self, from: JSONEncoder().encode(all)), all)
        // Read from outside (a file, a link), kept to what the bulb takes.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(all)) as? [String: Any])
        object["modifier"] = 500
        object["gradient"] = 7
        object["direction"] = -2
        object["rand"] = 1000
        object["support"] = Int.max
        var steps = try XCTUnwrap(object["steps"] as? [[String: Any]])
        steps[0]["extra1"] = -5
        object["steps"] = steps
        let read = try JSONDecoder().decode(CustomScene.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(read.modifier, 107)
        XCTAssertEqual(read.gradient, 1)
        XCTAssertEqual(read.direction, 0)
        XCTAssertEqual(read.rand, 255)
        XCTAssertEqual(read.support, 65_535)
        XCTAssertEqual(read.steps[0].extra1, 0)
    }

    // MARK: Judging a custom scene

    func testAdvancedSettingsThatCantBeJudgedMayFlash() {
        XCTAssertTrue(slow().canBeJudged)
        XCTAssertFalse(slow().flashes(atSpeed: 200))
        // Each that makes its timing unknown: taken to flash, at any speed.
        var cases: [CustomScene] = []
        var s = slow(); s.modifier = 104; cases.append(s)
        s = slow(); s.modifier = 0; cases.append(s)
        s = slow(); s.modifier = 6; cases.append(s)
        s = slow(); s.gradient = 0; cases.append(s)
        s = slow(); s.direction = 1; cases.append(s)
        s = slow(); s.rand = 1; cases.append(s)
        s = slow(); s.steps[1].extra1 = 1; cases.append(s)
        s = slow(); s.steps[0].extra2 = 255; cases.append(s)
        for scene in cases {
            XCTAssertFalse(scene.canBeJudged)
            XCTAssertTrue(scene.flashes(atSpeed: 10))
            XCTAssertTrue(Flashing.flashes(scene))
            // Unless they aren't sent: with the option off it plays, and is judged, as before.
            XCTAssertTrue(scene.played(advanced: false).canBeJudged)
            XCTAssertFalse(scene.played(advanced: false).flashes(atSpeed: 200))
        }
    }

    func testAdvancedSettingsThatLeaveTheTimingAsJudged() {
        // The bulb's defaults, the editor's own timings as a pattern mode, and the light types.
        var s = slow(); s.gradient = 1; s.direction = 0; s.rand = 0; s.support = 3
        s.steps[0].extra1 = 0; s.steps[1].extra2 = 0
        XCTAssertTrue(s.canBeJudged)
        XCTAssertFalse(s.flashes(atSpeed: 200))
        // Pattern mode 5 is the Quick timing: 900 ms, judged as that (not each step's own).
        var quick = slow(); quick.modifier = 5
        XCTAssertTrue(quick.canBeJudged)
        var fast = CustomScene(name: "Fast", steps: [CustomScene.Step(r: 255, hold: 50, fade: 50), CustomScene.Step(r: 0, b: 255, hold: 50, fade: 50)])
        XCTAssertTrue(fast.flashes)
        fast.modifier = 4 // Slow: 3 s each
        XCTAssertFalse(fast.flashes(atSpeed: 200))
        XCTAssertFalse(fast.ownTiming)
        fast.modifier = 1
        XCTAssertTrue(fast.flashes)
        XCTAssertTrue(fast.ownTiming)
    }

    // MARK: Judging an inline scene (the console's, a light show cue's)

    func testInlineScenesWithSettingsThatCantBeJudged() throws {
        let steps = [step(red: true), step(red: false)]
        func judged(_ extra: [String: Any], _ s: [[Int]]? = nil) throws -> (can: Bool, flashes: Bool) {
            var elm: [String: Any] = ["modifier": 1, "support": 17, "steps": s ?? steps]
            elm.merge(extra) { $1 }
            let p = try parsed(elm)
            return (Flashing.canJudge(elm: p), Flashing.flashes(elm: p, speed: 200))
        }
        // As the app sends it, and with the bulb's defaults: judged (and slow).
        let judgedAlike: [[String: Any]] = [[:], ["gradient": 1, "direction": 0, "rand": 0, "initStep": 1, "support": 3], ["gradient": true]]
        for extra in judgedAlike {
            let j = try judged(extra)
            XCTAssertTrue(j.can, "\(extra)")
            XCTAssertFalse(j.flashes, "\(extra)")
        }
        // A pattern mode, a setting other than the default, or a key setPilot doesn't know: may flash.
        let unjudged: [[String: Any]] = [["modifier": 104], ["modifier": 0], ["modifier": 4.5], ["modifier": "1"], ["gradient": 0],
                                         ["direction": 1], ["rand": 40], ["gradientStatic": 1], ["devices": 3]]
        for extra in unjudged {
            let j = try judged(extra)
            XCTAssertFalse(j.can, "\(extra)")
            XCTAssertTrue(j.flashes, "\(extra)")
        }
        // A step's last two numbers.
        XCTAssertFalse(try judged([:], [step(red: true, extra1: 1), step(red: false)]).can)
        XCTAssertFalse(try judged([:], [step(red: true), step(red: false, extra2: 200)]).can)
        XCTAssertTrue(try judged([:], [Array(step(red: true).prefix(11)), step(red: false)]).can, "shorter steps: nothing there")
    }

    func testTheAppsSceneIsJudgedAsItsElm() throws {
        // A custom scene and the elm it sends are judged alike, so the console, a light show or a
        // preset of it give the same answer as the editor.
        var scenes = [slow(), advanced()]
        var s = slow(); s.modifier = 4; scenes.append(s)
        s = slow(); s.gradient = 1; s.support = 5; scenes.append(s)
        s = slow(); s.steps[0].extra1 = 3; scenes.append(s)
        for scene in scenes {
            let elm = try parsed(scene.played(advanced: true).elm)
            XCTAssertEqual(Flashing.canJudge(elm: elm), scene.canBeJudged)
            XCTAssertEqual(Flashing.flashes(elm: elm, speed: 150), scene.flashes(atSpeed: 150))
        }
    }

    // MARK: A speed for the one playing

    func testFasterSpeedHeldForAPlayingSceneThatCantBeJudged() {
        var tracker = SceneTracker()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var scene = slow()
        scene.modifier = 104
        let end = start.addingTimeInterval(BulbTiming.replyWindow)
        tracker.changeStarted(previousAnswered: true, previousTries: 1, end: end, at: start)
        tracker.pilotSent(ticket: 1, scene: scene, end: end)
        tracker.pilotWentOut(at: start)
        tracker.pilotAnswered(ticket: 1, first: true, chosen: scene.id, at: start.addingTimeInterval(0.1))
        tracker.readBack(ticket: 1, asSent: true, at: start.addingTimeInterval(0.5))
        XCTAssertEqual(tracker.known, scene)
        // Faster: held where it is. Slower, or the same: goes.
        let (speed, held) = tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 100)
        XCTAssertEqual(held, .unjudged(scene))
        XCTAssertEqual(tracker.allowedSpeed(60, current: 100, sceneId: Scenes.inlineCustom).speed, 60)
        XCTAssertNil(tracker.allowedSpeed(100, current: 100, sceneId: Scenes.inlineCustom).held)
        // Started with its speed (asked about then, as one that may flash): goes.
        XCTAssertEqual(tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom, starting: scene, withScene: true).speed, 150)
        // The same scene sent without its advanced settings (the option off) is judged as before.
        let plain = scene.played(advanced: false)
        XCTAssertNil(tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom, starting: plain, withScene: true).held)
    }

    func testSpeedReasonAsAStatusLine() {
        let line = BulbReasons.statusLine(BulbReasons.unjudgedSpeed("Zones"))
        XCTAssertFalse(line.contains("."), line)
        XCTAssertTrue(BulbReasons.unjudgedSpeed("Zones", fromWatch: true).contains("on your iPhone"))
    }
}
