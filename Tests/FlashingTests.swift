import XCTest

/// Judging scenes for flashing (Flashing): more than 3 changes a second, at the speed they'd play.
final class FlashingTests: XCTestCase {
    /// Two steps that look different, each `hold` + `fade` ms.
    private func scene(hold: Int, fade: Int) -> CustomScene {
        CustomScene(name: "Test", steps: [
            CustomScene.Step(r: 255, g: 0, b: 0, hold: hold, fade: fade),
            CustomScene.Step(r: 0, g: 0, b: 255, hold: hold, fade: fade),
        ])
    }

    /// An elm as it arrives from JSON (the console's, a light show cue's): numbers as NSNumber.
    private func parsed(_ elm: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: elm)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A 13-number step: red or blue, `hold` and `fade` ms, with this jitter byte.
    private func step(red: Bool, hold: Int, fade: Int, jitter: Int = 0) -> [Int] {
        [0, red ? 255 : 0, 0, red ? 0 : 255, 0, 0, 0, 100, hold, fade, jitter, 0, 0]
    }

    func testTheEdgeOfThreeChangesASecond() {
        // 500 ms steps: at 150 exactly 3 a second (not more), at 151 more.
        let edge = scene(hold: 300, fade: 200)
        XCTAssertFalse(Flashing.flashes(edge, speed: 150))
        XCTAssertTrue(Flashing.flashes(edge, speed: 151))
        // At speed 100, a 333 ms step is 3.003 a second: flashes. 334 ms doesn't.
        XCTAssertTrue(Flashing.flashes(scene(hold: 200, fade: 133)))
        XCTAssertFalse(Flashing.flashes(scene(hold: 200, fade: 134)))
        // Speeds outside 10–200 are judged as the nearest end.
        XCTAssertEqual(Flashing.flashes(edge, speed: 1000), Flashing.flashes(edge, speed: 200))
        XCTAssertEqual(Flashing.flashes(scene(hold: 30, fade: 0), speed: -5),
                       Flashing.flashes(scene(hold: 30, fade: 0), speed: 10))
    }

    func testStepsThatDontChangeTheLightDontFlash() {
        let same = CustomScene(name: "Same", steps: [
            CustomScene.Step(r: 255, hold: 50, fade: 0),
            CustomScene.Step(r: 255, hold: 50, fade: 0),
        ])
        XCTAssertFalse(Flashing.flashes(same, speed: 200))
        XCTAssertFalse(Flashing.flashes(CustomScene(name: "One",
                                                    steps: [CustomScene.Step(hold: 10, fade: 0)]),
                                        speed: 200))
    }

    func testOnlyTheStepsSentAreJudged() {
        // Twelve of the same calm step, then one that would flash: the 13th is never sent.
        let calm = Array(repeating: CustomScene.Step(r: 255, hold: 2000, fade: 2000),
                         count: CustomScene.maxSteps)
        var long = CustomScene(name: "Long",
                               steps: calm + [CustomScene.Step(r: 0, b: 255, hold: 100, fade: 100)],
                               startStep: 12)
        XCTAssertEqual((long.elm["steps"] as? [[Int]])?.count, CustomScene.maxSteps)
        XCTAssertFalse(Flashing.flashes(long, speed: 200))
        // One among the 12 that differs and is quick still flashes.
        long.steps[11] = CustomScene.Step(r: 0, b: 255, hold: 100, fade: 100)
        XCTAssertTrue(Flashing.flashes(long))
    }

    func testJitterIsJudgedAtItsShortest() {
        var fast = scene(hold: 1000, fade: 1000)
        for i in fast.steps.indices {
            fast.steps[i].holdJitter = 100
            fast.steps[i].fadeJitter = 100
        }
        XCTAssertTrue(Flashing.flashes(fast), "a hold and fade that can both be 0 ms")
        // One made in memory with a jitter out of 0–100 can't seem longer than it's timed.
        var odd = scene(hold: 100, fade: 100)
        for i in odd.steps.indices {
            odd.steps[i].holdJitter = -500
            odd.steps[i].fadeJitter = -500
        }
        XCTAssertTrue(Flashing.flashes(odd))
    }

    func testInlineScenesAsSent() throws {
        // The app's own scene, through its elm: the same answers.
        let edge = scene(hold: 300, fade: 200)
        XCTAssertFalse(Flashing.flashes(elm: try parsed(edge.elm), speed: 150))
        XCTAssertTrue(Flashing.flashes(elm: try parsed(edge.elm), speed: 151))
        // The jitter byte: bits 2–4 the hold's (index 4: 100 %), 5–7 the fade's (index 5: 100 %).
        let both = 5 << 5 | 4 << 2
        let jittered = try parsed([
            "modifier": 1,
            "steps": [step(red: true, hold: 1000, fade: 1000, jitter: both),
                      step(red: false, hold: 1000, fade: 1000, jitter: both)]])
        XCTAssertTrue(Flashing.flashes(elm: jittered))
        let plain = try parsed(["modifier": 1, "steps": [step(red: true, hold: 1000, fade: 1000),
                                                         step(red: false, hold: 1000, fade: 1000)]])
        XCTAssertFalse(Flashing.flashes(elm: plain))
        // A hold index the firmware's table doesn't have (7) is taken at its widest: 0 ms.
        let unknown = try parsed([
            "steps": [step(red: true, hold: 1000, fade: 200, jitter: 7 << 2),
                      step(red: false, hold: 1000, fade: 200, jitter: 7 << 2)]])
        XCTAssertTrue(Flashing.flashes(elm: unknown))
        // The Quick timing replaces every step's own: 900 ms, which doesn't flash even at 200.
        let quick = try parsed(["modifier": 5, "steps": [step(red: true, hold: 10, fade: 10),
                                                         step(red: false, hold: 10, fade: 10)]])
        XCTAssertFalse(Flashing.flashes(elm: quick, speed: 200))
    }

    func testUnreadableInlineScenesCountAsFlashing() throws {
        XCTAssertTrue(Flashing.flashes(elm: [:]))
        XCTAssertTrue(Flashing.flashes(elm: try parsed(["steps": "red"])))
        // A step of fewer than its 10 numbers.
        let short = Array(step(red: true, hold: 5000, fade: 5000).prefix(9))
        XCTAssertTrue(Flashing.flashes(elm: try parsed(
            ["steps": [short, step(red: false, hold: 5000, fade: 5000)]])))
    }

    func testJudgedSpeed() {
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: 150)), 150)
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: 10)), 10)
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: 250)), 200, "over 200 plays as 200")
        // Can't be judged: taken as the fastest.
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: 9)), 200)
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: -100)), 200)
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: 10.5)), 200)
        XCTAssertEqual(Flashing.judgedSpeed(NSNumber(value: Double.nan)), 200)
        XCTAssertNil(Flashing.judgedSpeed("fast"))
        XCTAssertNil(Flashing.judgedSpeed(nil))
    }
}

/// The reasons as status lines (BulbReasons.statusLine): no full stop anywhere.
final class StatusLineTests: XCTestCase {
    func testSentencesJoined() {
        let line = BulbReasons.statusLine(BulbReasons.notAnswering)
        XCTAssertTrue(line.hasPrefix(
            "The bulb isn't answering: check it's powered and on the same network as your "), line)
        XCTAssertFalse(line.contains("."), line)
        for reason in [BulbReasons.playingFlashes("Edge"), BulbReasons.unknownSceneSpeed(),
                       BulbReasons.unknownSceneSpeed(liveOff: true),
                       BulbReasons.flashes("Edge"), BulbReasons.storedSpeed("Custom Mode 1"),
                       BulbReasons.presetPartGone] {
            XCTAssertFalse(BulbReasons.statusLine(reason).contains("."), reason)
        }
        XCTAssertTrue(BulbReasons.statusLine(BulbReasons.playingFlashes("Edge"))
                          .contains("from here: to play it faster, start it again"))
        // The reasons themselves are still sentences, for scripts and alerts.
        XCTAssertTrue(BulbReasons.notAnswering.hasPrefix("The bulb isn't answering. Check"))
    }

    func testJoining() {
        XCTAssertEqual(BulbReasons.statusLine("That preset no longer exists."),
                       "That preset no longer exists")
        XCTAssertEqual(BulbReasons.statusLine("No final stop"), "No final stop")
        // After a colon, a semicolon.
        XCTAssertEqual(BulbReasons.statusLine("Can't send: it's gone. Try again."),
                       "Can't send: it's gone; try again")
        // A word that isn't just capitalised stays as it is.
        XCTAssertEqual(BulbReasons.statusLine("It refused. WiZ says so."),
                       "It refused: WiZ says so")
        XCTAssertEqual(BulbReasons.statusLine("It went. “Edge” plays."), "It went: “Edge” plays")
        // Not a sentence's end: a number's point, or an ellipsis's last stop.
        XCTAssertEqual(BulbReasons.statusLine("Hold 1.5 s. Then fade."), "Hold 1.5 s: then fade")
        XCTAssertEqual(BulbReasons.statusLine("Wait... Then go."), "Wait... Then go")
        XCTAssertEqual(BulbReasons.statusLine(""), "")
    }

    func testNamesKeptAsTheyAre() {
        // A ". " in a name isn't a sentence's end.
        let flashes = BulbReasons.flashes("Dr. Who")
        XCTAssertEqual(BulbReasons.statusLine(flashes), String(flashes.dropLast()))
        XCTAssertEqual(BulbReasons.statusLine("No preset called “Mr. Blue”."),
                       "No preset called “Mr. Blue”")
        XCTAssertEqual(BulbReasons.statusLine("“Mr. Smith” hasn't been found on the network yet."),
                       "“Mr. Smith” hasn't been found on the network yet")
        let playing = BulbReasons.statusLine(BulbReasons.playingFlashes("St. Patrick's"))
        XCTAssertTrue(playing.hasPrefix("Any faster and “St. Patrick's” flashes quickly, so it isn't made faster from here: to play it faster"), playing)
        // A colon in a name doesn't make the first join a semicolon.
        XCTAssertEqual(BulbReasons.statusLine("“Mode: 2” is gone. Try again."),
                       "“Mode: 2” is gone: try again")
        XCTAssertEqual(BulbReasons.statusLine("“Dr. Who: live” is gone. Try again. Or not."),
                       "“Dr. Who: live” is gone: try again; or not")
        // A colon outside the name still does.
        XCTAssertEqual(BulbReasons.statusLine("Can't send “A. B”: it's gone. Try again."),
                       "Can't send “A. B”: it's gone; try again")
    }

    func testWatchErrorsAsStatusLines() {
        // The watch's own errors (PhoneLink), sentences for Shortcuts, as its error row shows them.
        XCTAssertEqual(BulbReasons.statusLine("Couldn't reach your iPhone. Keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there."),
                       "Couldn't reach your iPhone: keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there")
        XCTAssertEqual(BulbReasons.statusLine("Couldn't reach your iPhone, so that wasn't sent. Keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there."),
                       "Couldn't reach your iPhone, so that wasn't sent: keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there")
        XCTAssertEqual(
            BulbReasons.statusLine("That tap waited too long to be sent, so it wasn't. Tap again."),
                       "That tap waited too long to be sent, so it wasn't: tap again")
        XCTAssertEqual(BulbReasons.statusLine("Couldn't send that; update both apps."),
                       "Couldn't send that; update both apps")
        XCTAssertEqual(
            BulbReasons.statusLine("Your iPhone didn't answer (Message reply took too long)."),
                       "Your iPhone didn't answer (Message reply took too long)")
    }

    func testAnnouncements() {
        // A moment's progress and routine answers aren't said; problems are, retried ones too.
        XCTAssertNil(BulbReasons.announcement(""))
        XCTAssertNil(BulbReasons.announcement("Syncing…"))
        XCTAssertNil(BulbReasons.announcement("Looking for “Desk” on the network…"))
        // A MAC's colons, and a name's, don't make a moment's progress a problem.
        XCTAssertNil(BulbReasons.announcement("Looking for a8:bb:50:12:34:56 on the network…"))
        XCTAssertNil(BulbReasons.announcement("Applying “Movie: dim; low”…"))
        XCTAssertTrue(BulbReasons.progress("Applying “Movie: dim”…"))
        XCTAssertFalse(
            BulbReasons.progress("Couldn't find a8:bb:50:12:34:56 on the network; trying again…"))
        XCTAssertFalse(BulbReasons.progress("The bulb isn't answering: trying again…"))
        XCTAssertNil(BulbReasons.announcement("setPilot ok"))
        XCTAssertNil(BulbReasons.announcement("Bulb confirmed"))
        XCTAssertEqual(BulbReasons.announcement("The bulb isn't answering; trying again…"),
                       "The bulb isn't answering; trying again…")
        XCTAssertEqual(BulbReasons.announcement("The bulb didn't answer the power switch"),
                       "The bulb didn't answer the power switch")
        XCTAssertEqual(BulbReasons.announcement(BulbReasons.statusLine(BulbReasons.notAnswering)),
                       BulbReasons.statusLine(BulbReasons.notAnswering))
    }

    func testAnnouncementRepeats() {
        let failed = "The bulb didn't answer"
        var a = StatusAnnouncements()
        XCTAssertTrue(a.set(failed, action: 1))
        XCTAssertEqual(a.announcement(since: 0), failed)
        // Said once: not again by another view showing the same line (the Mac's menu bar panel
        // and main window).
        XCTAssertNil(a.announcement(since: 0))
        // Set again for the same action, or back to it after a moment's progress: no event.
        XCTAssertFalse(a.set(failed, action: 1))
        XCTAssertFalse(a.set("Connecting to the bulb…", action: 1))
        XCTAssertFalse(a.set(failed, action: 1))
        // Nothing isn't an event either.
        XCTAssertFalse(a.set("", action: 1))
        XCTAssertNil(a.announcement(since: 0))
        // The person's next action failing the same way, with the line unchanged: said, once.
        XCTAssertTrue(a.set(failed, action: 2))
        XCTAssertEqual(a.announcement(since: 0), failed)
        XCTAssertNil(a.announcement(since: 0))
        // The same "didn't apply" for two slider drags: said each time.
        let limited = "Bulb didn't apply: dimming 5→10"
        XCTAssertTrue(a.set(limited, action: 3))
        XCTAssertEqual(a.announcement(since: 0), limited)
        XCTAssertTrue(a.set(limited, action: 4))
        XCTAssertEqual(a.announcement(since: 0), limited)
        // A routine answer between: an event, not said, and the same problem after it is news.
        XCTAssertTrue(a.set("setPilot ok", action: 4))
        XCTAssertNil(a.announcement(since: 0))
        XCTAssertTrue(a.set(limited, action: 4))
        XCTAssertEqual(a.announcement(since: 0), limited)
    }

    func testAnnouncementRetries() {
        // A retry's line each round, with a moment's progress between: said the first time.
        let lost = "Lost the connection to the bulb; trying again…"
        let notFound = "Couldn't find “Desk” on the network; trying again…"
        var a = StatusAnnouncements()
        XCTAssertTrue(a.set(lost, action: 0))
        XCTAssertEqual(a.announcement(since: 0), lost)
        XCTAssertFalse(a.set("Looking for “Desk” on the network…", action: 0))
        XCTAssertTrue(a.set(notFound, action: 0))
        XCTAssertEqual(a.announcement(since: 0), notFound)
        XCTAssertFalse(a.set("Looking for “Desk” on the network…", action: 0))
        XCTAssertFalse(a.set(notFound, action: 0))
        XCTAssertNil(a.announcement(since: 0))
        // Back, then lost again: news.
        XCTAssertTrue(a.set("Synced", action: 0))
        XCTAssertTrue(a.set(lost, action: 0))
        XCTAssertEqual(a.announcement(since: 0), lost)
        // Try Again (an action), still not answering: said again.
        XCTAssertFalse(a.set("Trying again…", action: 1))
        XCTAssertTrue(a.set(lost, action: 1))
        XCTAssertEqual(a.announcement(since: 0), lost)
    }

    func testAnnouncementActions() {
        // The source counts the person's actions; a line is set for the latest.
        let refused = "“Party” flashes quickly"
        var a = StatusAnnouncements()
        a.countAction()
        XCTAssertTrue(a.set(refused))
        XCTAssertFalse(a.set(refused))
        // A run refused before anything went (nothing counted since it began): the same line is
        // news, as said for a tap that sent nothing.
        var mark = a.actions
        a.countIfNothingSince(mark)
        XCTAssertEqual(a.actions, mark + 1)
        XCTAssertTrue(a.set(refused))
        XCTAssertEqual(a.announcement(since: 0), refused)
        // A run whose change went (counted, and its answer set the line): reporting the same line
        // after it isn't said again.
        let failed = "The bulb didn't answer"
        mark = a.actions
        a.countAction() // the change started
        XCTAssertTrue(a.set(failed)) // its answer
        XCTAssertEqual(a.announcement(since: 0), failed)
        a.countIfNothingSince(mark)
        XCTAssertEqual(a.actions, mark + 1)
        XCTAssertFalse(a.set(failed))
        XCTAssertNil(a.announcement(since: 0))
    }

    func testAnnouncementOnOpening() {
        // A view opened after an event doesn't say it (the watch's screens each have an error
        // row); one that was open does, once.
        let failed = "Couldn't reach your iPhone: keep it nearby, with Bluetooth or Wi-Fi on, or open setPilot there"
        var a = StatusAnnouncements()
        a.set(failed, action: 1)
        let opened = a.event
        XCTAssertNil(a.announcement(since: opened))
        XCTAssertEqual(a.announcement(since: opened - 1), failed)
        XCTAssertNil(a.announcement(since: opened - 1))
        // The next one is said on the screen opened since.
        a.set(failed, action: 2)
        XCTAssertEqual(a.announcement(since: opened), failed)
    }

    func testWatchSettingsOnTheIPhone() {
        // The watch has no Settings: a refusal worded for it says the iPhone's.
        XCTAssertTrue(BulbReasons.flashes("Edge", fromWatch: true)
                          .contains("in setPilot's Settings on your iPhone)."))
        XCTAssertTrue(BulbReasons.playingFlashes("Edge", fromWatch: true)
                          .contains("in setPilot's Settings on your iPhone)."))
        XCTAssertTrue(BulbReasons.flashes("Edge").hasSuffix("in setPilot's Settings)."))
    }
}

/// Finding an item by what was typed (NameMatch, as Scripting.find).
final class NameMatchTests: XCTestCase {
    private struct Item {
        var name: String?
        var id: String
        var mac: String? = nil
    }

    private let items = [
        Item(name: "Evening", id: "1"),
        Item(name: "Evening glow", id: "2"),
        Item(name: "Mum's", id: "3"),
        Item(name: "2", id: "4"),
        Item(name: "Desk", id: "5", mac: "a8:bb:50:01:02:03"),
        Item(name: "Morning", id: "6"),
        Item(name: "Moonlight", id: "7"),
    ]

    private func find(_ q: String) -> String? {
        NameMatch.find(q, in: items, name: { $0.name }, id: { $0.id }, also: { [$0.mac ?? ""] })?.id
    }

    func testOrder() {
        XCTAssertEqual(find("2"), "2", "an ID before a name")
        XCTAssertEqual(find("evening"), "1", "an exact name (ignoring case) before a prefix")
        XCTAssertEqual(find("Evening g"), "2", "the only name that starts with it")
        XCTAssertNil(find("Mo"), "two names start with it")
        XCTAssertEqual(find("Moo"), "7")
        XCTAssertNil(find("Nothing"))
    }

    func testWhatsTyped() {
        XCTAssertNil(find(""), "nothing given isn't the only one there is")
        XCTAssertNil(find("   "))
        XCTAssertEqual(find("  Desk "), "5")
        XCTAssertEqual(find("Mum’s"), "3", "curly quotes as straight ones")
        XCTAssertEqual(find("A8-BB-50-01-02-03"), "5", "a MAC in any notation")
        XCTAssertEqual(find("a8bb50010203"), "5")
        XCTAssertEqual(NameMatch.plainQuotes("“Mum’s”"), "\"Mum's\"")
    }
}
