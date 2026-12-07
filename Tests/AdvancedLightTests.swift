import XCTest

/// Advanced Light Options (AdvancedLight): a custom scene's raw values (any of elm's fields, any
/// of a step's 13 numbers) are sent only while the option's on, so with it off every scene sends
/// what it always has; the bulb's own rejections are said; and a scene with a raw value other
/// than what setPilot would send is judged as one that may flash, wherever it's played (a custom
/// scene, an elm from the console or a light show, a speed for the one playing), unless its
/// modifier is expected to be fast at the speed it plays, when it flashes. A faster speed for one
/// playing is held back either way. A light's layout (its parts and zones) is read
/// from getModelConfig, and the controls follow one part: the lowest chosen.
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
        XCTAssertEqual(try bytes(slow().played(advanced: true).elm), try bytes(expected),
                       "none set: the same on or off")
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
        XCTAssertEqual(Set(one.played(advanced: true).elm.keys),
                       ["modifier", "support", "steps", "initStep"])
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
        let plain = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(slow())) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["id", "name", "steps", "startStep", "timing"])
        let step = try XCTUnwrap((plain["steps"] as? [[String: Any]])?.first)
        XCTAssertNil(step["raw"])
        // Set, they round-trip.
        let all = advanced()
        XCTAssertEqual(try JSONDecoder().decode(CustomScene.self, from: JSONEncoder().encode(all)),
                       all)
        // Read from outside (a file, a link): values as they are, but only for fields elm has and
        // the step's 13 places.
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(all)) as? [String: Any])
        object["raw"] = ["modifier": 500, "rand": -3, "devices": 3]
        var steps = try XCTUnwrap(object["steps"] as? [[String: Any]])
        steps[0]["raw"] = ["11": 1000, "13": 5]
        steps[1]["raw"] = ["13": 5]
        object["steps"] = steps
        let read = try JSONDecoder().decode(CustomScene.self,
                                            from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(read.raw, ["modifier": 500, "rand": -3])
        XCTAssertEqual(read.steps[0].raw, [11: 1000])
        XCTAssertNil(read.steps[1].raw, "none left: none")
    }

    // MARK: What the bulb rejects

    func testOnlyWhatTheBulbRejectsIsSaid() {
        XCTAssertNil(ElmField.modifier.rejection(107, steps: 2))
        XCTAssertNil(ElmField.modifier.rejection(-1, steps: 2), "not rejected")
        XCTAssertNotNil(ElmField.modifier.rejection(108, steps: 2))
        XCTAssertNil(ElmField.direction.rejection(1, steps: 2))
        XCTAssertNil(ElmField.direction.rejection(-4, steps: 2))
        XCTAssertNotNil(ElmField.direction.rejection(2, steps: 2))
        XCTAssertNil(ElmField.initStep.rejection(0, steps: 2))
        XCTAssertNil(ElmField.initStep.rejection(1, steps: 2))
        XCTAssertNotNil(ElmField.initStep.rejection(2, steps: 2))
        XCTAssertNotNil(ElmField.initStep.rejection(-1, steps: 2))
        for field in [ElmField.gradient, .gradientStatic, .rand] {
            for value in [Int.min, -1, 0, 1, 255, 256, 70_000, Int.max] {
                XCTAssertNil(field.rejection(value, steps: 2), "\(field) \(value)")
            }
        }
        // support: not rejected, but a colour light doesn't play a scene without its bit (1).
        for value in [-1, 1, 3, 17, 255, Int.max] {
            XCTAssertNil(ElmField.support.rejection(value, steps: 2), "\(value)")
        }
        for value in [Int.min, 0, 2, 16, 256, 70_000] {
            XCTAssertNotNil(ElmField.support.rejection(value, steps: 2), "\(value)")
        }
        XCTAssertNil(ElmField.support.rejection(CustomScene.defaultSupport, steps: 2),
                     "setPilot's own")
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
        s = slow(); s[raw: .initStep] = 2; cases.append(s) // a step it hasn't got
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
        for place in 0..<CustomScene.Step.numbers {
            s.steps[0][raw: place] = s.steps[0].plainElm[place]
        }
        s.steps[1][raw: 11] = 0
        s.steps[1][raw: 12] = 0
        XCTAssertTrue(s.canBeJudged)
        XCTAssertFalse(s.flashes(atSpeed: 200))
        // And judged as the scene is: a fast one still flashes, and its timing still counts.
        var fast = CustomScene(name: "Fast",
                               steps: [CustomScene.Step(r: 255, hold: 50, fade: 50),
                                       CustomScene.Step(r: 0, b: 255, hold: 50, fade: 50)])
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
        // Or another of its steps: where it starts doesn't change how fast it goes (as for an
        // inline scene's initStep). One it hasn't got: can't be judged.
        start = slow()
        start[raw: .initStep] = 1
        XCTAssertTrue(start.canBeJudged)
        start[raw: .initStep] = -1
        XCTAssertFalse(start.canBeJudged)
    }

    // MARK: Judging an inline scene (the console's, a light show cue's)

    func testInlineScenesJudgedOnlyAtTheBulbsDefaults() throws {
        let steps = [step(red: true), step(red: false)]
        func judged(_ extra: [String: Any],
                    _ s: [[Int]]? = nil) throws -> (can: Bool, flashes: Bool) {
            var elm: [String: Any] = ["modifier": 1, "support": 17, "steps": s ?? steps]
            elm.merge(extra) { $1 }
            let p = try parsed(elm)
            return (Flashing.canJudge(elm: p), Flashing.flashes(elm: p, speed: 200))
        }
        // As the app sends it, and with each field at the bulb's default: judged (and slow).
        let judgedAlike: [[String: Any]] = [
            [:], ["gradient": 1, "gradientStatic": 0, "direction": 0, "rand": 0, "support": 17,
                  "initStep": 0],
            ["gradient": true, "gradientStatic": false], ["modifier": 4], ["modifier": 5],
            ["initStep": 1],
        ]
        for extra in judgedAlike {
            let j = try judged(extra)
            XCTAssertTrue(j.can, "\(extra)")
            XCTAssertFalse(j.flashes, "\(extra)")
        }
        // Anything else, or a key elm doesn't have: may flash.
        let unjudged: [[String: Any]] = [
            ["modifier": 104], ["modifier": 0], ["modifier": 100], ["modifier": 4.5],
            ["modifier": "1"],
            ["gradient": 0], ["gradient": false], ["gradient": 2], ["gradientStatic": 1],
            ["gradientStatic": true],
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
        XCTAssertTrue(try judged([:], [Array(step(red: true).prefix(11)), step(red: false)]).can,
                      "shorter steps: nothing there")
    }

    func testTheAppsSceneIsJudgedAsItsElm() throws {
        // A custom scene and the elm it sends are judged alike, so the console, a light show or a
        // preset of it give the same answer as the editor.
        var scenes = [slow(), advanced()]
        var s = slow(); s[raw: .support] = 3; scenes.append(s)
        s = slow(); s[raw: .gradient] = 1; s[raw: .support] = 17; s[raw: .direction] = 0
        scenes.append(s)
        s = slow(); s[raw: .gradient] = 0; scenes.append(s)
        s = slow(); s[raw: .rand] = 9; scenes.append(s)
        s = slow(); s.steps[0][raw: 11] = 3; scenes.append(s)
        s = slow(); s.startStep = 1; scenes.append(s)
        s = slow(); s.startStep = 1; s[raw: .initStep] = 1; scenes.append(s)
        s = slow(); s[raw: .initStep] = 1; scenes.append(s)
        s = slow(); s[raw: .initStep] = 2; scenes.append(s)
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
        scene[raw: .modifier] = 0 // a fixed layout on a multi-zone light: not yet known to be calm
        let end = start.addingTimeInterval(BulbTiming.replyWindow)
        tracker.changeStarted(previousAnswered: true, previousTries: 1, end: end, at: start)
        tracker.pilotSent(ticket: 1, scene: scene, end: end)
        tracker.pilotWentOut(at: start)
        tracker.pilotAnswered(ticket: 1, first: true, chosen: scene.id,
                              at: start.addingTimeInterval(0.1))
        tracker.readBack(ticket: 1, asSent: true, at: start.addingTimeInterval(0.5))
        XCTAssertEqual(tracker.known, scene)
        // Faster: held where it is. Slower, or the same: goes.
        let (speed, held) = tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 100)
        XCTAssertEqual(held, .unjudged(scene))
        XCTAssertEqual(tracker.allowedSpeed(60, current: 100, sceneId: Scenes.inlineCustom).speed,
                       60)
        XCTAssertNil(tracker.allowedSpeed(100, current: 100, sceneId: Scenes.inlineCustom).held)
        // Started with its speed (asked about then, as one that may flash): goes.
        XCTAssertEqual(tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom,
                                            starting: scene, withScene: true).speed, 150)
        // The same scene sent without its raw values (the option off) is judged as before.
        let plain = scene.played(advanced: false)
        XCTAssertNil(tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom,
                                          starting: plain, withScene: true).held)
    }

    // MARK: Modifiers known to be fast

    func testKnownFastModifiersFlash() throws {
        // Fast above its speed, and not at or below it: 101 over 43, 102 over 134, 104 over 15,
        // 106 over 89, 107 over 44 (3 times a second or more on 8 zones). Others aren't known
        // fast (0 and 100 included).
        let thresholds = [(101, 43), (102, 134), (104, 15), (106, 89), (107, 44)]
        XCTAssertEqual(Set(Flashing.fastAbove.keys), Set(thresholds.map(\.0)))
        for (m, calm) in thresholds {
            XCTAssertEqual(Flashing.fastAbove[m], calm, "\(m)")
            for speed in ItemLimits.speed {
                XCTAssertEqual(Flashing.knownFast(modifier: m, speed: speed), speed > calm,
                               "\(m) \(speed)")
            }
            XCTAssertTrue(Flashing.knownFast(modifier: m, speed: 200), "\(m)")
            XCTAssertFalse(Flashing.knownFast(modifier: m, speed: 10), "\(m)")
        }
        for m in [0, 1, 4, 5, 100, 103, 105, 108] {
            XCTAssertFalse(Flashing.knownFast(modifier: m, speed: 200), "\(m)")
        }
        XCTAssertEqual(
            Flashing.fastSpeeds,
            "101 at a speed over 43, 102 over 134, 104 over 15, 106 over 89 and 107 over 44")

        // A custom scene with one of them, sent: judged, and flashes, over its speed, whatever its
        // steps (slow here) and its other raw values, so it's said as "flashes", not "may". At or
        // under it, it may flash: asked about at any speed, as one or the other.
        for (m, calm) in thresholds {
            var s = slow()
            s[raw: .modifier] = m
            s[raw: .rand] = 9
            XCTAssertFalse(s.canBeJudged, "not from its steps")
            XCTAssertTrue(s.judged(atSpeed: calm + 1))
            XCTAssertFalse(s.judged(atSpeed: calm), "may flash")
            for speed in ItemLimits.speed {
                XCTAssertTrue(s.flashes(atSpeed: speed), "\(m) \(speed)")
            }
            XCTAssertTrue(s.flashes)
            // Not sent with the option off: as before.
            XCTAssertFalse(s.played(advanced: false).flashes(atSpeed: 200))
        }
        var fixed = slow()
        fixed[raw: .modifier] = 100
        XCTAssertFalse(fixed.judged(atSpeed: 100),
                       "a fixed layout, not yet confirmed calm: may flash")
        XCTAssertTrue(fixed.flashes(atSpeed: 100))
        var scroll = slow()
        scroll[raw: .modifier] = 101

        // An inline elm the same way, as a whole number only.
        func elm(_ modifier: Any) throws -> [String: Any] {
            try parsed(["modifier": modifier, "support": 17,
                        "steps": [step(red: true), step(red: false)]])
        }
        for m in [104, 106, 107] {
            XCTAssertTrue(Flashing.judged(elm: try elm(m), speed: 100))
            XCTAssertFalse(Flashing.judged(elm: try elm(m), speed: 10))
            for speed in [10, 100] {
                XCTAssertTrue(Flashing.flashes(elm: try elm(m), speed: speed))
            }
            XCTAssertFalse(Flashing.canJudge(elm: try elm(m)))
        }
        XCTAssertFalse(Flashing.judged(elm: try elm(101), speed: 40))
        XCTAssertTrue(Flashing.judged(elm: try elm(101), speed: 200))
        XCTAssertFalse(Flashing.judged(elm: try elm(104.5), speed: 200))
        XCTAssertFalse(Flashing.judged(elm: try elm("104"), speed: 200))
        XCTAssertFalse(Flashing.judged(elm: try elm(100), speed: 200))
        XCTAssertTrue(Flashing.judged(elm: try elm(1), speed: 200), "judged from its steps")
        // The app's scene and its elm alike.
        for scene in [slow(), scroll, fixed, advanced()] {
            let e = try parsed(scene.played(advanced: true).elm)
            for speed in [10, 30, 100] {
                XCTAssertEqual(Flashing.judged(elm: e, speed: speed), scene.judged(atSpeed: speed))
                XCTAssertEqual(Flashing.flashes(elm: e, speed: speed),
                               scene.flashes(atSpeed: speed))
            }
        }
    }

    func testFasterSpeedForAPlayingKnownFastSceneIsHeld() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func scene(_ modifier: Int) -> CustomScene {
            var s = slow()
            s[raw: .modifier] = modifier
            return s
        }
        // Never faster unasked than on main, where any raw modifier can't be judged: held where it
        // is, said as flashing where it's known to at the new speed, else as one that may.
        let centre = scene(106)
        var tracker = knowing(centre, at: start)
        XCTAssertEqual(tracker.known, centre)
        var (speed, held) = tracker.allowedSpeed(200, current: 50, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 50)
        XCTAssertEqual(held, .flashes(centre))
        // Flashing at both (about 3.3 and 6.7 a second): still held.
        (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 100)
        XCTAssertEqual(held, .flashes(centre))
        // Under its speed at both: may flash.
        XCTAssertEqual(tracker.allowedSpeed(80, current: 50, sceneId: Scenes.inlineCustom).held,
                       .unjudged(centre))
        XCTAssertTrue(centre.fasterNeedsAsking(from: 50, to: 200))
        XCTAssertTrue(centre.fasterNeedsAsking(from: 100, to: 200))
        XCTAssertFalse(centre.fasterNeedsAsking(from: 100, to: 50), "slower goes")

        let scroll = scene(101)
        tracker = knowing(scroll, at: start)
        (speed, held) = tracker.allowedSpeed(100, current: 30, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 30)
        XCTAssertEqual(held, .flashes(scroll))
        XCTAssertEqual(tracker.allowedSpeed(40, current: 30, sceneId: Scenes.inlineCustom).held,
                       .unjudged(scroll))
        XCTAssertTrue(scroll.fasterNeedsAsking(from: 30, to: 100))
        XCTAssertEqual(tracker.allowedSpeed(20, current: 60, sceneId: Scenes.inlineCustom).speed,
                       20)

        let comets = scene(104)
        tracker = knowing(comets, at: start)
        for current in [10.0, 15, 16, 100, 199] {
            XCTAssertEqual(
                tracker.allowedSpeed(current + 1, current: current, sceneId: Scenes.inlineCustom)
                    .speed, current, "\(current)")
            XCTAssertTrue(comets.fasterNeedsAsking(from: current, to: current + 1))
        }
        XCTAssertNil(tracker.allowedSpeed(100, current: 100, sceneId: Scenes.inlineCustom).held)
        // Started with its speed, it's asked about where it's started: goes.
        XCTAssertNil(tracker.allowedSpeed(200, current: 50, sceneId: Scenes.inlineCustom,
                                          starting: centre, withScene: true).held)

        // A scene judged from its steps, as before: faster goes once it flashes already, and is
        // held at the fastest it doesn't otherwise.
        var quick = slow()
        // 400 ms: 2.5 a second at 100
        quick.steps = quick.steps.map { var s = $0; s.hold = 200; s.fade = 200; return s }
        XCTAssertTrue(quick.canBeJudged)
        tracker = knowing(quick, at: start)
        (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(held, .flashes(quick))
        XCTAssertEqual(speed, 120)
        XCTAssertNil(tracker.allowedSpeed(200, current: 150, sceneId: Scenes.inlineCustom).held)
    }

    // MARK: Parts and zones

    func testLayoutFromModelConfig() throws {
        // As the reply arrives: numbers (and true) as NSNumber.
        func read(_ config: [String: Any]) throws -> LightLayout {
            LightLayout(modelConfig: try parsed(config))
        }
        // Several parts: picked from.
        var layout = try read(["devTotal": 8, "headTotal": 8, "swHead": 8, "numHeads": 1,
                               "hasGradient": 0, "lightType": 6])
        XCTAssertEqual(layout.parts, 8)
        XCTAssertEqual(layout.zones, 1)
        XCTAssertEqual(layout.blends, false)
        XCTAssertEqual(layout.lightType, 6)
        XCTAssertEqual(layout.addressing, .parts(8))
        // One part of 8 zones: only a scene colours them apart.
        layout = try read(["devTotal": 1, "headTotal": 48, "swHead": 8, "numHeads": 48,
                           "hasGradient": true])
        XCTAssertEqual(layout.zones, 8)
        XCTAssertEqual(layout.blends, true)
        XCTAssertEqual(layout.addressing, .zonesByScene(8))
        // Fewer lights than make a zone, a dual-head fitting, and a bulb: one zone.
        XCTAssertEqual(try read(["devTotal": 1, "headTotal": 48, "swHead": 8, "numHeads": 3]).zones,
                       1)
        XCTAssertEqual(try read(["devTotal": 1, "headTotal": 2, "swHead": 2, "numHeads": 2,
                                 "ratioHwType": 1]).zones, 1)
        layout = try read(["devTotal": 1, "numHeads": 1])
        XCTAssertEqual(layout.zones, 1)
        XCTAssertEqual(layout.addressing, .single)
        // swHead left out (0): a zone per light.
        XCTAssertEqual(try read(["devTotal": 1, "headTotal": 8, "numHeads": 8]).zones, 8)
        // Not reported, or not a whole number in range: nothing offered.
        let unreported: [[String: Any]] = [[:], ["devTotal": 0], ["devTotal": 9], ["devTotal": 2.5],
                                           ["devTotal": "8"]]
        for config in unreported {
            XCTAssertNil(try read(config).parts, "\(config)")
            XCTAssertEqual(try read(config).addressing, .notReported)
        }
        XCTAssertNil(try read(["devTotal": 1]).zones)
        XCTAssertNil(try read([:]).blends)
    }

    func testPartsKeptToThoseTheLightHas() {
        let three = LightLayout(parts: 3)
        XCTAssertEqual(three.kept(5), 5)
        XCTAssertEqual(three.kept(0b1111_0110), 6)
        XCTAssertNil(three.kept(0b1000), "none left")
        XCTAssertNil(three.kept(nil))
        XCTAssertNil(LightLayout(parts: 1, zones: 8).kept(1),
                     "one part: every change goes to all of it")
        XCTAssertNil(LightLayout().kept(1), "not reported")
    }

    func testControlsFollowTheLowestPart() {
        // getPilot takes the part's number, not the mask.
        XCTAssertEqual(AdvancedLight.trackedPart(nil), 0)
        XCTAssertEqual(AdvancedLight.trackedPart(1), 0)
        XCTAssertEqual(AdvancedLight.trackedPart(4), 2)
        XCTAssertEqual(AdvancedLight.trackedPart(12), 2)
        XCTAssertEqual(AdvancedLight.trackedPart(128), 7)
        // A push (or getPilot's answer) carries its part's mask; one without is the first part's.
        XCTAssertTrue(AdvancedLight.push(["mac": "a"], isFor: 0))
        XCTAssertFalse(AdvancedLight.push(["mac": "a"], isFor: 2))
        XCTAssertTrue(AdvancedLight.push(["devices": 1], isFor: 0))
        XCTAssertFalse(AdvancedLight.push(["devices": 2], isFor: 0))
        XCTAssertTrue(AdvancedLight.push(["devices": 4], isFor: 2))
        XCTAssertFalse(AdvancedLight.push(["devices": 2], isFor: 2), "the number, not the mask")
        XCTAssertFalse(AdvancedLight.push(["devices": "4"], isFor: 2))
    }

    func testOptionOffSendsWhatItAlwaysHas() throws {
        // Parts chosen in the Device panel, but the option off: nothing is added to a setPilot, the
        // controls' reads carry nothing, and they follow the first part, as before.
        let colour: [String: Any] = ["r": 255, "g": 0, "b": 0, "dimming": 50]
        let scene: [String: Any] = ["sceneId": 300, "elm": ["modifier": 1, "support": 17,
                                                            "steps": [step(red: true)]]]
        for chosen in [nil, 1, 4, 12] as [Int?] {
            let parts = AdvancedLight.sentParts(chosen, on: false)
            XCTAssertNil(parts)
            XCTAssertEqual(try bytes(AdvancedLight.addressed(colour, parts: parts)),
                           try bytes(colour))
            XCTAssertEqual(try bytes(AdvancedLight.addressed(scene, parts: parts)),
                           try bytes(scene))
            XCTAssertTrue(AdvancedLight.pilotRead(parts: parts).isEmpty)
            XCTAssertEqual(AdvancedLight.trackedPart(parts), 0)
        }
        XCTAssertEqual(try bytes(AdvancedLight.withSceneSpeed(scene, speed: 0, on: false)),
                       try bytes(scene))
        // On, with none chosen: no parts either.
        XCTAssertNil(AdvancedLight.sentParts(nil, on: true))
        XCTAssertTrue(AdvancedLight.pilotRead(parts: nil).isEmpty)
    }

    func testOptionOnSendsToThePartsChosen() throws {
        let parts = AdvancedLight.sentParts(12, on: true)
        XCTAssertEqual(parts, 12)
        let colour: [String: Any] = ["r": 255, "dimming": 50]
        XCTAssertEqual(AdvancedLight.addressed(colour, parts: parts)["devices"] as? Int, 12)
        // One with its own (the console's way) is left as it is.
        XCTAssertEqual(AdvancedLight.addressed(["devices": 1, "r": 255],
                                               parts: parts)["devices"] as? Int, 1)
        // getPilot takes the lowest part's number: 2 for parts 3 and 4.
        XCTAssertEqual(AdvancedLight.pilotRead(parts: parts)["devices"] as? Int, 2)
        // A custom scene carries a speed, never 0, unless it has one; anything else doesn't.
        let scene: [String: Any] = ["sceneId": 300, "elm": ["modifier": 101]]
        XCTAssertEqual(AdvancedLight.withSceneSpeed(scene, speed: 0, on: true)["speed"] as? Int, 10)
        XCTAssertEqual(AdvancedLight.withSceneSpeed(scene, speed: 250, on: true)["speed"] as? Int,
                       200)
        XCTAssertEqual(AdvancedLight.withSceneSpeed(scene, speed: 80, on: true)["speed"] as? Int,
                       80)
        var withSpeed = scene
        withSpeed["speed"] = 30
        XCTAssertEqual(
            AdvancedLight.withSceneSpeed(withSpeed, speed: 80, on: true)["speed"] as? Int, 30)
        XCTAssertNil(AdvancedLight.withSceneSpeed(colour, speed: 80, on: true)["speed"])
    }

    // MARK: Which scene the light plays, with parts

    /// A tracker that knows `scene` plays, sent to every part and answered at `start`.
    private func knowing(_ scene: CustomScene, at start: Date) -> SceneTracker {
        let end = start.addingTimeInterval(BulbTiming.replyWindow)
        var t = SceneTracker()
        t.changeStarted(previousAnswered: true, previousTries: 1, end: end, at: start)
        t.pilotSent(ticket: 1, scene: scene, end: end)
        t.pilotWentOut(at: start)
        t.pilotAnswered(ticket: 1, first: true, chosen: scene.id, at: start.addingTimeInterval(0.1))
        t.readBack(ticket: 1, asSent: true, at: start.addingTimeInterval(0.5))
        return t
    }

    func testAPushAboutAnotherPartMakesTheSceneUnknown() {
        // The controls follow part 0; another device changes part 2 (its push says `devices` 4).
        // The tracker is told every push, whichever part: a faster speed, which goes to every part,
        // isn't judged by the scene part 0 plays.
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let scene = slow()
        var tracker = knowing(scene, at: start)
        XCTAssertEqual(tracker.known, scene)
        let push: [String: Any] = ["devices": 4, "sceneId": Scenes.inlineCustom, "speed": 100,
                                   "dimming": 100]
        XCTAssertFalse(AdvancedLight.push(push, isFor: 0), "not the controls' to show")
        // Within its own send's echo, the pushes of every part are its own.
        tracker.push(push, controls: SceneTracker.Controls(sceneId: Scenes.inlineCustom),
                     at: start.addingTimeInterval(1))
        XCTAssertEqual(tracker.known, scene)
        tracker.push(push, controls: SceneTracker.Controls(sceneId: Scenes.inlineCustom),
                     at: start.addingTimeInterval(60))
        XCTAssertNil(tracker.known)
        let (speed, held) = tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 100)
        XCTAssertEqual(held, .unknownScene)
    }

    func testASendToSomePartsIsNeverKnown() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let scene = slow()
        // Sent to only some parts and answered: not known (the others may play anything).
        var tracker = SceneTracker()
        let end = start.addingTimeInterval(BulbTiming.replyWindow)
        tracker.changeStarted(previousAnswered: true, previousTries: 1, end: end, at: start)
        tracker.pilotSent(ticket: 1, scene: scene, end: end, someParts: true)
        tracker.pilotWentOut(at: start)
        tracker.pilotAnswered(ticket: 1, first: true, chosen: scene.id,
                              at: start.addingTimeInterval(0.1))
        tracker.readBack(ticket: 1, asSent: true, at: start.addingTimeInterval(0.5))
        XCTAssertNil(tracker.known)
        XCTAssertEqual(tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom).held,
                       .unknownScene)
        // Known on every part, then anything (a brightness, say) to only some: not known from then.
        tracker = knowing(scene, at: start)
        let later = start.addingTimeInterval(10)
        tracker.changeStarted(previousAnswered: true, previousTries: 1, end: later, at: later)
        tracker.pilotSent(ticket: 2, end: later, someParts: true)
        XCTAssertNil(tracker.known)
        // Sent to every part again: known once answered.
        tracker = knowing(scene, at: later)
        XCTAssertEqual(tracker.known, scene)
    }

    func testEveryPartTickedIsTheWholeLight() {
        XCTAssertFalse(AdvancedLight.someParts(nil, of: 4))
        XCTAssertFalse(AdvancedLight.someParts(15, of: 4), "every part ticked")
        XCTAssertTrue(AdvancedLight.someParts(7, of: 4))
        XCTAssertTrue(AdvancedLight.someParts(8, of: 4))
        XCTAssertTrue(AdvancedLight.someParts(1, of: nil), "how many it has isn't known")
        XCTAssertFalse(AdvancedLight.someParts(1, of: 1))
        // A scene sent with every part ticked is known once answered, as one sent with none.
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let scene = slow()
        var tracker = SceneTracker()
        let end = start.addingTimeInterval(BulbTiming.replyWindow)
        tracker.changeStarted(previousAnswered: true, previousTries: 1, end: end, at: start)
        tracker.pilotSent(ticket: 1, scene: scene, end: end,
                          someParts: AdvancedLight.someParts(15, of: 4))
        tracker.pilotWentOut(at: start)
        tracker.pilotAnswered(ticket: 1, first: true, chosen: scene.id,
                              at: start.addingTimeInterval(0.1))
        tracker.readBack(ticket: 1, asSent: true, at: start.addingTimeInterval(0.5))
        XCTAssertEqual(tracker.known, scene)
    }

    func testUnknownSceneSpeedWithPartsTicked() {
        let reason = BulbReasons.unknownSceneSpeed(someParts: true)
        XCTAssertTrue(reason.contains("start it again with that speed"), reason)
        XCTAssertTrue(reason.contains("no part ticked"), reason)
        XCTAssertFalse(reason.contains("Start the scene again to play it faster"), reason)
        XCTAssertFalse(BulbReasons.statusLine(reason).contains("."), reason)
        XCTAssertTrue(BulbReasons.unknownSceneSpeed(fromWatch: true, someParts: true)
                          .contains("on your iPhone"))
    }

    // MARK: Parts that may differ

    func testWhichPartAnUpdateIsAbout() {
        XCTAssertEqual(AdvancedLight.part(of: ["mac": "a"]), 0, "none: the first part")
        XCTAssertEqual(AdvancedLight.part(of: ["devices": 1]), 0)
        XCTAssertEqual(AdvancedLight.part(of: ["devices": 4]), 2)
        XCTAssertEqual(AdvancedLight.part(of: ["devices": 128]), 7)
        let notOnePart: [Any] = [0, 3, 256, -4, "4", 4.5]
        for odd in notOnePart { XCTAssertNil(AdvancedLight.part(of: ["devices": odd]), "\(odd)") }
        // A console message's `devices`, at any depth: some parts, or can't be told.
        XCTAssertFalse(AdvancedLight.somePartsIn(["r": 255], of: 4), "none: every part")
        XCTAssertFalse(AdvancedLight.somePartsIn(["devices": 15, "speed": 100], of: 4))
        XCTAssertTrue(AdvancedLight.somePartsIn(["devices": 2, "speed": 100], of: 4))
        XCTAssertTrue(AdvancedLight.somePartsIn(["devices": 1], of: nil),
                      "how many it has isn't known")
        XCTAssertFalse(AdvancedLight.somePartsIn(["devices": 1], of: 1))
        let notAMask: [Any] = [0, 256, 1.5, "1"]
        for odd in notAMask {
            XCTAssertTrue(AdvancedLight.somePartsIn(["devices": odd], of: 4), "\(odd)")
        }
        XCTAssertTrue(AdvancedLight.somePartsIn(["pilots": [["devices": 4, "sceneId": 4]]], of: 4),
                      "nested")
    }

    /// A light known to have several parts, whose parts have just been made alike (setPilot's own
    /// change to the whole light, read back as sent).
    private func agreed() -> PartsAgreement {
        var parts = PartsAgreement(severalParts: true)
        parts.readBack(light: true, speed: true)
        return parts
    }

    func testAnotherPartsDifferentSpeedOrSceneIsSeen() {
        // The controls follow part 0 (100); another device sets part 2 to 200: speeds differ.
        var parts = agreed()
        XCTAssertEqual(parts.difference, .alike)
        parts.heard(["sceneId": Scenes.inlineCustom, "speed": 100], part: 0, parts: 8)
        XCTAssertEqual(parts.difference, .alike)
        parts.heard(["devices": 4, "sceneId": Scenes.inlineCustom, "speed": 200], part: 2, parts: 8)
        XCTAssertEqual(parts.difference, .speeds)
        // Then a stored scene on part 3: scenes differ (and stay so whatever comes next, short of
        // every part agreeing).
        parts.heard(["devices": 8, "sceneId": 257, "speed": 100], part: 3, parts: 8)
        XCTAssertEqual(parts.difference, .scenes)
        parts.heard(["devices": 8, "sceneId": Scenes.inlineCustom, "speed": 100], part: 3, parts: 8)
        XCTAssertEqual(parts.difference, .scenes)
        // A colour (no scene) against a scene differs; a part that gives no speed doesn't.
        var colour = agreed()
        colour.heard(["sceneId": 4, "speed": 100], part: 0, parts: 2)
        colour.heard(["devices": 2, "sceneId": 4], part: 1, parts: nil)
        XCTAssertEqual(colour.difference, .alike)
        colour.heard(["devices": 2, "r": 255, "g": 0, "b": 0], part: 1, parts: nil)
        XCTAssertEqual(colour.difference, .scenes)
        // Rhythm is a scene of its own.
        XCTAssertEqual(PartsAgreement.Said(["schdPsetId": 3, "sceneId": 4]).scene, Scenes.rhythm)
        // An update about a part that can't be told: may differ.
        var odd = agreed()
        odd.heard(["devices": 3, "sceneId": 4], part: AdvancedLight.part(of: ["devices": 3]),
                  parts: 8)
        XCTAssertEqual(odd.difference, .scenes)
    }

    func testPartsMayDifferUntilKnownToAgree() {
        // Kept from before (another launch, another bulb chosen and back): a
        // new connection keeps it.
        var parts = PartsAgreement(kept: .scenes)
        XCTAssertEqual(parts.difference, .scenes)
        // Some parts heard alike isn't every part.
        for part in 0..<3 {
            parts.heard(["devices": 1 << part, "sceneId": 4, "speed": 100], part: part, parts: 4)
        }
        XCTAssertEqual(parts.difference, .scenes)
        // Every one, alike: they agree.
        parts.heard(["devices": 8, "sceneId": 4, "speed": 100], part: 3, parts: 4)
        XCTAssertEqual(parts.difference, .alike)
        // Not when how many parts it has isn't known.
        var unknown = PartsAgreement(kept: .speeds, severalParts: true)
        for part in 0..<8 {
            unknown.heard(["devices": 1 << part, "sceneId": 4, "speed": 100], part: part,
                          parts: nil)
        }
        XCTAssertEqual(unknown.difference, .scenes)

        // A scene, colour or speed to only some parts: they may differ. To every part: what they
        // said before is forgotten, but what's kept isn't cleared until it's read back.
        parts = PartsAgreement()
        parts.sent(light: false, speed: false, some: true)
        XCTAssertEqual(parts.difference, .alike, "a brightness alone")
        parts.sent(light: false, speed: true, some: true)
        XCTAssertEqual(parts.difference, .speeds)
        parts.sent(light: true, speed: false, some: true)
        XCTAssertEqual(parts.difference, .scenes)
        parts.heard(["sceneId": 4, "speed": 100], part: 0, parts: 2)
        parts.sent(light: true, speed: true, some: false)
        XCTAssertTrue(parts.said.isEmpty)
        XCTAssertEqual(parts.difference, .scenes)
        // setPilot's own change to every part, read back as sent: a scene alone leaves the speeds
        // (a speed sent with a scene may be dropped); a speed alone then makes them alike.
        parts.readBack(light: false, speed: true)
        XCTAssertEqual(parts.difference, .scenes, "a speed doesn't make the scenes alike")
        parts.readBack(light: true, speed: false)
        XCTAssertEqual(parts.difference, .speeds)
        parts.readBack(light: false, speed: true)
        XCTAssertEqual(parts.difference, .alike)
        parts = PartsAgreement(kept: .scenes)
        parts.readBack(light: true, speed: true)
        XCTAssertEqual(parts.difference, .alike)
        // Kept from before is kept, at least.
        parts.keep(PartsAgreement(kept: .speeds))
        XCTAssertEqual(parts.kept, .speeds)
        parts.keep(PartsAgreement())
        XCTAssertEqual(parts.kept, .speeds)
        XCTAssertFalse(parts.severalParts)

        // A light of one part: nothing differs, and what was kept goes, that it has several too.
        parts = PartsAgreement(kept: .scenes, severalParts: true)
        parts.layout(parts: 1)
        XCTAssertEqual(parts.difference, .alike)
        XCTAssertEqual(parts.kept, .alike)
        XCTAssertFalse(parts.severalParts)
        parts.heard(["devices": 4, "sceneId": 257], part: 2, parts: 1)
        parts.sent(light: true, speed: true, some: true)
        parts.pushesMissed()
        XCTAssertEqual(parts.difference, .alike)
        XCTAssertFalse(parts.severalParts)
        // A layout that doesn't say how many: not of one part.
        parts.layout(parts: nil)
        XCTAssertFalse(parts.onePart)
    }

    func testALightOfSeveralPartsMayDifferFromTheStart() {
        // A bulb: its updates are about the first part (with `devices` 1 or none). It never
        // starts as differing, nor after updates may have been missed: as it always has.
        var bulb = PartsAgreement()
        bulb.heard(["devices": 1, "sceneId": 4, "speed": 100], part: 0, parts: nil)
        bulb.heard(["sceneId": 4, "speed": 150], part: 0, parts: nil)
        bulb.layout(parts: nil)
        bulb.pushesMissed()
        XCTAssertEqual(bulb.difference, .alike)
        XCTAssertFalse(bulb.severalParts)
        XCTAssertEqual(PartsAgreement().difference, .alike,
                       "a light not known yet: its own, from nothing")

        // Kept as having several: from the start (each connection), they may differ.
        var parts = PartsAgreement(severalParts: true)
        XCTAssertEqual(parts.difference, .scenes)
        // Until setPilot's own change to the whole light is read back as sent.
        parts.readBack(light: true, speed: true)
        XCTAssertEqual(parts.difference, .alike)
        // Updates about each part since, alike: compared, not taken as a sign of more parts.
        parts.heard(["devices": 1, "sceneId": 4, "speed": 100], part: 0, parts: 4)
        parts.heard(["devices": 4, "sceneId": 4, "speed": 100], part: 2, parts: 4)
        parts.layout(parts: 4) // read again (Device Info)
        XCTAssertEqual(parts.difference, .alike)
        // Updates may have been missed: they may differ again, and what was heard is gone.
        parts.pushesMissed()
        XCTAssertEqual(parts.difference, .scenes)
        XCTAssertTrue(parts.said.isEmpty)

        // First seen to have several: by the layout, or an update about another part.
        var laidOut = PartsAgreement()
        laidOut.layout(parts: 8)
        XCTAssertTrue(laidOut.severalParts)
        XCTAssertEqual(laidOut.difference, .scenes)
        var pushed = PartsAgreement()
        pushed.heard(["devices": 4, "sceneId": 4, "speed": 100], part: 2, parts: nil)
        XCTAssertTrue(pushed.severalParts)
        XCTAssertEqual(pushed.difference, .scenes)
        // What's kept for the light, once its MAC is known.
        var learnt = PartsAgreement()
        learnt.keep(PartsAgreement(severalParts: true))
        XCTAssertTrue(learnt.severalParts)
        XCTAssertEqual(learnt.difference, .scenes)
        learnt = PartsAgreement()
        learnt.layout(parts: 1)
        learnt.keep(PartsAgreement(kept: .scenes, severalParts: true))
        XCTAssertEqual(learnt.difference, .alike, "its layout says one part")

        // What was heard before updates may have been missed doesn't make every part heard alike:
        // parts 0–2 alike, then (unheard) part 1 changes; part 3 says the old common scene.
        parts = agreed()
        for part in 0..<3 {
            parts.heard(["devices": 1 << part, "sceneId": 4, "speed": 100], part: part, parts: 4)
        }
        parts.pushesMissed()
        parts.heard(["devices": 8, "sceneId": 4, "speed": 100], part: 3, parts: 4)
        XCTAssertEqual(parts.difference, .scenes)
        // Nor what parts the light hasn't got (its layout read again, with fewer).
        parts = PartsAgreement(severalParts: true)
        for part in 0..<4 {
            parts.heard(["devices": 1 << part, "sceneId": 4, "speed": 100], part: part, parts: nil)
        }
        parts.layout(parts: 2)
        XCTAssertEqual(Set(parts.said.keys), [0, 1])
        parts.heard(["devices": 2, "sceneId": 4, "speed": 100], part: 1, parts: 2)
        XCTAssertEqual(parts.difference, .alike, "both parts it has, heard alike")
    }

    func testTheControlsNeverStandInForThePartTheyFollow() {
        // Updates may have been missed: the controls (a built-in scene at 100) may be out of date.
        // Another part's update alike can't make every part heard alike.
        var parts = agreed()
        parts.pushesMissed()
        parts.compare(["devices": 2, "sceneId": 4, "speed": 100],
                      withShown: ["sceneId": 4, "speed": 100])
        parts.heard(["devices": 2, "sceneId": 4, "speed": 100], part: 1, parts: 2)
        XCTAssertEqual(parts.difference, .scenes)
        XCTAssertNil(parts.said[0], "nothing said for the part the controls follow")
        // Until that part itself is heard.
        parts.heard(["devices": 1, "sceneId": 4, "speed": 100], part: 0, parts: 2)
        XCTAssertEqual(parts.difference, .alike)

        // Unlike what the controls show, the parts may differ: a scene, or a speed.
        parts = agreed()
        parts.sent(light: true, speed: false, some: false)
        parts.compare(["devices": 2, "sceneId": 300, "speed": 100],
                      withShown: ["sceneId": 4, "speed": 100])
        XCTAssertEqual(parts.difference, .scenes)
        parts = agreed()
        parts.compare(["devices": 2, "sceneId": 4, "speed": 150],
                      withShown: ["sceneId": 4, "speed": 100])
        XCTAssertEqual(parts.difference, .speeds)
        // Alike changes nothing.
        parts = agreed()
        parts.compare(["devices": 2, "sceneId": 4, "speed": 100],
                      withShown: ["sceneId": 4, "speed": 100])
        XCTAssertEqual(parts.difference, .alike)
        XCTAssertTrue(parts.said.isEmpty)
        // A light of one part has nothing to differ.
        var one = PartsAgreement()
        one.layout(parts: 1)
        one.compare(["sceneId": 300], withShown: ["sceneId": 4])
        XCTAssertEqual(one.difference, .alike)
    }

    func testASpeedOwedWhileOffIsJudgedAsItGoes() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var quick = slow()
        quick.steps = quick.steps.map { var s = $0; s.hold = 200; s.fade = 200; return s }
        let tracker = knowing(quick, at: start)
        let custom = Scenes.inlineCustom
        // The parts alike: it goes as it always has, whatever plays.
        for sceneId in [4, custom, 257] {
            let (speed, held) = tracker.owedSpeed(200, sceneId: sceneId, parts: .alike)
            XCTAssertEqual(speed, 200, "\(sceneId)")
            XCTAssertNil(held, "\(sceneId)")
        }
        // Another part's update while the light was off made them differ: playing different
        // scenes, none goes but the slowest.
        var (speed, held) = tracker.owedSpeed(200, sceneId: 4, parts: .scenes)
        XCTAssertNil(speed)
        XCTAssertEqual(held, .partsDiffer)
        XCTAssertEqual(tracker.owedSpeed(10, sceneId: 4, parts: .scenes).speed, 10)
        // One scene, maybe at other speeds: judged as raised from the slowest.
        (speed, held) = tracker.owedSpeed(150, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 120)
        XCTAssertEqual(held, .flashes(quick))
        XCTAssertNil(tracker.owedSpeed(150, sceneId: 257, parts: .speeds).speed)
        XCTAssertNil(SceneTracker().owedSpeed(150, sceneId: custom, parts: .speeds).speed)
        XCTAssertEqual(tracker.owedSpeed(200, sceneId: 4, parts: .speeds).speed, 200, "built in")
    }

    func testSpeedHeldWhileThePartsMayDiffer() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // Calm up to 120, flashing above (each step 400 ms).
        var quick = slow()
        quick.steps = quick.steps.map { var s = $0; s.hold = 200; s.fade = 200; return s }
        let tracker = knowing(quick, at: start)
        XCTAssertFalse(quick.flashes(atSpeed: 120))
        XCTAssertTrue(quick.flashes(atSpeed: 121))
        let custom = Scenes.inlineCustom

        // Playing different scenes: any speed but the slowest is held where it is, slower too,
        // whatever the controls show (a built-in scene, a known one); a scene started with it goes.
        for sceneId in [4, custom, 257] {
            for new in [11.0, 50, 150, 200] {
                let (speed, held) = tracker.allowedSpeed(new, current: 100, sceneId: sceneId,
                                                         parts: .scenes)
                XCTAssertEqual(speed, 100, "\(sceneId) \(new)")
                XCTAssertEqual(held, .partsDiffer, "\(sceneId) \(new)")
            }
            XCTAssertNil(tracker.allowedSpeed(10, current: 100, sceneId: sceneId, parts: .scenes)
                             .held, "the slowest")
        }
        XCTAssertNil(tracker.allowedSpeed(110, current: 100, sceneId: custom, starting: quick,
                                          withScene: true, parts: .scenes).held)

        // The same scene at maybe different speeds: any speed is judged as raised from the slowest.
        // Slower than the controls show, but over 120, the scene known flashes: held to 120.
        XCTAssertNil(tracker.allowedSpeed(140, current: 150, sceneId: custom).held,
                     "slower goes, with the parts alike")
        var (speed, held) = tracker.allowedSpeed(140, current: 150, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 120)
        XCTAssertEqual(held, .flashes(quick))
        (speed, held) = tracker.allowedSpeed(110, current: 100, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 110)
        XCTAssertNil(held)
        // Stored or unknown: no speed but the slowest; built in: any. No faster than the controls
        // show, it's held for the parts' sake, not as made faster.
        XCTAssertEqual(tracker.allowedSpeed(150, current: 100, sceneId: 257, parts: .speeds).held,
                       .storedScene)
        XCTAssertEqual(tracker.allowedSpeed(80, current: 100, sceneId: 257, parts: .speeds).held,
                       .partsDiffer)
        XCTAssertNil(tracker.allowedSpeed(80, current: 100, sceneId: 257).held,
                     "slower goes, with the parts alike")
        XCTAssertEqual(SceneTracker().allowedSpeed(150, current: 100, sceneId: custom,
                                                   parts: .speeds).held, .unknownScene)
        XCTAssertEqual(SceneTracker().allowedSpeed(80, current: 100, sceneId: custom,
                                                   parts: .speeds).held, .partsDiffer)
        XCTAssertEqual(knowing(advanced(), at: start)
                           .allowedSpeed(80, current: 100, sceneId: custom, parts: .speeds).held,
                           .partsDiffer,
                       "raw values of its own")
        XCTAssertNil(tracker.allowedSpeed(200, current: 100, sceneId: 4, parts: .speeds).held)
        XCTAssertNil(tracker.allowedSpeed(10, current: 100, sceneId: 257, parts: .speeds).held)
        // Held, it's where the controls show it: nothing goes.
        XCTAssertEqual(tracker.allowedSpeed(80, current: 100, sceneId: 257, parts: .speeds).speed,
                       100)
        // Faster, with its fastest calm speed (from the slowest) below the controls': held where it
        // is, never made slower.
        (speed, held) = tracker.allowedSpeed(160, current: 150, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 150)
        XCTAssertEqual(held, .flashes(quick))
        (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 120, "up to its fastest calm speed")
        XCTAssertEqual(held, .flashes(quick))
        (speed, held) = tracker.allowedSpeed(200, current: 120, sceneId: custom, parts: .speeds)
        XCTAssertEqual(speed, 120)
        XCTAssertEqual(held, .flashes(quick))
        // With the parts alike, as it always has: up to its fastest calm speed, never below.
        (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: custom)
        XCTAssertEqual(speed, 120)
        XCTAssertEqual(held, .flashes(quick))
    }

    func testARawStartStepFollowsTheSteps() {
        let a = CustomScene.Step(r: 255, g: 0, b: 0, hold: 3000, fade: 2000)
        let b = CustomScene.Step(r: 0, g: 255, b: 0, hold: 3000, fade: 2000)
        let c = CustomScene.Step(r: 0, g: 0, b: 255, hold: 3000, fade: 2000)
        var scene = CustomScene(name: "Three", steps: [a, b, c], startStep: 2)
        scene[raw: .initStep] = 2
        XCTAssertEqual(scene.playedStart, 2)

        // Moved: it stays with its step (c, now first).
        var moved = scene
        let before = moved.steps.map(\.id)
        moved.steps.insert(moved.steps.remove(at: 2), at: 0)
        moved.keepRawStart(stepsBefore: before)
        XCTAssertEqual(moved[raw: .initStep], 0)
        XCTAssertEqual(moved.elm["initStep"] as? Int, 0)

        // A step put in before it: it moves on with its step.
        var inserted = scene
        inserted.steps.insert(CustomScene.Step(), at: 0)
        inserted.keepRawStart(stepsBefore: before)
        XCTAssertEqual(inserted[raw: .initStep], 3)

        // Its step deleted, the last: kept to the steps there are, so the bulb doesn't reject it.
        var deleted = scene
        deleted.steps.remove(at: 2)
        deleted.keepRawStart(stepsBefore: before)
        XCTAssertEqual(deleted[raw: .initStep], 1)
        XCTAssertNil(ElmField.initStep.rejection(deleted[raw: .initStep] ?? -1,
                                                 steps: deleted.sentSteps))
        // Another step deleted before it: it stays with its step.
        deleted = scene
        deleted.steps.remove(at: 0)
        deleted.keepRawStart(stepsBefore: before)
        XCTAssertEqual(deleted[raw: .initStep], 1)

        // One that wasn't one of its steps is left, as the bulb says.
        var wrong = scene
        wrong[raw: .initStep] = 7
        wrong.steps.remove(at: 0)
        wrong.keepRawStart(stepsBefore: before)
        XCTAssertEqual(wrong[raw: .initStep], 7)
        XCTAssertEqual(wrong.playedStart, wrong.sentStart, "not played: the start step's shown")
        // The same for one past the steps sent, with a step before it deleted.
        var long = CustomScene(name: "Fourteen", steps: (0..<14)
                                   .map { CustomScene.Step(r: $0 * 10, hold: 3000, fade: 2000) })
        long[raw: .initStep] = 13
        let longBefore = long.steps.map(\.id)
        long.steps.remove(at: 0)
        long.keepRawStart(stepsBefore: longBefore)
        XCTAssertEqual(long[raw: .initStep], 13)
        XCTAssertEqual(long.playedStart, long.sentStart)

        // None: nothing's added.
        var plain = CustomScene(name: "Three", steps: [a, b, c])
        plain.steps.remove(at: 0)
        plain.keepRawStart(stepsBefore: before)
        XCTAssertNil(plain[raw: .initStep])

        // The start step set: a raw one goes with it; without one, none is added.
        var started = scene
        started.setStart(1)
        XCTAssertEqual(started.startStep, 1)
        XCTAssertEqual(started[raw: .initStep], 1)
        plain.setStart(1)
        XCTAssertNil(plain[raw: .initStep])

        // As it plays: the raw one, but not while the option's off.
        var differs = scene
        differs.startStep = 0
        XCTAssertEqual(differs.played(advanced: true).playedStart, 2)
        XCTAssertEqual(differs.played(advanced: false).playedStart, 0)
    }

    func testPartsAndFlashingReasons() {
        let partsReasons = [BulbReasons.partsSpeed(), BulbReasons.partsSpeed(fromWatch: true),
                            BulbReasons.partsSpeed(speeds: true)]
        for reason in partsReasons {
            XCTAssertTrue(reason.contains("except to the slowest (10)"), reason)
            XCTAssertTrue(
                reason.contains("To play a scene at another speed, start it with that speed"),
                reason)
            XCTAssertFalse(BulbReasons.statusLine(reason).contains("."), reason)
        }
        XCTAssertTrue(BulbReasons.partsSpeed(fromWatch: true).contains("on your iPhone"))
        XCTAssertTrue(BulbReasons.partsSpeed(speeds: true)
                          .contains("what speed each of the light's parts"))
        // A scene expected to flash already isn't told "any faster and".
        XCTAssertTrue(BulbReasons.playingFlashes("Zones")
                          .hasPrefix("Any faster and “Zones” flashes quickly"))
        XCTAssertTrue(BulbReasons.playingFlashes("Zones", already: true).hasPrefix(
            "“Zones” is expected to flash quickly on a multi-zone light, so"))
        // A slower speed held for the parts' sake isn't told it isn't made faster.
        let slower = BulbReasons.playingFlashes("Zones", slower: true)
        XCTAssertTrue(slower.hasPrefix("“Zones” flashes quickly at that speed"), slower)
        XCTAssertFalse(slower.contains("faster"), slower)
        XCTAssertFalse(BulbReasons.statusLine(slower).contains("."), slower)
    }

    func testSpeedReasonAsAStatusLine() {
        let line = BulbReasons.statusLine(BulbReasons.unjudgedSpeed("Zones"))
        XCTAssertFalse(line.contains("."), line)
        XCTAssertTrue(BulbReasons.unjudgedSpeed("Zones", fromWatch: true)
                          .contains("on your iPhone"))
    }

    func testComposePreviewShowsWhatGoes() {
        let id = UUID()
        let elm = "\"sceneId\":\(Scenes.inlineCustom),\"elm\":{…}"
        let noSpeed = LightChange(colour: .custom(id, speed: nil))
        let withSpeed = LightChange(colour: .custom(id, speed: 50))
        // Off: as main sends.
        XCTAssertEqual(noSpeed.preview(isOn: true) { _, _ in nil }, "setPilot {\(elm)}")
        XCTAssertEqual(withSpeed.preview(isOn: true) { _, _ in nil },
                       "setPilot {\(elm)}\nthen setPilot {\"speed\":50}")
        XCTAssertEqual(withSpeed.note(isOn: true), "The speed goes in a setPilot of its own just after: the firmware ignores it alongside anything else.")
        // On: the speed goes with the scene (the controls' without one of its own), and the parts
        // ticked with every setPilot.
        XCTAssertEqual(noSpeed.preview(isOn: true, sceneSpeed: 150, devices: 2) { _, _ in nil },
                       "setPilot {\(elm),\"speed\":150,\"devices\":2}")
        XCTAssertEqual(withSpeed.preview(isOn: true, sceneSpeed: 150, devices: 2) { _, _ in nil },
                       "setPilot {\(elm),\"speed\":50,\"devices\":2}\nthen setPilot {\"speed\":50,\"devices\":2}")
        XCTAssertTrue(withSpeed.note(isOn: true, sceneSpeed: 150)?
                          .contains("goes with the scene, and again") == true)
        // To be off: with the scene still, and nothing after it.
        XCTAssertEqual(LightChange(colour: .custom(id, speed: 50), power: false)
                           .preview(isOn: true, sceneSpeed: 150) { _, _ in nil },
                       "setPilot {\(elm),\"speed\":50,\"state\":false}")
        // Others: only the parts.
        XCTAssertEqual(LightChange(colour: .scene(id: 4, speed: 120))
                           .preview(isOn: true, sceneSpeed: 150, devices: 1) { _, _ in nil },
                       "setPilot {\"sceneId\":4,\"devices\":1}\nthen setPilot {\"speed\":120,\"devices\":1}")
        XCTAssertEqual(LightChange(power: true).preview(isOn: false, owedSpeed: 80,
                                                        devices: 3) { _, _ in nil },
                       "setPilot {\"state\":true,\"devices\":3}\nand setPilot {\"speed\":80,\"devices\":3}")
    }
}
