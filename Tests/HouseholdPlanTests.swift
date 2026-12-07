import XCTest

/// The household catch-up (HouseholdPlan, which CloudLibrary carries out with CloudKit), played
/// out device by device: what each one writes, and what it does with what it has on following.
final class HouseholdPlanTests: XCTestCase {
    private typealias Plan = HouseholdPlan

    /// Alice's household, and Bob's.
    private let alice = HouseholdPlan.Zone(zoneName: "Library", ownerName: "_alice")
    private let bob = HouseholdPlan.Zone(zoneName: "Library-B", ownerName: "_bob")
    /// The account's first own library, and one made on leaving a household.
    private let first = HouseholdPlan.Home.own("Library")
    private let copy = HouseholdPlan.Home.own("Library-X")

    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func at(_ home: Plan.Home, _ epoch: Int) -> Plan.Base {
        Plan.Base(home: home, epoch: epoch)
    }

    /// An item as synced: unchanged since, unless said otherwise.
    private func synced(order: Double = 0, was: Double? = nil, modified: Date? = nil,
                        server: Date? = nil,
                        unsent: Bool = false, edited: Bool = false) -> Plan.Here {
        let when = modified ?? t0.addingTimeInterval(-day)
        return Plan.Here(order: order, synced: Plan.Synced(edited: edited, order: was ?? order,
                                                           modified: when, orderModified: when,
                                                            unsent: unsent, serverModified: server))
    }

    /// What a device picks to take along, by the plan.
    private func picks(_ plan: Plan.Follow?, _ here: [String: Plan.Here],
                       known: Bool = true) -> [String: Plan.Pick] {
        guard let plan else { return [:] }
        return Plan.carried(here, known: known, all: plan.all, after: plan.after, now: t0)
    }

    /// The account joins Alice's household from where it is (`state`), chosen on
    /// a device at `base`.
    private func join(_ state: Plan.State, adding: Bool, from base: Plan.Base?,
                      fetchedAsOf: Date? = nil,
                      household: Plan.Zone? = nil) -> (Plan.State, Plan.JoinIntent) {
        let intent = Plan.JoinIntent(household: household ?? alice, addMine: adding,
                                     epoch: state.epoch)
        return (Plan.joined(state, by: intent, base: base, fetchedAsOf: fetchedAsOf, now: t0),
                intent)
    }

    private func leave(_ state: Plan.State, keep: Bool, from base: Plan.Base?,
                       fetchedAsOf: Date? = nil,
                       writer: UUID = UUID()) throws -> Plan.State {
        try XCTUnwrap(Plan.left(state, keep: keep, to: "Library-X", writer: writer, base: base,
                                fetchedAsOf: fetchedAsOf, now: t0))
    }

    /// The account's own first library, as a first launch writes it.
    private var start: Plan.State { Plan.first(base: nil, zones: []) }

    // MARK: Joining

    func testJoinAddingWithAFollowerOnline() {
        let (joined, intent) = join(start, adding: true, from: at(first, 1), fetchedAsOf: t0)
        XCTAssertEqual(joined.epoch, 2)
        XCTAssertEqual(joined.home, .household(alice))
        XCTAssertEqual(joined.previous, first)
        XCTAssertTrue(joined.carry)
        XCTAssertFalse(joined.seeded)
        XCTAssertEqual(joined.discardEpoch, 0)
        XCTAssertEqual(joined.prevAsOf, t0)
        XCTAssertEqual(joined.writer, intent.id)
        XCTAssertEqual(joined.changedAt, t0)
        XCTAssertEqual(joined.left, [])

        // The one that chose brings everything, and says so once it's gone up.
        let chose = Plan.follow(joined, base: at(first, 1), chooser: true, arrival: nil,
                                fetchedAsOf: t0)
        XCTAssertEqual(chose, Plan.Follow(action: .merge, all: true, after: t0,
                                          seeding: Plan.Seeding(epoch: 2, asOf: t0)))

        // So does a follower online meanwhile (up to date with the library first), as
        // of its own time.
        let mine = t0.addingTimeInterval(-60)
        XCTAssertEqual(Plan.step(joined, base: at(first, 1), verify: false, wasRemoved: false,
                                 firstRead: false, seeded: true),
                       .follow(prefetch: true))
        let followed = Plan.follow(joined, base: at(first, 1), chooser: false, arrival: nil,
                                   fetchedAsOf: mine)
        XCTAssertEqual(followed, Plan.Follow(action: .merge, all: true, after: t0,
                                             seeding: Plan.Seeding(epoch: 2, asOf: mine)))
        let here = ["Preset.a": synced(), "Preset.b": synced(unsent: true)]
        // (Unchanged ones keep the old library's times, so a newer version elsewhere wins.)
        XCTAssertEqual(picks(followed, here),
                       ["Preset.a": Plan.Pick(modified: t0.addingTimeInterval(-day),
                                              orderModified: t0.addingTimeInterval(-day)),
                        "Preset.b": Plan.Pick(modified: t0.addingTimeInterval(-day),
                                              orderModified: t0.addingTimeInterval(-day))])

        // Nothing's tidied until they've all gone up; then the first library goes.
        XCTAssertFalse(Plan.mayTidy(joined))
        let seeded = Plan.marked(joined, epoch: 2, asOf: t0, late: false)
        XCTAssertEqual(seeded?.seeded, true)
        XCTAssertEqual(seeded?.prevAsOf, t0)
        XCTAssertNil(seeded?.seededLate)
        XCTAssertEqual(seeded?.left, [])
        if let seeded {
            XCTAssertEqual(Plan.oldLibraries(seeded, in: ["Library", "Control"]), ["Library"])
        }
        // A second device saying so finds it said.
        if let seeded { XCTAssertNil(Plan.marked(seeded, epoch: 2, asOf: mine, late: false)) }
    }

    func testJoinAddingWithAFollowerOfflineForAWeek() throws {
        let (joined, _) = join(start, adding: true, from: at(first, 1), fetchedAsOf: t0)
        // While its items are still to be brought, an offline follower is exempt from the deadline:
        // it has them, and brings them all when it's back.
        XCTAssertNil(Plan.overdueMark(joined, base: at(first, 1), seeding: nil,
                                      now: t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(Plan.follow(joined, base: at(first, 1), chooser: false, arrival: nil,
                                   fetchedAsOf: nil),
                       Plan.Follow(action: .merge, all: true, after: t0,
                                   seeding: Plan.Seeding(epoch: 2, asOf: nil)))

        // Brought already by the one that chose: back a week later, only what's
        // newer than its time.
        let seeded = try XCTUnwrap(Plan.marked(joined, epoch: 2, asOf: t0, late: false))
        XCTAssertEqual(Plan.step(seeded, base: at(first, 1), verify: false, wasRemoved: false,
                                 firstRead: true, seeded: true),
                       .follow(prefetch: false))
        let plan = Plan.follow(seeded, base: at(first, 1), chooser: false, arrival: nil,
                               fetchedAsOf: t0.addingTimeInterval(-day))
        XCTAssertEqual(plan, Plan.Follow(action: .merge, all: false, after: t0))
        let here = [
            "Preset.old": synced(server: t0.addingTimeInterval(-60)), // the one that chose had it
            // synced here after its last fetch
            "Preset.late": synced(server: t0.addingTimeInterval(60)),
            "Preset.unsent": synced(unsent: true),
            "Preset.new": Plan.Here(order: 3),
        ]
        XCTAssertEqual(Set(picks(plan, here).keys), ["Preset.late", "Preset.unsent", "Preset.new"])
        XCTAssertEqual(picks(plan, here)["Preset.new"], Plan.Pick(modified: t0))
    }

    func testJoinReplacing() {
        let (joined, intent) = join(start, adding: false, from: at(first, 1), fetchedAsOf: t0)
        XCTAssertFalse(joined.carry)
        XCTAssertTrue(joined.seeded)
        XCTAssertEqual(joined.discardEpoch, 2)
        XCTAssertTrue(Plan.mayTidy(joined))

        // Here: what's here goes.
        XCTAssertEqual(Plan.joinStep(intent, state: joined, zones: [alice]), .chosen)
        XCTAssertEqual(Plan.follow(joined, base: at(first, 1), chooser: true, arrival: nil,
                                   fetchedAsOf: t0), Plan.Follow(action: .replace))

        // Elsewhere, online or back after a week: asked about what hadn't gone up; with none,
        // the household's library is taken as it is.
        let plan = Plan.follow(joined, base: at(first, 1), chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(plan, Plan.Follow(action: .ask))
        XCTAssertEqual(Plan.step(joined, base: at(first, 1), verify: false, wasRemoved: false,
                                 firstRead: false, seeded: true),
                       .follow(prefetch: false))
        XCTAssertEqual(
            Set(picks(plan, ["Preset.a": synced(), "Preset.b": synced(edited: true)]).keys),
            ["Preset.b"])
        XCTAssertEqual(picks(plan, ["Preset.a": synced()]), [:])
    }

    func testJoiningAnotherHouseholdLeavesTheFirstOnceBrought() throws {
        let inBob = Plan.State(epoch: 3, home: .household(bob), previous: first)
        // Replacing: Bob's is left straight away.
        XCTAssertEqual(join(inBob, adding: false, from: at(.household(bob), 3)).0.left, [bob])
        // Adding: read from until its items are brought, then left.
        let (adding, _) = join(inBob, adding: true, from: at(.household(bob), 3))
        XCTAssertEqual(adding.left, [])
        XCTAssertEqual(Plan.leaving(adding), [bob])
        XCTAssertNil(Plan.stray(adding, zones: [alice, bob], joining: nil))
        XCTAssertEqual(Plan.toLeave(adding, zones: [alice, bob]), [])
        let seeded = try XCTUnwrap(Plan.marked(adding, epoch: 4, asOf: t0, late: false))
        XCTAssertEqual(seeded.left, [bob])
        XCTAssertEqual(Plan.toLeave(seeded, zones: [alice, bob]), [bob])
        // (Not left if it's been joined again before the leave gets to it.)
        XCTAssertFalse(Plan.stillLeft(bob,
                                      Plan.State(epoch: 5, home: .household(bob), left: [bob])))
    }

    // MARK: Leaving

    /// In Alice's household at epoch 2, its items brought.
    private var inAlice: Plan.State {
        Plan.State(epoch: 2, home: .household(alice), previous: first)
    }

    func testLeaveKeepingACopy() throws {
        let writer = UUID()
        let left = try leave(inAlice, keep: true, from: at(.household(alice), 2), fetchedAsOf: t0,
                             writer: writer)
        XCTAssertEqual(left.epoch, 3)
        XCTAssertEqual(left.home, copy)
        XCTAssertEqual(left.previous, .household(alice))
        XCTAssertTrue(left.carry)
        XCTAssertFalse(left.seeded)
        XCTAssertEqual(left.prevAsOf, t0)
        XCTAssertEqual(left.writer, writer)
        // Still read from: not left until the copy's brought.
        XCTAssertEqual(left.left, [])
        XCTAssertEqual(Plan.leaving(left), [alice])
        XCTAssertFalse(Plan.mayTidy(left))

        XCTAssertEqual(Plan.chose(Plan.LeaveIntent(id: writer, epoch: 2), state: left), true)
        XCTAssertNil(Plan.chose(Plan.LeaveIntent(id: writer, epoch: 2), state: inAlice))
        XCTAssertEqual(Plan.follow(left, base: at(.household(alice), 2), chooser: true,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge, all: true, after: t0,
                                   seeding: Plan.Seeding(epoch: 3, asOf: t0)))

        // Followers bring all they have, with unsent items or without.
        for here in [["Preset.a": synced(), "Preset.b": synced(unsent: true)],
                     ["Preset.a": synced()]] {
            let plan = Plan.follow(left, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0)
            XCTAssertEqual(plan?.action, .merge)
            XCTAssertEqual(Set(picks(plan, here).keys), Set(here.keys))
        }

        // Brought: Alice's is left, and the first library tidied.
        let seeded = try XCTUnwrap(Plan.marked(left, epoch: 3, asOf: t0, late: false))
        XCTAssertEqual(seeded.left, [alice])
        XCTAssertEqual(Plan.oldLibraries(seeded, in: ["Library", "Library-X"]), ["Library"])
    }

    func testLeaveStartingFresh() throws {
        let left = try leave(inAlice, keep: false, from: at(.household(alice), 2), fetchedAsOf: t0)
        XCTAssertFalse(left.carry)
        XCTAssertTrue(left.seeded)
        XCTAssertEqual(left.discardEpoch, 3)
        XCTAssertEqual(left.left, [alice])
        XCTAssertEqual(Plan.toLeave(left, zones: [alice]), [alice])
        XCTAssertEqual(Plan.oldLibraries(left, in: ["Library", "Library-X"]), ["Library"])

        XCTAssertEqual(Plan.follow(left, base: at(.household(alice), 2), chooser: true,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .replace))
        // A follower with unsent items is asked about them; one without takes the new
        // library as it is.
        let plan = Plan.follow(left, base: at(.household(alice), 2), chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(plan, Plan.Follow(action: .ask))
        XCTAssertEqual(
            Set(picks(plan, ["Preset.a": synced(), "Preset.b": synced(unsent: true)]).keys),
            ["Preset.b"])
        XCTAssertEqual(picks(plan, ["Preset.a": synced()]), [:])
        XCTAssertEqual(Plan.answered(left), "starting fresh")
    }

    func testLeaveOutOfAHouseholdIsNothing() {
        XCTAssertNil(Plan.left(start, keep: true, to: "Library-X", writer: UUID(), base: nil,
                               fetchedAsOf: nil, now: t0))
    }

    // MARK: Removed

    func testRemovedTwoDevicesAnswerTheFirstWins() throws {
        // The owner removed the account: every device in it is asked.
        XCTAssertTrue(Plan.removed(inAlice, zones: []))
        XCTAssertFalse(Plan.removed(inAlice, zones: [alice]))
        XCTAssertFalse(Plan.removed(start, zones: []))

        // The iPhone answers Keep and its save lands first; the iPad answered Start Fresh, and
        // its save is told the state changed. The iPad then follows the iPhone's answer.
        let phone = UUID(), pad = UUID()
        let kept = try leave(inAlice, keep: true, from: at(.household(alice), 2), fetchedAsOf: t0,
                             writer: phone)
        XCTAssertEqual(Plan.chose(Plan.LeaveIntent(id: pad, epoch: 2), state: kept), false)
        XCTAssertEqual(Plan.step(kept, base: at(.household(alice), 2), verify: false,
                                 wasRemoved: true, firstRead: false, seeded: true),
                       .follow(prefetch: true))
        let padPlan = Plan.follow(kept, base: at(.household(alice), 2), chooser: false,
                                  arrival: nil, fetchedAsOf: t0.addingTimeInterval(-5))
        XCTAssertEqual(padPlan, Plan.Follow(action: .merge, all: true, after: t0,
                                            seeding: Plan.Seeding(epoch: 3,
                                                                  asOf: t0.addingTimeInterval(-5))))
        XCTAssertEqual(Plan.answered(kept), "keeping a copy")
        // Its reply lost, the iPhone still knows it chose.
        XCTAssertEqual(Plan.chose(Plan.LeaveIntent(id: phone, epoch: 2), state: kept), true)

        // The other way round: Start Fresh first, and the iPad (Keep) asks about
        // what hadn't gone up.
        let fresh = try leave(inAlice, keep: false, from: at(.household(alice), 2), fetchedAsOf: t0,
                              writer: phone)
        XCTAssertEqual(Plan.chose(Plan.LeaveIntent(id: pad, epoch: 2), state: fresh), false)
        XCTAssertEqual(Plan.follow(fresh, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .ask))
        XCTAssertEqual(Plan.answered(fresh), "starting fresh")
    }

    func testRemovedAnsweredOnADeviceThatWasNeverInIt() throws {
        // The Mac stayed in the own library while the account joined on the iPhone: it has no
        // time for Alice's library, so followers bring all of theirs.
        let joined = join(start, adding: true, from: at(first, 1), fetchedAsOf: t0).0
        let inIt = try XCTUnwrap(Plan.marked(joined, epoch: 2, asOf: t0, late: false))
        XCTAssertFalse(Plan.atHome(at(first, 1), inIt))
        let kept = try leave(inIt, keep: true, from: at(first, 1), fetchedAsOf: t0)
        XCTAssertNil(kept.prevAsOf)
        XCTAssertEqual(Plan.follow(kept, base: at(first, 1), chooser: true, arrival: nil,
                                   fetchedAsOf: t0),
                       Plan.Follow(action: .merge))
        // The iPad, which was in it, brings it all.
        XCTAssertEqual(Plan.follow(kept, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge, all: true,
                                   seeding: Plan.Seeding(epoch: 3, asOf: t0)))
    }

    // MARK: Away across several changes

    func testAwayAcrossSeveralChangesByDiscardEpoch() throws {
        let away = at(first, 1)
        let here = ["Preset.a": synced(), "Preset.b": synced(unsent: true)]

        // Joined adding, then left keeping a copy: nothing was dropped, so what hadn't
        // gone up is added.
        let joined =
            try XCTUnwrap(Plan.marked(join(start, adding: true, from: away, fetchedAsOf: t0).0,
                                      epoch: 2, asOf: t0, late: false))
        let kept = try XCTUnwrap(Plan.marked(try leave(joined, keep: true,
                                                       from: at(.household(alice), 2),
                                                       fetchedAsOf: t0),
                                             epoch: 3, asOf: t0, late: false))
        let plan = Plan.follow(kept, base: away, chooser: false, arrival: nil, fetchedAsOf: t0)
        XCTAssertEqual(plan, Plan.Follow(action: .merge))
        XCTAssertEqual(Set(picks(plan, here).keys), ["Preset.b"])
        // (One that was in Alice's, a step behind: what hadn't gone up, and what's newer
        // than the copy's time.)
        XCTAssertEqual(Plan.follow(kept, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge, after: t0))

        // Joined replacing, then removed and answered Start Fresh: the first library's items
        // were dropped on the way, so it asks.
        let replaced = join(start, adding: false, from: at(first, 1)).0
        let fresh = try leave(replaced, keep: false, from: at(.household(alice), 2))
        XCTAssertEqual(fresh.discardEpoch, 3)
        XCTAssertEqual(Plan.follow(fresh, base: away, chooser: false, arrival: nil,
                                   fetchedAsOf: t0)?.action, .ask)

        // Joined replacing, then left keeping a copy: the copy carried, but the step before
        // didn't, so the one away since before it asks; one that was in Alice's brings it all.
        let copied = try leave(replaced, keep: true, from: at(.household(alice), 2))
        XCTAssertEqual(copied.discardEpoch, 2)
        XCTAssertEqual(Plan.follow(copied, base: away, chooser: false, arrival: nil,
                                   fetchedAsOf: t0)?.action, .ask)
        let inIt = Plan.follow(copied, base: at(.household(alice), 2), chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(inIt?.action, .merge)
        XCTAssertEqual(inIt?.all, true)

        // The one that chose the copy, having been away for the replacing join, is asked too.
        XCTAssertEqual(Plan.follow(copied, base: away, chooser: true, arrival: nil,
                                   fetchedAsOf: t0)?.action, .ask)
    }

    // MARK: The seeding deadline

    func testSeedingDeadline() throws {
        let left = try leave(inAlice, keep: true, from: at(.household(alice), 2), fetchedAsOf: t0)
        let soon = t0.addingTimeInterval(2 * day), late = t0.addingTimeInterval(3 * day + 60)
        XCTAssertFalse(Plan.seedingOverdue(left, now: soon))
        XCTAssertTrue(Plan.seedingOverdue(left, now: late))

        // Not before the deadline, and never by a device that has them and hasn't followed.
        XCTAssertNil(Plan.overdueMark(left, base: at(copy, 3), seeding: nil, now: soon))
        XCTAssertNil(Plan.overdueMark(left, base: at(.household(alice), 2), seeding: nil,
                                      now: late))
        // One bringing them says they're brought, as of its time (its saves may keep failing).
        let mine = t0.addingTimeInterval(-30)
        XCTAssertEqual(Plan.overdueMark(left, base: at(copy, 3),
                                        seeding: Plan.Seeding(epoch: 3, asOf: mine), now: late),
                       Plan.Mark(asOf: mine, late: false))
        // Any other says it as late. (A Seeding of an earlier epoch is nothing.)
        let mark = Plan.overdueMark(left, base: at(copy, 3),
                                    seeding: Plan.Seeding(epoch: 2, asOf: mine), now: late)
        XCTAssertEqual(mark, Plan.Mark(asOf: t0, late: true))

        let marked = try XCTUnwrap(Plan.marked(left, epoch: 3, asOf: mark?.asOf, late: true))
        XCTAssertTrue(marked.seeded)
        XCTAssertEqual(marked.seededLate, true)
        XCTAssertEqual(marked.left, [alice])
        XCTAssertTrue(Plan.mayTidy(marked))
        XCTAssertNil(Plan.overdueMark(marked, base: at(copy, 3), seeding: nil, now: late))

        // The first device back that has them brings all of them, and rewrites the
        // cut-off as its own.
        let back = t0.addingTimeInterval(-day)
        let firstBack = Plan.follow(marked, base: at(.household(alice), 2), chooser: false,
                                    arrival: nil, fetchedAsOf: back)
        XCTAssertEqual(firstBack, Plan.Follow(action: .merge, all: true, after: t0,
                                              seeding: Plan.Seeding(epoch: 3, asOf: back)))
        let rewritten = try XCTUnwrap(Plan.marked(marked, epoch: 3, asOf: back, late: false))
        XCTAssertNil(rewritten.seededLate)
        XCTAssertEqual(rewritten.prevAsOf, back)
        XCTAssertEqual(rewritten.left, [alice]) // (not listed twice)
        // Those after it bring only what's newer, so what's been deleted in the
        // copy since stays deleted.
        let after = Plan.follow(rewritten, base: at(.household(alice), 2), chooser: false,
                                arrival: nil, fetchedAsOf: back)
        XCTAssertEqual(after, Plan.Follow(action: .merge, all: false, after: back))
        XCTAssertEqual(
            Set(picks(after, ["Preset.gone": synced(server: back.addingTimeInterval(-1))]).keys),
            [])

        // Said again only by one that brought them all, with a time; not twice.
        XCTAssertNil(Plan.marked(rewritten, epoch: 3, asOf: t0, late: false))
        XCTAssertNil(Plan.marked(marked, epoch: 3, asOf: back, late: true))
        XCTAssertNil(Plan.marked(marked, epoch: 3, asOf: nil, late: false))
        XCTAssertNil(Plan.marked(marked, epoch: 4, asOf: back, late: false))
        // One back with no time of its own brings them all, but can't say as of when.
        XCTAssertEqual(Plan.follow(marked, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: nil),
                       Plan.Follow(action: .merge, all: true, after: t0))
    }

    // MARK: prevAsOf

    func testPrevAsOfNilDistantPastAndDistantFuture() {
        let base = at(.household(alice), 2)
        let here = [
            "Preset.fetched": synced(server: t0),
            "Preset.unknown": synced(server: nil), // to be saved afresh: no time
            "Preset.unsent": synced(unsent: true),
        ]
        func brought(_ asOf: Date?) -> Plan.State {
            var state = Plan.State(epoch: 3, home: copy, previous: .household(alice))
            state.prevAsOf = asOf
            return state
        }

        // Nil: the one that brought them had none fetched, so everything comes.
        let none = Plan.follow(brought(nil), base: base, chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(none, Plan.Follow(action: .merge, all: true,
                                         seeding: Plan.Seeding(epoch: 3, asOf: t0)))
        XCTAssertEqual(Set(picks(none, here).keys), Set(here.keys))

        // The distant past: it fetched and there was nothing, so everything with a time is newer.
        let past = Plan.follow(brought(.distantPast), base: base, chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(past, Plan.Follow(action: .merge, after: .distantPast))
        XCTAssertEqual(Set(picks(past, here).keys), ["Preset.fetched", "Preset.unsent"])

        // The distant future (back into one it was put out of, with no time): only
        // what hadn't gone up.
        let future = Plan.follow(brought(.distantFuture), base: base, chooser: false, arrival: nil,
                                 fetchedAsOf: t0)
        XCTAssertEqual(future, Plan.Follow(action: .merge, after: .distantFuture))
        XCTAssertEqual(Set(picks(future, here).keys), ["Preset.unsent"])

        // A device away for more than the one step doesn't go by it at all.
        XCTAssertEqual(Plan.follow(brought(nil), base: at(first, 1), chooser: false, arrival: nil,
                                   fetchedAsOf: t0), Plan.Follow(action: .merge))

        // The time a device says: the newest it has after a whole fetch, never earlier; an
        // empty fetch is the distant past, so nil means never fetched.
        XCTAssertEqual(Plan.fetchedAsOf(was: nil, fetched: nil, newest: nil), .distantPast)
        XCTAssertEqual(Plan.fetchedAsOf(was: nil, fetched: t0, newest: t0.addingTimeInterval(-1)),
                       t0)
        XCTAssertEqual(Plan.fetchedAsOf(was: t0, fetched: nil, newest: t0.addingTimeInterval(-1)),
                       t0)
        XCTAssertEqual(Plan.fetchedAsOf(was: t0, fetched: nil, newest: t0.addingTimeInterval(1)),
                       t0.addingTimeInterval(1))
    }

    // MARK: Back into a household it was put out of

    func testRejoinAfterBeingPutOut() throws {
        // Removed from Alice's (not listed), then invited back and accepted (listed again).
        XCTAssertTrue(Plan.removed(inAlice, zones: []))
        let intent = Plan.JoinIntent(household: alice, addMine: true, epoch: 2)
        XCTAssertEqual(Plan.joinStep(intent, state: inAlice, zones: [alice]), .commit)

        var wasLeft = inAlice
        wasLeft.left = [alice, bob]
        let back = Plan.joined(wasLeft, by: intent, base: at(.household(alice), 2), fetchedAsOf: t0,
                               now: t0)
        XCTAssertEqual(back.home, .household(alice))
        XCTAssertEqual(back.previous, .household(alice))
        XCTAssertTrue(back.seeded) // nothing's brought in full
        XCTAssertEqual(back.prevAsOf, t0)
        XCTAssertEqual(back.left, [bob]) // not one to leave any more
        XCTAssertFalse(Plan.removed(back, zones: [alice]))
        // Chosen where it wasn't up to date with it: only what hadn't gone up.
        XCTAssertEqual(Plan.joined(inAlice, by: intent, base: at(first, 1), fetchedAsOf: t0,
                                   now: t0).prevAsOf, .distantFuture)
        XCTAssertEqual(Plan.joined(inAlice, by: intent, base: at(.household(alice), 2),
                                   fetchedAsOf: nil, now: t0).prevAsOf, .distantFuture)

        // The other devices, asked meanwhile, follow it: what they have that's newer than its time.
        XCTAssertEqual(Plan.step(back, base: at(.household(alice), 2), verify: false,
                                 wasRemoved: true, firstRead: false, seeded: true),
                       .follow(prefetch: false))
        XCTAssertEqual(Plan.follow(back, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge, after: t0))
        XCTAssertEqual(Plan.answered(back), "joining the household again")

        // Back in replacing: the others ask about what hadn't gone up.
        let replacing = Plan.JoinIntent(household: alice, addMine: false, epoch: 2)
        let replaced = Plan.joined(inAlice, by: replacing, base: at(.household(alice), 2),
                                   fetchedAsOf: t0, now: t0)
        XCTAssertEqual(Plan.follow(replaced, base: at(.household(alice), 2), chooser: false,
                                   arrival: nil, fetchedAsOf: t0)?.action, .ask)
        XCTAssertEqual(Plan.follow(replaced, base: at(.household(alice), 2), chooser: true,
                                   arrival: nil, fetchedAsOf: t0)?.action, .replace)
    }

    // MARK: Signing out and in

    func testSignOutAndInAtTheSameEpoch() {
        // Kept what's here, and nothing changed meanwhile: on from where it was.
        XCTAssertEqual(Plan.step(inAlice, base: at(.household(alice), 2), verify: true,
                                 wasRemoved: false, firstRead: true, seeded: true),
                       .resume)
        XCTAssertNil(Plan.follow(inAlice, base: at(.household(alice), 2), chooser: false,
                                 arrival: nil, fetchedAsOf: t0))
        // (Not signed out: what was only noted goes; at launch with
        // iCloud's data deleted, everything.)
        XCTAssertEqual(Plan.step(inAlice, base: at(.household(alice), 2), verify: false,
                                 wasRemoved: false, firstRead: false, seeded: false),
                       .requeue)
        XCTAssertEqual(Plan.step(inAlice, base: at(.household(alice), 2), verify: false,
                                 wasRemoved: false, firstRead: true, seeded: false),
                       .seed)
    }

    func testSignOutAndInAtANewerEpoch() throws {
        // Left keeping a copy on another device meanwhile, and brought: followed
        // with what changed here.
        let kept = try XCTUnwrap(Plan.marked(try leave(inAlice, keep: true,
                                                       from: at(.household(alice), 2),
                                                       fetchedAsOf: t0),
                                             epoch: 3, asOf: t0, late: false))
        XCTAssertEqual(Plan.step(kept, base: at(.household(alice), 2), verify: true,
                                 wasRemoved: false, firstRead: true, seeded: true),
                       .follow(prefetch: false))
        let plan = Plan.follow(kept, base: at(.household(alice), 2), chooser: false, arrival: nil,
                               fetchedAsOf: t0)
        XCTAssertEqual(plan, Plan.Follow(action: .merge, after: t0))
        XCTAssertEqual(
            Set(picks(plan, ["Preset.a": synced(), "Preset.b": synced(edited: true)]).keys),
            ["Preset.b"])
    }

    func testSignedOutRemovingWhatsHereThenBackIn() {
        // Nothing here is known to the account: its own library takes it all, as oldest, so what
        // the account has wins.
        let own = Plan.follow(start, base: nil, chooser: false, arrival: nil, fetchedAsOf: nil)
        XCTAssertEqual(own, Plan.Follow(action: .merge))
        XCTAssertEqual(picks(own, ["Preset.a": Plan.Here(order: 0)], known: false),
                       ["Preset.a": Plan.Pick(modified: .distantPast)])
        // A household asks, unless this device joined it adding, or it was answered
        // as another Apple ID.
        XCTAssertEqual(Plan.follow(inAlice, base: nil, chooser: false, arrival: nil,
                                   fetchedAsOf: nil)?.action, .ask)
        XCTAssertEqual(Plan.follow(inAlice, base: nil, chooser: true, arrival: nil,
                                   fetchedAsOf: nil)?.action, .merge)
        XCTAssertEqual(Plan.follow(inAlice, base: nil, chooser: false, arrival: .merge,
                                   fetchedAsOf: nil)?.action, .merge)
        XCTAssertEqual(Plan.follow(inAlice, base: nil, chooser: false, arrival: .replace,
                                   fetchedAsOf: nil)?.action, .replace)
        XCTAssertEqual(Plan.follow(inAlice, base: nil, chooser: false, arrival: .keepHereOnly,
                                   fetchedAsOf: nil)?.action, .keepHereOnly)
        XCTAssertFalse(Plan.atHome(nil, inAlice))
    }

    // MARK: A household accepted and not joined

    func testStrayAcceptedHousehold() {
        // Accepted on a device that quit before writing the join: every device asks.
        XCTAssertEqual(Plan.stray(start, zones: [alice], joining: nil), alice)
        // Not on the device joining it, nor while its items are still being brought from it.
        XCTAssertNil(Plan.stray(start, zones: [alice], joining: alice))
        let leavingIt = Plan.State(epoch: 3, home: copy, previous: .household(alice), seeded: false)
        XCTAssertNil(Plan.stray(leavingIt, zones: [alice], joining: nil))
        XCTAssertNil(Plan.stray(inAlice, zones: [alice], joining: nil))

        // Declined: left, unless it was joined on another device meanwhile, or
        // is being left anyway.
        XCTAssertTrue(Plan.declineLeaves(alice, start))
        XCTAssertFalse(Plan.declineLeaves(alice, inAlice))
        XCTAssertFalse(Plan.declineLeaves(alice, leavingIt))

        // Joined: as any join, by the device answering.
        let (joined, _) = join(start, adding: true, from: at(first, 1), fetchedAsOf: t0)
        XCTAssertEqual(joined.home, .household(alice))
        XCTAssertNil(Plan.stray(joined, zones: [alice], joining: nil))
    }

    func testAJoinNotedHereAndOvertaken() {
        let intent = Plan.JoinIntent(household: alice, addMine: true, epoch: 1)
        // Not listed after all (the invitation withdrawn).
        XCTAssertEqual(Plan.joinStep(intent, state: start, zones: []), .notListed)
        // Another device joined it first: followed as any change.
        let (other, _) = join(start, adding: false, from: at(first, 1))
        XCTAssertEqual(Plan.joinStep(intent, state: other, zones: [alice]), .joinedElsewhere)
        // Another device went elsewhere: left again here, if it's still listed.
        let (inBob, _) = join(start, adding: false, from: at(first, 1), household: bob)
        XCTAssertEqual(Plan.joinStep(intent, state: inBob, zones: [alice, bob]),
                       .wentElsewhere(leave: true, beingLeft: false))
        XCTAssertEqual(Plan.joinStep(intent, state: inBob, zones: [bob]),
                       .wentElsewhere(leave: false, beingLeft: false))
        // ...unless the state's leaving it anyway (joined it, then left keeping a
        // copy, still being brought).
        let leavingIt = Plan.State(epoch: 3, home: copy, previous: .household(alice), seeded: false)
        XCTAssertEqual(Plan.joinStep(intent, state: leavingIt, zones: [alice]),
                       .wentElsewhere(leave: false, beingLeft: true))
    }

    // MARK: The state written again

    func testStateRecreatedWithTheSameHome() {
        // iCloud's data deleted: the first device to look writes where it is,
        // if that's still listed.
        XCTAssertEqual(Plan.first(base: at(.household(alice), 7), zones: [alice]),
                       Plan.State(epoch: 7, home: .household(alice)))
        XCTAssertEqual(Plan.first(base: at(.household(alice), 7), zones: []),
                       Plan.State(epoch: 1, home: first))
        XCTAssertEqual(Plan.first(base: at(copy, 5), zones: []), Plan.State(epoch: 5, home: copy))
        XCTAssertEqual(Plan.first(base: nil, zones: [alice]), Plan.State(epoch: 1, home: first))

        let recreated = Plan.first(base: at(.household(alice), 7), zones: [alice])
        // A device that was further on in the same library goes on from what it has,
        // unsent work and all.
        XCTAssertEqual(Plan.follow(recreated, base: at(.household(alice), 9), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .resume))
        // One that was behind adds what hadn't gone up (nothing was dropped).
        XCTAssertEqual(Plan.follow(recreated, base: at(.household(alice), 5), chooser: false,
                                   arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge))
        // One further on elsewhere knows nothing of it: as new to it, asked.
        XCTAssertEqual(Plan.follow(recreated, base: at(copy, 8), chooser: false, arrival: nil,
                                   fetchedAsOf: t0),
                       Plan.Follow(action: .ask, reset: true))
        XCTAssertEqual(Plan.follow(Plan.State(epoch: 1, home: first), base: at(copy, 8),
                                   chooser: false, arrival: nil, fetchedAsOf: t0),
                       Plan.Follow(action: .merge, reset: true))
        // The one that wrote it is there already.
        XCTAssertEqual(Plan.step(recreated, base: at(.household(alice), 7), verify: false,
                                 wasRemoved: false, firstRead: true, seeded: true),
                       .requeue)
    }

    // MARK: Formats

    func testANewerFormatStops() throws {
        XCTAssertTrue(Plan.readable(start))
        var newer = start
        newer.format = Plan.State.current + 1
        XCTAssertFalse(Plan.readable(newer))

        // A newer build's record decodes (its new fields ignored), so it's the
        // format that stops it.
        let json = #"{"epoch":4,"home":{"own":{"_0":"Library-X"}},"carry":true,"seeded":true,"discardEpoch":0,"left":[],"format":2,"later":true}"#
        let state = try JSONDecoder().decode(Plan.State.self, from: Data(json.utf8))
        XCTAssertEqual(state.home, copy)
        XCTAssertFalse(Plan.readable(state))
    }

    /// The state's form, which every build reads (its `format` says when that changes).
    func testStateEncoding() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(first), as: UTF8.self),
                       #"{"own":{"_0":"Library"}}"#)
        XCTAssertEqual(String(decoding: try encoder.encode(Plan.Home.household(alice)),
                              as: UTF8.self),
                       #"{"household":{"_0":{"ownerName":"_alice","zoneName":"Library"}}}"#)
        let state = try leave(inAlice, keep: true, from: nil)
        XCTAssertEqual(try JSONDecoder().decode(Plan.State.self, from: encoder.encode(state)),
                       state)
        XCTAssertEqual(String(decoding: try encoder.encode(Plan.AccountChoice.keepHereOnly),
                              as: UTF8.self), #""keepHereOnly""#)
    }

    // MARK: Tidying

    func testTidyZoneSelection() {
        let fresh = Plan.State(epoch: 3, home: copy, previous: .household(alice), carry: false)
        let zones = ["Library", "Library-X", "Library-Y", "Control", "Other"]
        // Only library zones, never the one in use, nor the Control zone.
        XCTAssertEqual(Plan.oldLibraries(fresh, in: zones), ["Library", "Library-Y"])
        // In a household, every own library is old.
        XCTAssertEqual(Plan.oldLibraries(inAlice, in: zones), ["Library", "Library-X", "Library-Y"])
        // Not before any join or leave, nor while the last library's items are still being brought.
        XCTAssertEqual(Plan.oldLibraries(start, in: zones), [])
        XCTAssertEqual(Plan.oldLibraries(Plan.State(epoch: 3, home: copy, previous: first,
                                                    seeded: false), in: zones), [])
        // One shared with others (or not known not to be) is skipped: deleting it
        // would end their household.
        XCTAssertFalse(Plan.mayDelete(sharedWithOthers: true))
        XCTAssertFalse(Plan.mayDelete(sharedWithOthers: nil))
        XCTAssertTrue(Plan.mayDelete(sharedWithOthers: false))
    }

    // MARK: What's carried

    func testCarriedSelection() {
        let here = [
            "Preset.held": Plan.Here(order: 0, held: t0.addingTimeInterval(-5)),
            "Preset.new": Plan.Here(order: 1),
            "Preset.edited": synced(edited: true),
            "Preset.moved": synced(order: 2, was: 1),
            "Preset.same": synced(),
        ]
        let old = t0.addingTimeInterval(-day)
        let changed: [String: Plan.Pick] = [
            "Preset.held": Plan.Pick(modified: t0.addingTimeInterval(-5)),
            "Preset.new": Plan.Pick(modified: t0),
            "Preset.edited": Plan.Pick(modified: t0, orderModified: old),
            // Only moved: its content keeps its own older time.
            "Preset.moved": Plan.Pick(modified: old, orderModified: t0),
        ]
        XCTAssertEqual(Plan.carried(here, known: true, all: false, after: nil, now: t0), changed)
        var all = changed
        all["Preset.same"] = Plan.Pick(modified: old, orderModified: old)
        XCTAssertEqual(Plan.carried(here, known: true, all: true, after: nil, now: t0), all)
        // With no library yet, everything as oldest (held ones keep their time).
        XCTAssertEqual(Plan.carried(here, known: false, all: false, after: nil,
                                    now: t0)["Preset.edited"], Plan.Pick(modified: .distantPast))
        XCTAssertEqual(
            Plan.carried(here, known: false, all: false, after: nil, now: t0)["Preset.held"],
            Plan.Pick(modified: t0.addingTimeInterval(-5)))
    }

    func testAtHome() {
        XCTAssertFalse(Plan.atHome(nil, nil))
        XCTAssertTrue(Plan.atHome(at(first, 1), nil)) // not read yet: its own first one is
        XCTAssertTrue(Plan.atHome(at(.household(alice), 2), inAlice))
        XCTAssertFalse(Plan.atHome(at(.household(alice), 1), inAlice))
    }
}
