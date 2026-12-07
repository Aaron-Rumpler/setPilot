import XCTest

/// Which custom scene the bulb plays (SceneTracker), played through as Model tells it: a scene is
/// known only once this device's own send of it is answered, and anything that may have set the
/// light elsewhere makes it unknown.
final class SceneTrackingTests: XCTestCase {
    private var tracker = SceneTracker()
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// `s` seconds into the scenario.
    private func at(_ s: Double) -> Date { start.addingTimeInterval(s) }

    /// Never flashes: each step takes 2 s.
    private let slow = CustomScene(name: "Slow", steps: [
        CustomScene.Step(r: 255, g: 0, b: 0, hold: 1000, fade: 1000),
        CustomScene.Step(r: 0, g: 0, b: 255, hold: 1000, fade: 1000),
    ])
    /// Each step 500 ms: flashes faster than speed 150.
    private let edge = CustomScene(name: "Edge", steps: [
        CustomScene.Step(r: 255, g: 0, b: 0, hold: 300, fade: 200),
        CustomScene.Step(r: 0, g: 255, b: 0, hold: 300, fade: 200),
    ])

    /// This device's change `ticket` going out at `time` (its tries end a reply window later),
    /// with `scene` if it's one of its custom scenes: as Model's startChange and transmit do.
    private func sendOwn(_ scene: CustomScene?, ticket: Int, at time: Double,
                         previousAnswered: Bool = true,
                         previousTries: Int = 1, fade: Int? = nil) {
        let end = at(time).addingTimeInterval(BulbTiming.replyWindow)
        tracker.changeStarted(previousAnswered: previousAnswered, previousTries: previousTries,
                              end: end, at: at(time))
        tracker.pilotSent(ticket: ticket, scene: scene, fade: fade, end: end)
        tracker.pilotWentOut(at: at(time))
    }

    /// A setPilot answered ok while `ticket` is the latest change.
    private func answer(_ ticket: Int, at time: Double, first: Bool = true, forSpeed: Bool = false,
                        chosen: CustomScene?) {
        tracker.pilotAnswered(ticket: ticket, first: first, forSpeed: forSpeed, chosen: chosen?.id,
                              at: at(time))
    }

    /// `scene` sent as change `ticket`, answered and read back as sent.
    private func confirm(_ scene: CustomScene, ticket: Int, at time: Double) {
        sendOwn(scene, ticket: ticket, at: time)
        answer(ticket, at: time + 0.1, chosen: scene)
        tracker.readBack(ticket: ticket, asSent: true, at: at(time + 0.5))
    }

    /// The controls on the inline custom scene (or `scene`), with live updates arriving.
    private func shown(scene: Int? = Scenes.inlineCustom, speed: Int = 100, dimming: Int = 100,
                       busy: Bool = false,
                       pushesUnseen: Bool = false) -> SceneTracker.Controls {
        SceneTracker.Controls(busy: busy, pushesUnseen: pushesUnseen, sceneId: scene, speed: speed,
                              speedOwed: false,
                              dimming: dimming, isOn: true)
    }

    /// A getPilot result or syncPilot push's params.
    private func pilot(scene: Int = Scenes.inlineCustom, speed: Int = 100,
                       dimming: Int = 100) -> [String: Any] {
        ["sceneId": scene, "speed": speed, "dimming": dimming, "state": true]
    }

    // MARK: Confirming

    func testLaunchStartsUnknown() {
        XCTAssertNil(tracker.known)
        let (speed, held) = tracker.allowedSpeed(150, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 100, "no faster than it is")
        XCTAssertEqual(held, SceneTracker.Hold.unknownScene)
    }

    func testOwnSceneConfirmedByItsAnswer() {
        // Launched: nothing answered yet, and no setPilot gone.
        sendOwn(edge, ticket: 1, at: 0, previousAnswered: false)
        XCTAssertNil(tracker.known, "not before it's answered")
        answer(1, at: 0.2, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
        tracker.readBack(ticket: 1, asSent: true, at: at(0.6))
        XCTAssertEqual(tracker.known, edge)
    }

    func testAnswerSayingNotSuccessDoesntConfirm() {
        sendOwn(edge, ticket: 1, at: 0)
        tracker.pilotAnswered(ticket: 1, success: false, first: true, chosen: edge.id, at: at(0.2))
        XCTAssertNil(tracker.known)
    }

    func testLateAnswerToEarlierChangeNotTakenForNextScene() {
        // A dimming change at 0, not answered; the scene goes at 1 while its answer can still come.
        sendOwn(nil, ticket: 1, at: 0)
        sendOwn(edge, ticket: 2, at: 1, previousAnswered: false)
        answer(2, at: 1.1, first: true, chosen: edge) // may be change 1's
        XCTAssertNil(tracker.known)
        answer(2, at: 1.3, first: false, chosen: edge) // the scene's own
        XCTAssertEqual(tracker.known, edge)
    }

    func testLateAnswerToRetriedChangeNotTakenForNextScene() {
        // Change 1 went twice and was answered at 0.5: its other try's answer can still come.
        sendOwn(nil, ticket: 1, at: 0)
        answer(1, at: 0.5, chosen: nil)
        sendOwn(edge, ticket: 2, at: 1, previousAnswered: true, previousTries: 2)
        answer(2, at: 1.1, chosen: edge)
        XCTAssertNil(tracker.known)
        answer(2, at: 1.2, first: false, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
    }

    func testLateAnswerToRetriedSceneBeforeItsSpeedNotTakenForNextScene() {
        // Change 1: Slow with a speed. Its scene went twice (the second try answered at 0.45),
        // then its speed went at 0.5 and was answered at 0.55. The count Model keeps is then the
        // speed's (1), so it passes the scene's (2): another of the scene's answers can still come.
        sendOwn(slow, ticket: 1, at: 0)
        answer(1, at: 0.45, chosen: slow)
        XCTAssertEqual(tracker.known, slow)
        tracker.pilotWentOut(at: at(0.5))
        answer(1, at: 0.55, first: false, forSpeed: true, chosen: slow)
        sendOwn(edge, ticket: 2, at: 0.9, previousAnswered: true, previousTries: 2)
        answer(2, at: 1.0, chosen: edge) // may be the scene's first try's, late
        XCTAssertNil(tracker.known)
        answer(2, at: 1.1, first: false, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
    }

    func testUnansweredChangeLongAgoDoesntHoldBackTheNext() {
        sendOwn(nil, ticket: 1, at: 0)
        sendOwn(edge, ticket: 2, at: BulbTiming.replyWindow + 2, previousAnswered: false)
        answer(2, at: BulbTiming.replyWindow + 2.1, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
    }

    func testSpeedsAnswerDoesntConfirmTheScene() {
        sendOwn(nil, ticket: 1, at: 0)
        sendOwn(edge, ticket: 2, at: 1, previousAnswered: false)
        answer(2, at: 1.1, first: true, chosen: edge) // may be change 1's
        answer(2, at: 1.6, first: false, forSpeed: true, chosen: edge) // the speed sent after it
        XCTAssertNil(tracker.known)
    }

    func testSceneChosenAwayBeforeItsAnswerIsntConfirmed() {
        sendOwn(edge, ticket: 1, at: 0)
        tracker.customSceneChosen(slow.id)
        answer(1, at: 0.2, chosen: slow)
        XCTAssertNil(tracker.known)
    }

    // MARK: Forgetting

    func testRefusalForgetsTheScene() {
        // Refused before any answer: a later ok isn't its.
        sendOwn(edge, ticket: 1, at: 0)
        tracker.pilotRefused(ticket: 1)
        answer(1, at: 0.3, first: false, chosen: edge)
        XCTAssertNil(tracker.known)

        // Seemingly answered, then refused: that answer wasn't its own.
        sendOwn(edge, ticket: 2, at: 10)
        answer(2, at: 10.1, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
        tracker.pilotRefused(ticket: 2)
        XCTAssertNil(tracker.known)
    }

    func testNoReplyForgetsTheScene() {
        confirm(edge, ticket: 1, at: 0)
        tracker.notAnswered(ticket: 1)
        XCTAssertNil(tracker.known)
    }

    func testReadBackThatDiffersForgetsTheScene() {
        sendOwn(edge, ticket: 1, at: 0)
        answer(1, at: 0.1, chosen: edge)
        tracker.readBack(ticket: 1, asSent: false, at: at(0.5))
        XCTAssertNil(tracker.known)
    }

    func testLaterChangeUnansweredKeepsTheScene() {
        // A dimming change that goes unanswered doesn't change which scene plays.
        confirm(edge, ticket: 1, at: 0)
        sendOwn(nil, ticket: 2, at: 10)
        tracker.notAnswered(ticket: 2)
        XCTAssertEqual(tracker.known, edge)
    }

    func testSceneThatCouldntGoIsntConfirmedByStrayAnswers() {
        // A dimming change that went twice, answered just now: its late answers can still come.
        sendOwn(nil, ticket: 1, at: 0)
        answer(1, at: 0.1, chosen: nil)
        // The scene couldn't be sent at all, then the dimming's two stray answers arrive.
        sendOwn(edge, ticket: 2, at: 0.5, previousTries: 2)
        tracker.notAnswered(ticket: 2)
        answer(2, at: 0.6, chosen: edge)
        answer(2, at: 0.7, first: false, chosen: edge)
        XCTAssertNil(tracker.known)
    }

    func testChangeElsewhereWhileOwnWaitsShowsInItsReadBack() {
        // Pushes aren't taken while a dimming change waits: another device's scene at another
        // speed shows only in the read-back.
        confirm(edge, ticket: 1, at: 0)
        sendOwn(nil, ticket: 2, at: 10)
        answer(2, at: 10.1, chosen: edge)
        tracker.readBack(ticket: 2, asSent: true, read: pilot(speed: 150, dimming: 40),
                         before: shown(dimming: 40),
                         sent: ["dimming"], at: at(10.5))
        XCTAssertNil(tracker.known)
    }

    func testReadBackAsShownKeepsTheScene() {
        confirm(edge, ticket: 1, at: 0)
        sendOwn(nil, ticket: 2, at: 10)
        answer(2, at: 10.1, chosen: edge)
        tracker.readBack(ticket: 2, asSent: true, read: pilot(dimming: 40),
                         before: shown(dimming: 40),
                         sent: ["dimming"], at: at(10.5))
        XCTAssertEqual(tracker.known, edge)
    }

    func testSceneStartReadBackAtTheBulbsOwnSpeedKeepsTheScene() {
        // Slow played at 150; Edge is started without a speed and the bulb plays it at 100.
        confirm(slow, ticket: 1, at: 0)
        sendOwn(edge, ticket: 2, at: 10)
        answer(2, at: 10.1, chosen: edge)
        tracker.readBack(ticket: 2, asSent: true, read: pilot(speed: 100),
                         before: shown(speed: 150),
                         sent: ["sceneId"], at: at(10.5))
        XCTAssertEqual(tracker.known, edge)
    }

    // MARK: Pushes and reads

    func testAnotherDevicesPushMakesItUnknown() {
        sendOwn(edge, ticket: 1, at: 0, fade: 1000)
        answer(1, at: 0.1, chosen: edge)
        tracker.readBack(ticket: 1, asSent: true, at: at(0.5)) // its echo until 0.5 + 1 + 3
        tracker.push(pilot(), controls: shown(), at: at(4.6))
        XCTAssertNil(tracker.known)
    }

    func testOwnEchoInsideWindowKeepsIt() {
        sendOwn(edge, ticket: 1, at: 0, fade: 1000)
        answer(1, at: 0.1, chosen: edge)
        tracker.readBack(ticket: 1, asSent: true, at: at(0.5))
        tracker.push(pilot(), controls: shown(), at: at(4.4)) // its fade's end, with a moment over
        XCTAssertEqual(tracker.known, edge)
    }

    func testPushWhileBusyIgnored() {
        confirm(edge, ticket: 1, at: 0)
        tracker.push(pilot(), controls: shown(busy: true), at: at(30))
        XCTAssertEqual(tracker.known, edge)
    }

    func testReadThatDiffersMakesItUnknown() {
        confirm(edge, ticket: 1, at: 0)
        tracker.readSent(quiet: false)
        XCTAssertFalse(tracker.read(pilot(), controls: shown(), at: at(10)), "as shown, asked for")
        XCTAssertEqual(tracker.known, edge)
        tracker.readSent(quiet: false)
        tracker.read(pilot(dimming: 40), controls: shown(), at: at(20))
        XCTAssertNil(tracker.known)
    }

    func testReadWithoutLiveUpdatesMakesItUnknown() {
        // Another device's scene alike in speed and brightness wouldn't show: a read can't say.
        confirm(edge, ticket: 1, at: 0)
        tracker.read(pilot(), controls: shown(pushesUnseen: true), at: at(10))
        XCTAssertNil(tracker.known)
    }

    func testQuietReadsAfterRefusalDontCompare() {
        confirm(edge, ticket: 1, at: 0)
        // Dimming to 40 refused: the controls show 40 until the read puts them right.
        sendOwn(nil, ticket: 2, at: 10)
        tracker.pilotRefused(ticket: 2)
        XCTAssertEqual(tracker.known, edge, "the refused change didn't send a scene")
        XCTAssertTrue(tracker.read(pilot(dimming: 100), controls: shown(dimming: 40), at: at(10.5)))
        XCTAssertEqual(tracker.known, edge)
        // The next one compares again.
        tracker.read(pilot(dimming: 100), controls: shown(dimming: 40), at: at(20))
        XCTAssertNil(tracker.known)
    }

    func testQuietReadNotAfterRefusalCompares() {
        confirm(edge, ticket: 1, at: 0)
        tracker.readSent(quiet: true)
        XCTAssertTrue(tracker.read(pilot(dimming: 40), controls: shown(), at: at(10)))
        XCTAssertNil(tracker.known)
    }

    func testRefusalReadsEndWithTheReads() {
        // Refused, then the reads aren't coming (a fresh connection's read): that read compares.
        confirm(edge, ticket: 1, at: 0)
        sendOwn(nil, ticket: 2, at: 10)
        tracker.pilotRefused(ticket: 2)
        tracker.readsCancelled()
        XCTAssertEqual(tracker.refusalReads, 0)
        XCTAssertFalse(tracker.read(pilot(dimming: 100), controls: shown(dimming: 40), at: at(11)))
        XCTAssertNil(tracker.known)
    }

    func testConsoleReadOwedDoesntCompare() {
        confirm(edge, ticket: 1, at: 0)
        tracker.refusalReadOwed()
        tracker.readSent(quiet: true)
        XCTAssertTrue(tracker.read(pilot(speed: 150), controls: shown(), at: at(10)))
        XCTAssertEqual(tracker.known, edge)
    }

    // MARK: Pushes missed

    func testTimeInTheBackgroundMakesItUnknown() {
        confirm(edge, ticket: 1, at: 0)
        tracker.enteredBackground(at: at(10))
        XCTAssertFalse(tracker.awake(at: at(11)))
        XCTAssertFalse(tracker.awake(at: at(12)))
        XCTAssertEqual(tracker.known, edge, "awake each second")
        XCTAssertTrue(tracker.awake(at: at(16)),
                      "suspended for 4 s: said, for the light's parts too")
        XCTAssertNil(tracker.known)
    }

    func testForegroundEndsTheTicks() {
        confirm(edge, ticket: 1, at: 0)
        tracker.enteredBackground(at: at(10))
        tracker.awake(at: at(11))
        tracker.leftBackground()
        XCTAssertFalse(tracker.awake(at: at(60)))
        XCTAssertEqual(tracker.known, edge)
    }

    func testOwnSendStillAwaitedConfirmsAfterPushesMissed() {
        sendOwn(edge, ticket: 1, at: 0)
        tracker.pushesMissed()
        answer(1, at: 0.2, chosen: edge)
        XCTAssertEqual(tracker.known, edge)
    }

    func testLiveUpdatesOffMakesItUnknown() {
        confirm(edge, ticket: 1, at: 0)
        tracker.liveUpdatesStopped(wasOn: false)
        XCTAssertEqual(tracker.known, edge, "weren't on: nothing changes")
        tracker.liveUpdatesStopped(wasOn: true)
        XCTAssertNil(tracker.known)
    }

    // MARK: Elsewhere

    func testChoosingAnotherBulb() {
        // Confirmed with live updates never on (so none went off): still not the new bulb's.
        confirm(edge, ticket: 1, at: 0)
        tracker.connecting()
        XCTAssertNil(tracker.known)
        // A send awaited isn't confirmed by the new connection's answer.
        sendOwn(edge, ticket: 2, at: 10)
        tracker.connecting()
        answer(2, at: 10.2, chosen: edge)
        XCTAssertNil(tracker.known)
    }

    func testLightShowCueMakesItUnknown() {
        confirm(edge, ticket: 1, at: 0)
        tracker.lightShowCue(setsLight: true, fade: nil, at: at(10))
        XCTAssertNil(tracker.known)
    }

    func testLightShowCueOfDimmingKeepsSceneButEchoes() {
        confirm(edge, ticket: 1, at: 0)
        tracker.lightShowCue(setsLight: false, fade: 0, at: at(10))
        XCTAssertEqual(tracker.known, edge, "the same scene plays, dimmer")
        tracker.push(pilot(dimming: 50), controls: shown(), at: at(12)) // the cue's own
        XCTAssertEqual(tracker.known, edge)
        tracker.push(pilot(dimming: 50), controls: shown(dimming: 50), at: at(13.5))
        XCTAssertNil(tracker.known)
    }

    func testLightShowCuesAnswerDoesntConfirmAScene() {
        // The scene's change is dropped for the show; the cue's answer can't be told from its.
        sendOwn(edge, ticket: 1, at: 0)
        tracker.lightShowCue(setsLight: false, fade: 0, at: at(0.3))
        tracker.pilotWentOut(at: at(0.3))
        answer(1, at: 0.4, chosen: edge)
        XCTAssertNil(tracker.known)
    }

    func testConsoleChangeMakesItUnknown() {
        confirm(edge, ticket: 1, at: 0)
        tracker.consoleSetsLight()
        XCTAssertNil(tracker.known)
        // Nor does an own send awaited at the time count.
        sendOwn(edge, ticket: 2, at: 10)
        tracker.consoleSetsLight()
        answer(2, at: 10.2, chosen: edge)
        XCTAssertNil(tracker.known)
    }

    // MARK: Speed

    func testEditedSceneJudgedByTheCopySent() {
        confirm(slow, ticket: 1, at: 0)
        // Edited in the library since: the bulb still plays the copy sent.
        var edited = slow
        edited.steps = edge.steps
        tracker.customSceneChosen(edited.id) // the same scene
        XCTAssertEqual(tracker.known, slow)
        XCTAssertEqual(tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom).speed,
                       200)
        // Started again as edited: judged by that, and not known until it's answered.
        let (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom,
                                                 starting: edited, withScene: true)
        XCTAssertEqual(speed, 150)
        XCTAssertEqual(held, SceneTracker.Hold.flashes(edited))
        sendOwn(edited, ticket: 2, at: 10)
        XCTAssertNil(tracker.known)
        answer(2, at: 10.1, chosen: edited)
        XCTAssertEqual(tracker.known, edited)
        XCTAssertEqual(tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom).speed,
                       150)
    }

    func testKnownSceneHeldBelowFlashing() {
        confirm(edge, ticket: 1, at: 0)
        let (speed, held) = tracker.allowedSpeed(200, current: 100, sceneId: Scenes.inlineCustom)
        XCTAssertEqual(speed, 150, "the fastest that doesn't flash")
        XCTAssertEqual(held, SceneTracker.Hold.flashes(edge))
        XCTAssertNil(tracker.allowedSpeed(140, current: 100, sceneId: Scenes.inlineCustom).held)
    }

    func testStoredAndUnknownScenesOnlyEqualOrSlower() {
        let stored = 256
        let cases: [(Int, SceneTracker.Hold)] = [(stored, .storedScene),
                                                 (Scenes.inlineCustom, .unknownScene)]
        for (sceneId, hold) in cases {
            let faster = tracker.allowedSpeed(150, current: 100, sceneId: sceneId)
            XCTAssertEqual(faster.speed, 100)
            XCTAssertEqual(faster.held, hold)
            XCTAssertEqual(tracker.allowedSpeed(100, current: 100, sceneId: sceneId).speed, 100)
            XCTAssertNil(tracker.allowedSpeed(100, current: 100, sceneId: sceneId).held)
            XCTAssertEqual(tracker.allowedSpeed(60, current: 100, sceneId: sceneId).speed, 60)
            XCTAssertNil(tracker.allowedSpeed(60, current: 100, sceneId: sceneId).held)
        }
        // Started with the speed (asked about where it's started): as asked.
        XCTAssertEqual(tracker.allowedSpeed(150, current: 100, sceneId: stored, withScene: true)
                           .speed, 150)
        // A built-in scene plays as its firmware has it.
        XCTAssertEqual(tracker.allowedSpeed(200, current: 100, sceneId: 4).speed, 200)
    }
}
