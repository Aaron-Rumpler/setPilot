import Foundation

/// What iCloud sync's households decide (CloudLibrary, in builds with `WIZ_ICLOUD`), apart from
/// CloudKit: from the account's state, this device's base, the households listed and what's
/// here, what to do. CloudLibrary reads and writes iCloud and carries it out; here it's plain
/// values (zones by name), so the tests can play the scenarios out without an account, in every
/// build.
enum HouseholdPlan {
    /// A household's zone in the shared database: its name, and its owner's.
    struct Zone: Codable, Hashable {
        var zoneName: String
        var ownerName: String
    }

    /// A library: the account's own (a zone of its private database, by name), or a household's.
    enum Home: Codable, Hashable {
        case own(String)
        case household(Zone)
    }

    /// A library as of one epoch of the account (what a device's library is synced with).
    struct Base: Codable, Equatable {
        var home: Home
        var epoch: Int
    }

    /// Where the account's library is: one record in a zone of its own in the private database
    /// (Control), the only thing its devices coordinate through. Every join or leave is one
    /// save of it over the version read (so of two devices, the first wins and the other
    /// follows), and says all a device needs however long it was away: it compares its own
    /// base with this, and never needs what happened in between.
    struct State: Codable, Equatable {
        /// One more with every join or leave.
        var epoch: Int
        var home: Home
        /// The library before this one.
        var previous: Home? = nil
        /// The last library's items come along (joined adding, or left keeping a copy); not
        /// (joined replacing, or left starting fresh).
        var carry = true
        /// They've gone up, from a device that had them. Until then every device that has
        /// them brings all of them (the one that chose may never get to).
        var seeded = true
        /// They were taken as brought at the deadline (seedingOverdue), not brought: the first
        /// device that has them brings all of them, and says so (marked), clearing this.
        /// (None: brought, or not yet.)
        var seededLate: Bool? = nil
        /// The latest epoch that didn't carry. A device whose base is older may have items that
        /// were left behind then: it asks about them, rather than adding them.
        var discardEpoch = 0
        /// The newest change (iCloud's time) the device that brought the items had of the last
        /// library: the others bring what they have that's newer. (None: it had none of it
        /// fetched, so they bring all of it.)
        var prevAsOf: Date? = nil
        /// Households the account has left: any of its devices leaves one still listed. (One
        /// whose items are still to be brought stays until they have been: they're read from it.)
        var left: [Zone] = []
        /// The intent (JoinIntent or LeaveIntent's id) whose save this is: the device that has it
        /// chose this, and no other did, even if its reply was lost.
        var writer: UUID? = nil
        /// When this join or leave was chosen (that device's clock): items still not brought a
        /// while after are taken as brought (seedingOverdue). None: the first state, which has
        /// nothing to bring.
        var changedAt: Date? = nil
        /// What setPilot wrote it (`current`): a newer one's isn't written over by an older
        /// build, which would drop what it doesn't know of.
        var format = State.current

        /// The format this build writes, and the newest it reads.
        static let current = 1

        /// The library as of this state, as a device's base is when it's followed it.
        var target: Base { Base(home: home, epoch: epoch) }
    }

    /// A join under way: the household, how, and the account's epoch it's to follow.
    struct JoinIntent: Codable, Equatable {
        var household: Zone
        var addMine: Bool
        var epoch: Int
        /// Written as the account's state's `writer`.
        var id = UUID()
    }

    /// A leave under way, over the account's state at `epoch`.
    struct LeaveIntent: Codable, Equatable {
        var id: UUID
        var epoch: Int
    }

    /// A device bringing the last library's items: for which epoch, and the newest change it
    /// had of the last library.
    struct Seeding: Codable, Equatable {
        var epoch: Int
        var asOf: Date?
    }

    /// The answer to "iCloud is now another Apple ID": add what's here to it, keep it on this
    /// device only (until an item is changed), or replace it with that account's.
    enum AccountChoice: String, Codable { case merge, keepHereOnly, replace }

    /// The account's first own library's zone. A later one (after leaving a household) is a new
    /// zone, "Library-" and a UUID: never the old one changed in place.
    static let firstZone = "Library"

    static func isLibrary(_ zoneName: String) -> Bool {
        zoneName == firstZone || zoneName.hasPrefix(firstZone + "-")
    }

    // MARK: Reading the state

    /// A newer format than this build's is unreadable, though it decodes (its new fields
    /// ignored): written over, they'd be lost. So nothing's done until this build is updated.
    static func readable(_ state: State) -> Bool {
        state.format <= State.current
    }

    /// The state written when there's none yet (or iCloud's data was deleted): where this
    /// device is, if that's still listed, or the account's first own library.
    static func first(base: Base?, zones: [Zone]) -> State {
        var home = Home.own(firstZone)
        if let base {
            switch base.home {
            case .own: home = base.home
            case .household(let zone): if zones.contains(zone) { home = base.home }
            }
        }
        return State(epoch: home == base?.home ? base?.epoch ?? 1 : 1, home: home)
    }

    /// The device's library is the account's (as last read; not read yet, its own first one is).
    static func atHome(_ base: Base?, _ account: State?) -> Bool {
        guard let base else { return false }
        guard let account else { return true }
        return base == account.target
    }

    /// The households the account is leaving, by `state`: those it has left, and the one before
    /// if its items are still to be brought from it (it's left once they have been).
    static func leaving(_ state: State) -> [Zone] {
        var out = state.left
        if !state.seeded, case .household(let zone)? = state.previous, !out.contains(zone) {
            out.append(zone)
        }
        return out
    }

    // MARK: Joining and leaving

    /// The state a join writes, over `state` as read. `base` and `fetchedAsOf`: the joining
    /// device's, which says how far it had the library it's leaving.
    static func joined(_ state: State, by intent: JoinIntent, base: Base?, fetchedAsOf: Date?,
                       now: Date) -> State {
        let home = Home.household(intent.household)
        var next = State(epoch: state.epoch + 1, home: home)
        next.previous = state.home
        next.carry = intent.addMine
        // Back into the one it was put out of: it has the library already, less what's been
        // removed from it since, so only what hadn't reached it goes (nothing's brought in full).
        let rejoin = state.home == home
        next.seeded = !intent.addMine || rejoin
        next.discardEpoch = intent.addMine ? state.discardEpoch : next.epoch
        // (Back in it with no time to go by: only what hadn't gone up.)
        let asOf = base == state.target ? fetchedAsOf : nil
        next.prevAsOf = rejoin ? (asOf ?? Date.distantFuture) : asOf
        next.writer = intent.id
        next.changedAt = now
        // The household it was in is left for it (by whichever device gets to): once its items
        // have been brought, if they come along. This one isn't one to leave any more.
        var left = leaving(state).filter { $0 != intent.household }
        if case .household(let old) = state.home, old != intent.household, next.seeded,
           !left.contains(old) { left.append(old) }
        next.left = left
        return next
    }

    /// The state a leave writes (Leave Household, or answering "you're no longer in it"), over
    /// `state` as read: the account's own library, a new zone (`library`), a copy of the
    /// household (`keep`) or empty. Nil if the account isn't in a household by `state`.
    static func left(_ state: State, keep: Bool, to library: String, writer: UUID, base: Base?,
                     fetchedAsOf: Date?,
                     now: Date) -> State? {
        guard case .household(let zone) = state.home else { return nil }
        var next = State(epoch: state.epoch + 1, home: .own(library))
        next.previous = state.home
        next.carry = keep
        next.seeded = !keep
        next.discardEpoch = keep ? state.discardEpoch : next.epoch
        next.prevAsOf = base == state.target ? fetchedAsOf : nil
        next.writer = writer
        next.changedAt = now
        // Keeping a copy, the household's left once its items have been brought (they're
        // read from it till then); starting fresh, now.
        var left = leaving(state)
        if !keep, !left.contains(zone) { left.append(zone) }
        next.left = left
        return next
    }

    /// A household accepted and not joined, declined: left, unless the account's in it by its
    /// state (joined on another device meanwhile), or leaving it already.
    static func declineLeaves(_ household: Zone, _ state: State) -> Bool {
        state.home != .household(household) && !leaving(state).contains(household)
    }

    // MARK: Settling

    /// What a join noted here (accepted, maybe not written) comes to, by the state as read.
    enum JoinStep: Equatable {
        /// Not written yet, and still listed: written now.
        case commit
        /// Written (here just now, or before and its reply was lost): this device's choice.
        case chosen
        /// Not listed after all (never accepted, or the invitation's been withdrawn).
        case notListed
        /// The account went elsewhere meanwhile, on another device: that stands, and what was
        /// accepted for this is left again (`leave`: here, now; not if it's not listed, or the
        /// account's state is leaving it already, `beingLeft`, as its items are read from it).
        case wentElsewhere(leave: Bool, beingLeft: Bool)
        /// Joined, by another device that got there first: followed as any change is.
        case joinedElsewhere
    }

    static func joinStep(_ intent: JoinIntent, state: State, zones: [Zone]) -> JoinStep {
        if state.epoch == intent.epoch, zones.contains(intent.household) { return .commit }
        if state.writer == intent.id { return .chosen }
        if state.epoch == intent.epoch { return .notListed }
        guard state.home != .household(intent.household) else { return .joinedElsewhere }
        let beingLeft = leaving(state).contains(intent.household)
        return .wentElsewhere(leave: zones.contains(intent.household) && !beingLeft,
                              beingLeft: beingLeft)
    }

    /// A leave noted here, by the state as read: nil while it's still to be written (the state
    /// hasn't moved on); otherwise whether it was this device's (`writer`), not another's first.
    static func chose(_ intent: LeaveIntent, state: State) -> Bool? {
        guard state.epoch != intent.epoch else { return nil }
        return state.writer == intent.id
    }

    /// How long the last library's items may take to be brought before they're taken as brought.
    static let seedingDeadline: TimeInterval = 3 * 24 * 60 * 60

    /// The last library's items are still to be brought, past the deadline from the join or leave.
    static func seedingOverdue(_ state: State, now: Date) -> Bool {
        guard state.carry, !state.seeded, let at = state.changedAt else { return false }
        return at < now.addingTimeInterval(-seedingDeadline)
    }

    /// Saying the last library's items are brought, at the deadline: as of when, and whether
    /// it's late (said by a device that isn't bringing them).
    struct Mark: Equatable {
        var asOf: Date?
        var late: Bool
    }

    /// The last library's items still to be brought three days on (the devices that have them
    /// may be gone for good): taken as brought, so the household they're read from is left.
    /// Not by a device that has them and hasn't followed yet, which brings them (follow). One
    /// bringing them already (`seeding`) says they're brought, as of its own time, even with
    /// some not sent yet (they go to the new library, and don't need the old one: iCloud full,
    /// say, mustn't keep the account in both for good). Any other says it as late, so those
    /// that come later still bring all of theirs. Nil: nothing to say.
    static func overdueMark(_ state: State, base: Base?, seeding: Seeding?, now: Date) -> Mark? {
        let yetToFollow =
            base.map { $0.home == state.previous && $0.epoch == state.epoch - 1 } == true
        guard state.carry, !state.seeded, !yetToFollow,
              seedingOverdue(state, now: now) else { return nil }
        if let seeding, seeding.epoch == state.epoch {
            return Mark(asOf: seeding.asOf, late: false)
        }
        return Mark(asOf: state.prevAsOf, late: true)
    }

    /// The state saying the last library's items (at `epoch`) have been brought, as of `asOf`,
    /// over `state` as read again: the household they came from is to be left then. `late`:
    /// taken as brought at the deadline, not brought. Said already, but late or with no time:
    /// said again by a device that has brought them all, as of its time, so the others bring
    /// only what's newer. Nil: nothing to write (said already, or the account's moved on).
    static func marked(_ state: State, epoch: Int, asOf: Date?, late: Bool) -> State? {
        guard state.epoch == epoch else { return nil }
        let sayingAgain = state.seeded
        guard !sayingAgain
              || (!late && asOf != nil
                  && (state.seededLate == true || state.prevAsOf == nil)) else { return nil }
        var next = state
        next.seeded = true
        next.prevAsOf = asOf
        next.seededLate = late ? true : nil
        // (Said again, the household's left already, or listed to be: not listed again, as one
        // since unlisted is being joined again.)
        if !sayingAgain, case .household(let zone)? = state.previous,
           state.home != .household(zone), !state.left.contains(zone) {
            next.left.append(zone)
        }
        return next
    }

    /// Households the account has left that are still listed: left here.
    static func toLeave(_ state: State, zones: [Zone]) -> [Zone] {
        zones.filter { stillLeft($0, state) }
    }

    /// Still one to leave, by the state read again just before: one joined again since isn't.
    static func stillLeft(_ zone: Zone, _ state: State) -> Bool {
        state.left.contains(zone) && state.home != .household(zone)
    }

    /// Not in the household it's in by its state (its owner stopped sharing, or removed the
    /// account): asked on every device, and the first answer is the account's.
    static func removed(_ state: State, zones: [Zone]) -> Bool {
        guard case .household(let zone) = state.home else { return false }
        return !zones.contains(zone)
    }

    /// What this device does with its own library, once it's known to be in the account's.
    enum Step: Equatable {
        /// Another library than this device's: followed (`prefetch`: up to date with this
        /// device's first, as it brings all of it, so what's been deleted there since isn't
        /// brought back).
        case follow(prefetch: Bool)
        /// Back in it without the account's state changing (signed back in, or put out and
        /// back in): the engine starts afresh.
        case resume
        /// At launch, everything, as it hasn't been offered since iCloud's data was deleted.
        case seed
        /// What was only noted while it wasn't known to be here.
        case requeue
    }

    static func step(_ state: State, base: Base?, verify: Bool, wasRemoved: Bool, firstRead: Bool,
                     seeded: Bool) -> Step {
        if base != state.target {
            let prefetch = base.map {
                state.carry && !state.seeded && state.previous == $0.home
                    && $0.epoch == state.epoch - 1
            } == true
            return .follow(prefetch: prefetch)
        }
        if verify || wasRemoved { return .resume }
        return firstRead && !seeded ? .seed : .requeue
    }

    /// Accepted, and not the account's household (accepted on another device, which hasn't
    /// finished, or never will): asked whether to join it. Never left unasked. (Not one being
    /// joined here, `joining`, or left, or whose items are still being brought.)
    static func stray(_ state: State, zones: [Zone], joining: Zone?) -> Zone? {
        let beingLeft = leaving(state)
        return zones.first {
            state.home != .household($0) && !beingLeft.contains($0) && joining != $0
        }
    }

    // MARK: Following

    /// What following the account's state comes to on this device.
    struct Follow: Equatable {
        enum Action: Equatable {
            /// The same library, its state written again (iCloud's data deleted, say): on from
            /// what's synced here, unsent work and all.
            case resume
            /// Nothing here goes: the library taken as it is.
            case replace
            /// Another Apple ID's, kept on this device only: known there, not sent until changed.
            case keepHereOnly
            /// What's carried is held here and asked about; with none, the library's
            /// taken as it is.
            case ask
            /// What's carried goes to the library.
            case merge
        }

        var action: Action
        /// What was synced here is forgotten first (the state was written again, at an epoch no
        /// later than this device's, in another library): nothing here is known to be in it.
        var reset = false
        /// What's carried (`carried`): everything here, and what iCloud had later than `after`.
        var all = false
        var after: Date? = nil
        /// Noted after a merge: this device is bringing the last library's items (its time for
        /// them), said in the state once they've gone up.
        var seeding: Seeding? = nil
    }

    /// The account's library is another than this device's (`state`): what's here that hadn't
    /// reached the old one goes to the new one, or is asked about, or dropped, and the rest
    /// here is replaced by the new one's. It goes by this device's base and the state alone,
    /// however many joins and leaves it missed:
    /// - `chooser` (the change was chosen on this device: State.writer) and nothing's
    ///   carried: what's here goes.
    /// - Something since this device's base didn't carry (`discardEpoch`): asked about what
    ///   hadn't been sent, or with none, the library taken as it is.
    /// - Otherwise it's merged in. From the library just before, while its items haven't been
    ///   brought (`seeded`), all of them; once they have, what iCloud had later than them too
    ///   (all of them, if they were taken as brought at the deadline, or no time was said, until
    ///   a device that had them says when).
    /// `arrival`: answered about another Apple ID (only with no base). Nil: it's this device's
    /// library already.
    static func follow(_ state: State, base: Base?, chooser: Bool, arrival: AccountChoice?,
                       fetchedAsOf: Date?) -> Follow? {
        guard base != state.target else { return nil }
        var from = base
        var fetched = fetchedAsOf
        var reset = false
        // The account's state is no later than this device's base, and not it: it was lost and
        // written again (iCloud's data deleted, say). In the same library, what's synced of it
        // here still holds (the same zone). Otherwise nothing here is known to be in its
        // library: all of it's offered, as on a first sync.
        if let base, base.epoch >= state.epoch {
            if base.home == state.home { return Follow(action: .resume) }
            from = nil
            fetched = nil
            reset = true
        }
        // (Its library, as it was just before this change.)
        let direct = from.map { state.previous == $0.home && $0.epoch == state.epoch - 1 } ?? false
        if (chooser && !state.carry) || (from == nil && arrival == .replace) {
            return Follow(action: .replace, reset: reset)
        }
        let carries = direct && state.carry
        let seeds = carries && !state.seeded
        let asOf = direct ? fetched : nil
        // Taken as brought at the deadline, by a device without them, or brought by one that
        // had none of the last library fetched (no time): all of them still come, as what's
        // there may be none or only part. The first to bring them says when it had them as of,
        // so those after it bring only what's newer.
        let full = carries && state.seeded && (state.seededLate == true || state.prevAsOf == nil)
        var plan = Follow(action: .merge, reset: reset, all: seeds || full,
                          after: carries ? state.prevAsOf : nil)
        if from == nil, arrival == .keepHereOnly {
            plan.action = .keepHereOnly
            return plan
        }
        // (Chosen here too: this step carried, so a later discard than the base is an earlier
        // step's, which this device didn't choose.)
        var asks = state.discardEpoch > (from?.epoch ?? 0)
        // New to the account: offered to its own library as on any first sync; to a household,
        // asked about unless it was answered already (add them to this account, or joined
        // adding them here).
        if from == nil {
            if case .household = state.home { asks = !chooser } else { asks = false }
            if arrival == .merge { asks = false }
        }
        if asks {
            plan.action = .ask
            return plan
        }
        if seeds || (full && asOf != nil) { plan.seeding = Seeding(epoch: state.epoch, asOf: asOf) }
        return plan
    }

    /// An item here, for `carried`.
    struct Here {
        var order: Double
        /// Held here (asked about): when it last changed.
        var held: Date? = nil
        /// As last synced, if it was (and with a base: none, nothing here is known to it).
        var synced: Synced? = nil
    }

    struct Synced {
        /// Its content isn't what was synced (changed here since).
        var edited = false
        var order: Double
        var modified: Date
        var orderModified: Date
        var unsent = false
        /// iCloud's time for it (only looked at with a cut-off).
        var serverModified: Date? = nil
    }

    /// When a carried item changed, for the new library: its content, and its place where
    /// that's not the same (nil: the same).
    struct Pick: Equatable {
        var modified: Date
        var orderModified: Date? = nil
    }

    /// What's here that the library it was synced with hasn't had (never sent, or changed and
    /// not sent, or held), by record name.
    /// `all`: everything here (this device is bringing the library's items to the next one).
    /// `after`: what iCloud had later than this too (the device that brought them hadn't it).
    /// What's unchanged keeps the old library's times: of two devices bringing it, the newer
    /// version wins, and a change made in the new library since wins over both.
    /// Not `known` (no library yet): all of it, as oldest, so whatever the account has wins.
    static func carried(_ here: [String: Here], known: Bool, all: Bool, after late: Date?,
                        now: Date) -> [String: Pick] {
        var out: [String: Pick] = [:]
        for (name, item) in here {
            if let held = item.held {
                out[name] = Pick(modified: held)
                continue
            }
            guard known else {
                out[name] = Pick(modified: .distantPast)
                continue
            }
            guard let synced = item.synced else {
                out[name] = Pick(modified: now)
                continue
            }
            let moved = synced.order != item.order
            let changed = synced.unsent || synced.edited || moved
            let isLate = late.map { (synced.serverModified ?? .distantPast) > $0 } ?? false
            guard changed || all || isLate else { continue }
            // Its place: only moved, its content keeps its own older time.
            out[name] = Pick(modified: synced.edited ? now : synced.modified,
                             orderModified: moved ? now : synced.orderModified)
        }
        return out
    }

    /// After a whole fetch: nothing older than the newest change this device has of the library
    /// (what the fetch brought, `fetched`, or the newest of what's synced, `newest`, its own
    /// saves included) is missing here now. (Nothing in it: the earliest, so that none means
    /// never fetched.) Never moved back.
    static func fetchedAsOf(was: Date?, fetched: Date?, newest: Date?) -> Date {
        let date = [fetched, newest].compactMap { $0 }.max() ?? .distantPast
        guard let was, was >= date else { return date }
        return was
    }

    // MARK: Tidying, and what's said

    /// The zones of the account's own libraries it no longer uses, to delete (no copy from
    /// before a household is kept): every library zone of its private database (`zones`, by
    /// name) but the current one. None while the last one's items are still being brought
    /// over, or before any join or leave.
    static func oldLibraries(_ state: State, in zones: [String]) -> [String] {
        guard mayTidy(state) else { return [] }
        var inUse: String?
        if case .own(let name) = state.home { inUse = name }
        return zones.filter { isLibrary($0) && $0 != inUse }
    }

    /// Whether the old libraries may be looked for (before listing the zones).
    static func mayTidy(_ state: State) -> Bool {
        state.epoch > 1 && (!state.carry || state.seeded)
    }

    /// An old library is deleted only if it's known not to be shared with others: that would
    /// end their household (`sharedWithOthers` nil: not known).
    static func mayDelete(sharedWithOthers: Bool?) -> Bool {
        sharedWithOthers == false
    }

    /// Following what another device answered, though this one was asked: how it was answered.
    static func answered(_ state: State) -> String {
        switch state.home {
        case .own: return state.carry ? "keeping a copy" : "starting fresh"
        case .household where state.previous == state.home: return "joining the household again"
        case .household: return "joining another household, which this device joins too"
        }
    }
}
