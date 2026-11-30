import XCTest

/// Advanced Light Options (AdvancedLight): a custom scene's raw values (any of elm's fields, any
/// of a step's 13 numbers) are sent only while the option's on, so with it off every scene sends
/// what it always has; the bulb's own rejections are said; and a scene with a raw value other
/// than what setPilot would send is judged as one that may flash, wherever it's played (a custom
/// scene, an elm from the console or a light show, a speed for the one playing).
final class AdvancedLightTests: XCTestCase {
    /// Two steps that look different, each 5 s: never flashes as judged.
    private func slow() -> CustomScene {
        CustomScene(name: "Slow", steps: [
            CustomScene.Step(r: 255, g: 0, b: 0, hold: 3000, fade: 2000),
            CustomScene.Step(r: 0, g: 0, b: 255, hold: 3000, fade: 2000),
        ])
    }

    /// `base` (`slow`) with a raw value for every field, and some of the steps' numbers.
    private func advanced(_ base: CustomScene? = nil) -> CustomScene {
        var s = base ?? slow()
        s[raw: .modifier] = 104
        s[raw: .gradient] = 0
        s[raw: .gradientStatic] = 1
        s[raw: .direction] = 1
        s[raw: .rand] = 40
        s[raw: .support] = 3
        s[raw: .initStep] = 1
        s.steps[0][raw: 11] = 7
        s.steps[1][raw: 12] = 9
        s.steps[1][raw: 8] = -20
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
        XCTAssertEqual(try bytes(slow().played(advanced: true).elm), try bytes(expected), "none set: the same on or off")
        // Every raw value, with the option off: none of them goes.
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

    func testOnSendsTheRawValues() throws {
        let elm = advanced().played(advanced: true).elm
        // In place of setPilot's own.
        XCTAssertEqual(elm["modifier"] as? Int, 104)
        XCTAssertEqual(elm["support"] as? Int, 3)
        XCTAssertEqual(elm["initStep"] as? Int, 1)
        // As well: the bools as true or false, the rest as numbers.
        XCTAssertEqual(elm["gradient"] as? Bool, false)
        XCTAssertEqual(elm["gradientStatic"] as? Bool, true)
        XCTAssertEqual(elm["direction"] as? Int, 1)
        XCTAssertEqual(elm["rand"] as? Int, 40)
        let json = String(decoding: try bytes(elm), as: UTF8.self)
        XCTAssertTrue(json.contains(#""gradient":false"#), json)
        XCTAssertTrue(json.contains(#""gradientStatic":true"#), json)
        // A step's numbers, each in its place, as typed (no limits of setPilot's own).
        let steps = try XCTUnwrap(elm["steps"] as? [[Int]])
        XCTAssertEqual(steps.map(\.count), [13, 13])
        XCTAssertEqual(steps[0], [0, 255, 0, 0, 0, 0, 0, 100, 3000, 2000, 0, 7, 0])
        XCTAssertEqual(steps[1], [0, 0, 0, 255, 0, 0, 0, 100, -20, 2000, 0, 0, 9])
        // Only those set; a raw initStep of 0 is sent (setPilot leaves 0 out).
        var one = slow()
        one[raw: .initStep] = 0
        XCTAssertEqual(Set(one.played(advanced: true).elm.keys), ["modifier", "support", "steps", "initStep"])
        // Any number but 0 is true.
        one[raw: .gradient] = 5
        XCTAssertEqual(one.elm["gradient"] as? Bool, true)
        // Unticked: gone, and none left is none at all.
        one[raw: .gradient] = nil
        one[raw: .initStep] = nil
        XCTAssertNil(one.raw)
        XCTAssertFalse(one.usesAdvanced)
        var s = slow()
        s.steps[0][raw: 3] = 9
        s.steps[0][raw: 3] = nil
        XCTAssertNil(s.steps[0].raw)
        s.steps[0][raw: 13] = 9 // not one of the 13
        XCTAssertNil(s.steps[0].raw)
    }

    func testStoredFormatUnchangedAndRawValuesKept() throws {
        // A scene with none set stores as it always has: no new keys.
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(slow())) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["id", "name", "steps", "startStep", "timing"])
        let step = try XCTUnwrap((plain["steps"] as? [[String: Any]])?.first)
        XCTAssertNil(step["raw"])
        // Set, they round-trip.
        let all = advanced()
        XCTAssertEqual(try JSONDecoder().decode(CustomScene.self, from: JSONEncoder().encode(all)), all)
        // Read from outside (a file, a link): values as they are, but only for fields elm has and
        // the step's 13 places.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(all)) as? [String: Any])
        object["raw"] = ["modifier": 500, "rand": -3, "devices": 3]
        var steps = try XCTUnwrap(object["steps"] as? [[String: Any]])
        steps[0]["raw"] = ["11": 1000, "13": 5]
        steps[1]["raw"] = ["13": 5]
        object["steps"] = steps
        let read = try JSONDecoder().decode(CustomScene.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(read.raw, ["modifier": 500, "rand": -3])
        XCTAssertEqual(read.steps[0].raw, [11: 1000])
        XCTAssertNil(read.steps[1].raw, "none left: none")
    }

    // MARK: What the bulb rejects

    func testOnlyWhatTheBulbRejectsIsSaid() {
        XCTAssertNil(ElmField.modifier.rejection(107, steps: 2))
        XCTAssertNil(ElmField.modifier.rejection(-1, steps: 2), "taken as a byte")
        XCTAssertNotNil(ElmField.modifier.rejection(108, steps: 2))
        XCTAssertNil(ElmField.direction.rejection(1, steps: 2))
        XCTAssertNil(ElmField.direction.rejection(-4, steps: 2))
        XCTAssertNotNil(ElmField.direction.rejection(2, steps: 2))
        XCTAssertNil(ElmField.initStep.rejection(0, steps: 2))
        XCTAssertNil(ElmField.initStep.rejection(1, steps: 2))
        XCTAssertNotNil(ElmField.initStep.rejection(2, steps: 2))
        XCTAssertNotNil(ElmField.initStep.rejection(-1, steps: 2))
        for field in [ElmField.gradient, .gradientStatic, .rand, .support] {
            for value in [Int.min, -1, 0, 1, 255, 256, 70_000, Int.max] {
                XCTAssertNil(field.rejection(value, steps: 2), "\(field) \(value)")
            }
        }
        XCTAssertNil(AdvancedLight.devicesRejection(1))
        XCTAssertNil(AdvancedLight.devicesRejection(255))
        XCTAssertNotNil(AdvancedLight.devicesRejection(0))
        XCTAssertNotNil(AdvancedLight.devicesRejection(256))
        XCTAssertNotNil(AdvancedLight.devicesRejection(-1))
    }

    // MARK: Judging a custom scene

    func testRawValuesOtherThanSetPilotsMayFlash() {
        XCTAssertTrue(slow().canBeJudged)
        XCTAssertFalse(slow().flashes(atSpeed: 200))
        // Any raw value other than setPilot's own: taken to flash, at any speed.
        var cases: [CustomScene] = []
        var s = slow(); s[raw: .modifier] = 104; cases.append(s)
        s = slow(); s[raw: .modifier] = 4; cases.append(s) // the Slow timing, but not this scene's
        s = slow(); s[raw: .modifier] = 0; cases.append(s)
        s = slow(); s[raw: .gradient] = 0; cases.append(s)
        s = slow(); s[raw: .gradientStatic] = 1; cases.append(s)
        s = slow(); s[raw: .direction] = 1; cases.append(s)
        s = slow(); s[raw: .rand] = 1; cases.append(s)
        s = slow(); s[raw: .support] = 3; cases.append(s)
        s = slow(); s[raw: .initStep] = 1; cases.append(s)
        s = slow(); s.steps[1][raw: 11] = 1; cases.append(s)
        s = slow(); s.steps[0][raw: 12] = 255; cases.append(s)
        s = slow(); s.steps[0][raw: 8] = 3001; cases.append(s) // even a longer hold
        s = slow(); s.steps[1][raw: 0] = 1; cases.append(s)
        for scene in cases {
            XCTAssertFalse(scene.canBeJudged)
            XCTAssertTrue(scene.flashes(atSpeed: 10))
            XCTAssertTrue(Flashing.flashes(scene))
            // Unless they aren't sent: with the option off it plays, and is judged, as before.
            XCTAssertTrue(scene.played(advanced: false).canBeJudged)
            XCTAssertFalse(scene.played(advanced: false).flashes(atSpeed: 200))
        }
    }

    func testRawValuesSetPilotWouldSendAnywayAreJudged() {
        // setPilot's own modifier, support and start step, the bulb's defaults for the fields it
        // leaves out (any number but 0 is gradient's true), and a step's own numbers.
        var s = slow()
        s.startStep = 1
        s[raw: .modifier] = 1
        s[raw: .support] = 17
        s[raw: .initStep] = 1
        s[raw: .gradient] = 5
        s[raw: .gradientStatic] = 0
        s[raw: .direction] = 0
        s[raw: .rand] = 0
        for place in 0..<CustomScene.Step.numbers { s.steps[0][raw: place] = s.steps[0].plainElm[place] }
        s.steps[1][raw: 11] = 0
        s.steps[1][raw: 12] = 0
        XCTAssertTrue(s.canBeJudged)
        XCTAssertFalse(s.flashes(atSpeed: 200))
        // And judged as the scene is: a fast one still flashes, and its timing still counts.
        var fast = CustomScene(name: "Fast", steps: [CustomScene.Step(r: 255, hold: 50, fade: 50), CustomScene.Step(r: 0, b: 255, hold: 50, fade: 50)])
        fast[raw: .modifier] = 1
        XCTAssertTrue(fast.canBeJudged)
        XCTAssertTrue(fast.flashes)
        XCTAssertTrue(fast.ownTiming)
        fast.timing = .slow // 3 s each: the raw 1 now differs
        XCTAssertFalse(fast.canBeJudged)
        fast[raw: .modifier] = 4
        XCTAssertTrue(fast.canBeJudged)
        XCTAssertFalse(fast.flashes(atSpeed: 200))
        XCTAssertFalse(fast.ownTiming)
        // A start step that's the same once kept to the steps, as setPilot sends it.
        var start = slow()
        start.startStep = 5
        start[raw: .initStep] = 1
        XCTAssertTrue(start.canBeJudged)
    }

    // MARK: Judging an inline scene (the console's, a light show cue's)

    func testInlineScenesJudgedOnlyAtTheBulbsDefaults() throws {
        let steps = [step(red: true), step(red: false)]
        func judged(_ extra: [String: Any], _ s: [[Int]]? = nil) throws -> (can: Bool, flashes: Bool) {
            var elm: [String: Any] = ["modifier": 1, "support": 17, "steps": s ?? steps]
            elm.merge(extra) { $1 }
            let p = try parsed(elm)
            return (Flashing.canJudge(elm: p), Flashing.flashes(elm: p, speed: 200))
        }
        // As the app sends it, and with each field at the bulb's default: judged (and slow).
        let judgedAlike: [[String: Any]] = [
            [:], ["gradient": 1, "gradientStatic": 0, "direction": 0, "rand": 0, "support": 17, "initStep": 0],
            ["gradient": true, "gradientStatic": false], ["modifier": 4], ["modifier": 5], ["initStep": 1],
        ]
        for extra in judgedAlike {
            let j = try judged(extra)
            XCTAssertTrue(j.can, "\(extra)")
            XCTAssertFalse(j.flashes, "\(extra)")
        }
        // Anything else, or a key elm doesn't have: may flash.
        let unjudged: [[String: Any]] = [
            ["modifier": 104], ["modifier": 0], ["modifier": 100], ["modifier": 4.5], ["modifier": "1"],
            ["gradient": 0], ["gradient": false], ["gradient": 2], ["gradientStatic": 1], ["gradientStatic": true],
            ["direction": 1], ["rand": 40], ["support": 3], ["support": 16],
            ["initStep": 2], ["initStep": -1], ["initStep": 0.5], ["devices": 3], ["other": 0],
        ]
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
        var s = slow(); s[raw: .support] = 3; scenes.append(s)
        s = slow(); s[raw: .gradient] = 1; s[raw: .support] = 17; s[raw: .direction] = 0; scenes.append(s)
        s = slow(); s[raw: .gradient] = 0; scenes.append(s)
        s = slow(); s[raw: .rand] = 9; scenes.append(s)
        s = slow(); s.steps[0][raw: 11] = 3; scenes.append(s)
        s = slow(); s.startStep = 1; scenes.append(s)
        s = slow(); s.startStep = 1; s[raw: .initStep] = 1; scenes.append(s)
        s = slow(); s.timing = .quick; s[raw: .modifier] = 5; scenes.append(s)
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
        scene[raw: .modifier] = 104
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
        // The same scene sent without its raw values (the option off) is judged as before.
        let plain = scene.played(advanced: false)
        XCTAssertNil(tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom, starting: plain, withScene: true).held)
    }

    func testSpeedReasonAsAStatusLine() {
        let line = BulbReasons.statusLine(BulbReasons.unjudgedSpeed("Zones"))
        XCTAssertFalse(line.contains("."), line)
        XCTAssertTrue(BulbReasons.unjudgedSpeed("Zones", fromWatch: true).contains("on your iPhone"))
    }
}
