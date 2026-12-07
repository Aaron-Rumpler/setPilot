import Foundation
import Observation
#if WIZ_ICLOUD
import CloudKit
import CryptoKit
#if os(macOS)
import AppKit
#endif
#endif

/// iCloud sync of the library (presets, custom scenes, CCT scales), bulb names, signing keys and
/// the list of bulbs, item by item, through CloudKit (the private database, in a zone of its own,
/// or a household's shared with it), between the account's Macs, iPhones and iPads. The watch gets
/// them from the iPhone as before. Only in builds with `WIZ_ICLOUD`; otherwise `start` does
/// nothing.
///
/// Each preset, scene, scale or name is a record of its own, so edits to different items on two
/// devices both survive, and a deletion deletes just that item. When the same item changes on both,
/// the later change wins: its content and its place in the list separately, so moving or deleting
/// one item (which shifts the ones after it) doesn't override an edit to them made elsewhere. The
/// first sync (or the first after signing in to iCloud) uploads what's here without overwriting
/// what's already in iCloud: items in both keep iCloud's version.
///
/// It notices local changes by comparing each item with what was last synced (a hash), so the
/// library itself needs only to say that something changed.
@MainActor
final class CloudLibrary {
    static let shared = CloudLibrary()
    static let containerID = "iCloud.nz.aaronrumpler.setPilot"

    /// What the Settings section shows.
    let progress = CloudProgress()
    private var status: String {
        get { progress.status }
        set {
            if newValue != progress.status {
                Log.sync.info("iCloud: \(newValue, privacy: .public)")
            }
            progress.status = newValue
        }
    }
    private var lastSync: Date? {
        get { progress.lastSync }
        set { progress.lastSync = newValue }
    }

    enum Kind: String, CaseIterable, Sendable {
        case preset = "Preset", customScene = "CustomScene", cctScale = "CCTScale",
             bulbName = "BulbName"
        case signingKey = "SigningKey", knownBulb = "KnownBulb"

        /// Kinds keyed by a MAC or an address: their record names are a hash of it (record names
        /// aren't encrypted), the key itself kept in the record's encrypted fields.
        var hashed: Bool { self == .bulbName || self == .signingKey || self == .knownBulb }
    }

    /// One synced thing as it is here: its encoded value, its place in its list, and for CCT
    /// scales the bulb (MAC) it belongs to.
    struct Item: Codable, Equatable, Sendable {
        var data: Data
        var order: Double
        var mac: String?
    }

    #if WIZ_ICLOUD
    /// Kept between launches for each record.
    private struct Meta: Codable {
        /// The item's key here: a preset's, scene's or scale's UUID, or a bulb's MAC
        /// (which, unlike the others, isn't in the record's name: that's a hash, since
        /// record names aren't encrypted).
        var id: String
        var hash: Data
        var order: Double
        /// When the item's content last changed here, or iCloud's stamp for the
        /// version taken from it.
        var modified: Date
        /// The same for its place in its list, apart from its content: a delete or move shifts
        /// every item after it, which mustn't make their content look newer than another device's
        /// edit of it.
        var orderModified: Date
        /// CloudKit's record bookkeeping (encodeSystemFields), so saves
        /// update rather than conflict.
        var systemFields: Data?
        /// Not yet confirmed saved: queued again at launch, in case the app quit before the sync
        /// engine kept its own record of the change.
        var unsent = true
        /// For a CCT scale, its bulb's MAC: a scale of a bulb whose stored scales this build can't
        /// read isn't taken for deleted when it's missing here (undecodedHere).
        var mac: String? = nil
        /// iCloud's time for the version in `systemFields` (kept apart: decoding those is slow).
        /// None: not in iCloud (or to be saved afresh).
        var serverModified: Date? = nil
    }

    /// An item held here (Saved.held): its content as held, and when it last changed. For a newer
    /// build's item this one can't read (unreadableHere), its place and bulb too, as it isn't in
    /// the library to read them from.
    private struct ChangeStamp: Codable, Equatable {
        var hash: Data
        var at: Date
        var order: Double? = nil
        var mac: String? = nil
    }

    private struct Saved: Codable {
        var state: CKSyncEngine.State.Serialization?
        var meta: [String: Meta] = [:]
        /// Deletions not yet confirmed (as `unsent`).
        var deleting: Set<String> = []
        /// The library has been offered to iCloud since the last account change.
        var seeded = false
        /// iCloud is now another Apple ID and the question about this device's library is still
        /// open: nothing is offered to the account until it's answered (kept over a relaunch).
        var switchPending: Bool?
        /// iCloud's versions this build can't read (from a newer build), by record name: neither
        /// taken nor overwritten nor deleted here, and tried again at launch (after an update).
        /// One brought from the last library and held (`held`) has no `meta` until it's answered.
        var unreadable: [String: Item]?
        /// The library what's here is synced with (`meta` is of it), and the account's epoch then.
        /// Nil: none yet (a first launch, another Apple ID, or removed on signing out), so all
        /// that's here is new to wherever the account is.
        var base: Base?
        /// The account's state as last read (AccountState): where its library is now.
        var account: AccountState?
        /// What's here that the library doesn't have, and the question about it is open (by
        /// record name): not sent, and not replaced by the library's, until it's answered.
        var held: [String: ChangeStamp]?
        /// A household accepted here, its join not written to the account's state yet (finished
        /// at launch, or by Sync Now).
        var joining: JoinIntent?
        /// No longer in the household the account's state says it's in (its owner stopped sharing,
        /// or removed this account), and keeping a copy or starting fresh isn't answered yet.
        var removed: Bool?
        /// When this account took itself out here (an administrator's Remove Me): a removal seen
        /// soon after is that, and asked as leaving. (Not for good: if it hadn't gone through, a
        /// removal by the owner later isn't this.)
        var leftSelfAt: Date?
        /// A leave chosen here, noted before it's written: the account's state saying it was
        /// written by this (`AccountState.writer`) makes this device the one that chose it.
        var leaving: LeaveIntent?
        /// The newest change (iCloud's time) of this library here, as of the last whole fetch:
        /// nothing older is missing then. (Its own saves count only once a fetch has come after.)
        var fetchedAsOf: Date?
        /// A household the account has accepted and not joined, which the question about joining
        /// it is waiting on (HouseholdQuestion.noRecord).
        var pendingHousehold: SharedZone?
        /// Signed out of iCloud. What was synced stays known (`meta`), so on signing back in
        /// only what's changed since is new.
        var signedOut: SignedOut?
        /// Signed back in: nothing's sent until the account's state has been read again (it may
        /// have changed household meanwhile).
        var verify: Bool?
        /// The answer to "iCloud is now another Apple ID", for when the account's library is known.
        var arrival: AccountChoice?
        /// This device is bringing the last library's items to the new one (AccountState.seeded
        /// is set once they've all gone up, or at the deadline; or, said late or with no time
        /// already, `prevAsOf` set to this device's).
        var seeding: Seeding?
        /// A switch of library kept here, the library's items not yet cut down to what it keeps
        /// (the app quit in between): done at launch. Its value: whether data this build can't
        /// read stays.
        var finishSwitch: Bool?
        /// The engine started afresh (resume), and a fetch from scratch reports no deletions: what
        /// was synced here and isn't in iCloud now is still to go here (pruneIfDue). Kept over a
        /// relaunch, which fetches from scratch again.
        var pruneDue: Bool?
    }

    // The account's state and what goes with it, in HouseholdPlan (Common), which decides what's
    // done by them and is tested without CloudKit.
    typealias Home = HouseholdPlan.Home
    typealias Base = HouseholdPlan.Base
    typealias AccountState = HouseholdPlan.State
    typealias JoinIntent = HouseholdPlan.JoinIntent
    typealias LeaveIntent = HouseholdPlan.LeaveIntent
    typealias Seeding = HouseholdPlan.Seeding
    typealias SharedZone = HouseholdPlan.Zone

    /// Saved.signedOut.
    struct SignedOut: Codable {
        /// The keep-or-remove question's been answered (asked again at launch until it is).
        var answered: Bool? = nil
    }

    private static let stateRecordType = "AccountState"
    private static let stateRecordName = "accountState"
    private static let controlZone = CKRecordZone.ID(zoneName: "Control",
                                                     ownerName: CKCurrentUserDefaultName)
    private static let firstZone = HouseholdPlan.firstZone

    private static func zone(of home: Home) -> CKRecordZone.ID {
        switch home {
        case .own(let name): CKRecordZone.ID(zoneName: name, ownerName: CKCurrentUserDefaultName)
        case .household(let zone):
            CKRecordZone.ID(zoneName: zone.zoneName, ownerName: zone.ownerName)
        }
    }

    /// The household library this device syncs, if it's one.
    private var sharedZone: SharedZone? {
        if case .household(let zone)? = saved.base?.home { return zone }
        return nil
    }

    /// The account's own library's zone (as far as this device knows; the first, if
    /// it's in a household).
    private var ownZone: CKRecordZone.ID {
        if case .own(let name)? = (saved.account?.home ?? saved.base?.home) {
            return CKRecordZone.ID(zoneName: name, ownerName: CKCurrentUserDefaultName)
        }
        return CKRecordZone.ID(zoneName: Self.firstZone, ownerName: CKCurrentUserDefaultName)
    }

    /// This account's library, or the household's it has joined.
    private var zoneID: CKRecordZone.ID {
        saved.base.map { Self.zone(of: $0.home) }
            ?? CKRecordZone.ID(zoneName: Self.firstZone, ownerName: CKCurrentUserDefaultName)
    }
    private var container: CKContainer { CKContainer(identifier: Self.containerID) }
    private var engine: CKSyncEngine?
    /// The engine was made without saved state, and hasn't reported an account change yet.
    private var engineFresh = false
    /// Account changes so far (sign in, out, another Apple ID), to tell one happened during a wait.
    private var accountChanges = 0
    private var saved = Saved()
    private weak var model: Model?
    /// Set while applying iCloud's changes, so they aren't taken for local ones.
    private var applying = false
    /// A save failed in the current round of sending (so it isn't called up to date).
    private var sendFailed = false
    /// This account can only view the household's library (iCloud refused a change, or its share
    /// says so). Changes here are only noted, as unsent, and nothing's sent until its owner gives
    /// edit access (refreshHousehold, run after each fetch while this is set, sees it; or Sync Now
    /// tries again). For this library only.
    private var viewOnly = false
    /// Saving this library's zone failed (not a retry the engine makes itself): records then fail
    /// as "zone not found", which isn't a lost zone while this is why. Cleared once it's saved.
    private var zoneSaveError: CKError?
    /// Why the last write of the account's state failed (writeState), if it did: for the notice.
    private var stateWriteError: CKError?
    /// Why a household step couldn't be done yet: shown instead of "Up to date" until Sync Now
    /// tries it again (or it's through).
    private var householdProblem: String?
    /// The CCT scales' record names in the library as last seen (at launch, each local change,
    /// and as iCloud's are put in): one gone since was deleted here, so not kept from deletion
    /// as a bulb's scales this build can't read are (undecodedHere).
    private var scalesSeen: Set<String> = []
    /// The account's state is being read or written (reconcile, a join, a leave): one at a time.
    private var working = false
    /// Asked for again while it was (done once more after).
    private var again = false
    /// The account's state couldn't be read (offline, say): tried again after the next fetch.
    private var due = false
    /// When it was last read (not again straight away, on coming back to the app).
    private var looked: Date?
    /// The account's state is a newer setPilot's, which this build can't read: nothing's sent
    /// until this one's updated (said once).
    private var outdated = false
    /// The accepted household last asked about (not again until the next launch, Sync Now or
    /// Settings' row, after Not Now).
    private var askedAbout: SharedZone?
    /// The person asked (Sync Now, Settings' open question): a household's invitation that can't
    /// be checked now is said, not passed over silently. Only while their reconcile runs.
    private var askedByPerson = false
    /// The account's state hasn't been read since launch (or signing in): what was last read
    /// may be out of date (its library deleted since), so nothing's sent, and no zone made.
    private var unread = true
    /// The newest change the fetch under way has brought (Saved.fetchedAsOf once it's done).
    private var fetching: Date?
    /// This device's library's zone was found gone (zoneGone), acted on once the account's
    /// state says it's still its library; `resend`: a save found it missing.
    private var gone: (zone: CKRecordZone.ID, resend: Bool)?
    /// The Control zone's subscription has been saved since launch (pushes when the account's
    /// state changes, whichever database this device syncs).
    private var controlSubscribed = false
    static let controlSubscriptionID = "control"

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("CloudLibrary.json")
    }
    #endif

    func start(model: Model) {
        #if WIZ_ICLOUD
        guard engine == nil else { return }
        self.model = model
        if let data = try? Data(contentsOf: Self.fileURL),
           let s = try? JSONDecoder().decode(Saved.self, from: data) { saved = s }
        // A switch of library the app quit part way through: what it doesn't keep goes now.
        if let adding = saved.finishSwitch {
            cutDownHere(adding: adding)
            saved.finishSwitch = nil
            persist()
        }
        // A fetch from scratch whose deletions weren't worked out before the app quit: from
        // scratch again (what's unsent is queued again from `meta` once the state's read).
        if saved.pruneDue == true { saved.state = nil }
        makeEngine()
        holdSends()
        noteScalesSeen()
        // (Nothing's offered until the account's state is read: reconcile does then.)
        if saved.switchPending == true { progress.accountSwitched = true }
        retryUnreadable()
        if saved.signedOut == nil, saved.switchPending != true {
            if saved.held != nil { askHeld() }
            if saved.removed == true { askRemoved() }
        }
        updateProgress()
        if let note = saved.signedOut, note.answered != true { progress.signedOut = true }
        Task { await reconcile() }
        #endif
    }

    /// The library or the bulb names changed here (not from iCloud).
    func localChanged(_ kind: Kind) {
        #if WIZ_ICLOUD
        // (After this change is worked out, which tells a deletion here by the last look.)
        defer { if kind == .cctScale { noteScalesSeen() } }
        // (With no library yet, all that's here is new to it anyway: nothing to note.)
        guard let engine, !applying, saved.base != nil else { return }
        // Not being synced just now (signed out, or the account's elsewhere): only noted, as
        // unsent, with when. It goes up when this is back (requeueUnsent), or with what's here
        // to wherever the account is now (follow).
        // (Nor while this account can only view the household's library: kept as unsent.)
        let sending = !waiting && !viewOnly
        // Not offered to iCloud since its data was deleted: everything goes, not just this kind.
        if sending, !saved.seeded { return seed() }
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        let now = current(kind)
        let unreadable = saved.unreadable ?? [:]
        var held = saved.held
        for (id, item) in now {
            let name = Self.recordName(kind, id)
            guard unreadable[name] == nil else { continue } // iCloud's is newer than this build
            let hash = Self.hash(kind, item)
            // Held (asked about): still held, as of now if it's changed.
            if let was = held?[name] {
                if was.hash != hash { held?[name] = ChangeStamp(hash: hash, at: .now) }
                continue
            }
            if var meta = saved.meta[name] {
                if meta.mac != item.mac { meta.mac = item.mac; saved.meta[name] = meta }
                guard meta.hash != hash || meta.order != item.order else { continue }
                if meta.hash != hash { meta.hash = hash; meta.modified = .now }
                if meta.order != item.order { meta.order = item.order; meta.orderModified = .now }
                meta.unsent = true
                saved.meta[name] = meta
            } else {
                saved.meta[name] = Meta(id: id, hash: hash, order: item.order, modified: .now,
                                        orderModified: .now, mac: item.mac)
            }
            saved.deleting.remove(name)
            pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
        }
        let prefix = kind.rawValue + "."
        let kept = undecodedHere(kind)
        // A held item deleted here: no longer one to ask about. (One this build can't read isn't
        // in `now`, and can't be deleted here; nor can iCloud's version of one, kept as it is.)
        if let list = held {
            let names = Set(now.keys.map { Self.recordName(kind, $0) })
            for name in list.keys where name.hasPrefix(prefix) && !names.contains(name)
                && !kept.contains(name)
                && unreadable[name] == nil { held?[name] = nil }
        }
        for (name, meta) in saved.meta where name.hasPrefix(prefix) && now[meta.id] == nil
            && unreadable[name] == nil && !kept.contains(name) {
            saved.meta.removeValue(forKey: name)
            saved.deleting.insert(name)
            pending.append(.deleteRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
        }
        let heldChanged = held != saved.held
        saved.held = held
        guard !pending.isEmpty || heldChanged else { return }
        if sending { engine.state.add(pendingRecordZoneChanges: pending) }
        persist()
        // Only allowed to view: the line now says this change stays here (no round
        // follows to say so).
        if viewOnly, !pending.isEmpty, status.hasPrefix(Self.viewOnlyLine) {
            status = viewOnlyStatus
        }
        if heldChanged { askHeld(showing: false) }
        #endif
    }

    #if WIZ_ICLOUD
    /// Record names of library items here this build can't decode (Library keeps them as they
    /// were): missing from `current`, but not deleted.
    private func undecodedHere(_ kind: Kind) -> Set<String> {
        guard let library = model?.library else { return [] }
        let ids: Set<String> = switch kind {
        case .preset: library.unreadableIDs(Library.presetsKey)
        case .customScene: library.unreadableIDs(Library.customScenesKey)
        case .cctScale: library.unreadableIDs(Library.cctScalesKey)
        case .bulbName, .signingKey, .knownBulb: []
        }
        var names = Set(ids.map { Self.recordName(kind, $0) })
        if kind == .cctScale {
            // Scales of a bulb whose stored scales this build can't read: what's here may not be
            // all, so one missing isn't deleted. Unless it was here at the last look: deleted here.
            let raw = library.rawScaleMACs
            if !raw.isEmpty {
                names.formUnion(saved.meta.filter {
                    $0.key.hasPrefix(kind.rawValue + ".")
                        && $0.value.mac.map { raw.contains($0.lowercased()) } == true
                }.keys)
            }
            if !names.isEmpty {
                names.subtract(scalesSeen.subtracting(
                    current(.cctScale).keys.map { Self.recordName(.cctScale, $0) }))
            }
        }
        // Stored data of the kind this build can't read at all: none of its items is deleted.
        let key: String? = switch kind {
        case .preset: Library.presetsKey
        case .customScene: Library.customScenesKey
        case .cctScale: Library.cctScalesKey
        case .bulbName, .signingKey, .knownBulb: nil
        }
        if let key, library.isUnparsed(key) {
            let prefix = kind.rawValue + "."
            names.formUnion(saved.meta.keys.filter { $0.hasPrefix(prefix) })
        }
        return names
    }

    private func noteScalesSeen() {
        scalesSeen = Set(current(.cctScale).keys.map { Self.recordName(.cctScale, $0) })
    }

    /// The library here isn't being synced just now: signed out (or back in, and the account's
    /// state not read yet), the state not read since launch, another Apple ID not answered about,
    /// out of the household, or the account's library is another than this device's (not followed
    /// yet). Changes here are only noted meanwhile (localChanged), and nothing's sent.
    private var waiting: Bool {
        saved.signedOut != nil || saved.switchPending == true || saved.removed == true
            || saved.verify == true
            || unread || outdated || !atHome
    }

    /// Nothing's sent until the account's state has been read (`unread`), a zone save left
    /// queued from before included: the zone may have been deleted since, as no longer the
    /// account's library, and saving it would make it again.
    private func holdSends() {
        unread = true
        guard let engine else { return }
        let queued = engine.state.pendingDatabaseChanges
        if !queued.isEmpty { engine.state.remove(pendingDatabaseChanges: queued) }
    }

    /// This device's library is the account's (as last read; not read yet, its own first one is).
    private var atHome: Bool { HouseholdPlan.atHome(saved.base, saved.account) }
    #endif

    typealias AccountChoice = HouseholdPlan.AccountChoice

    /// The answer to "iCloud is now another Apple ID": add what's here to it, keep it on this
    /// device only (until an item is changed), or replace it with that account's. Done once
    /// it's known where that account's library is (its own, or a household's: follow).
    func resolveAccountSwitch(_ choice: AccountChoice) {
        progress.accountSwitched = false
        #if WIZ_ICLOUD
        guard saved.switchPending == true else { return }
        saved.switchPending = nil
        saved.arrival = choice
        persist()
        Task { await reconcile() }
        #endif
    }

    /// Fetches and sends now (Settings' Sync Now).
    func syncNow() async {
        #if WIZ_ICLOUD
        householdProblem = nil // tried again now: said again below if it still can't be done
        askedAbout = nil // a household put off (Not Now) is asked about again
        askedByPerson = true
        await reconcile()
        askedByPerson = false
        askHeldAgain()
        guard let engine else { return }
        // Only allowed to view the household's library: tried again (edit access may have been
        // given), and said again if not.
        if viewOnly {
            viewOnly = false
            requeueUnsent()
        }
        status = householdProblem ?? "Syncing…"
        do {
            try await engine.fetchChanges()
            try await engine.sendChanges()
            finishRound()
        } catch {
            status = Self.describe(error)
        }
        #endif
    }

    #if WIZ_ICLOUD
    // MARK: Engine

    /// For this account's own library (the private database) or a household's (the shared one).
    /// Signed out, the private one, which waits for an account.
    private func makeEngine() {
        let database = sharedZone == nil || saved.signedOut != nil
                           ? container.privateCloudDatabase
                           : container.sharedCloudDatabase
        var config = CKSyncEngine.Configuration(database: database, stateSerialization: saved.state,
                                                delegate: self)
        config.automaticallySync = true
        engine = CKSyncEngine(config)
        engineFresh = saved.state == nil
        viewOnly = false // (of the last library)
        zoneSaveError = nil
        // (The last engine's dropped. From scratch with a prune due: what it brings is noted.)
        refetched = saved.state == nil && saved.pruneDue == true ? [] : nil
        fetching = nil
        progress.household = saved.signedOut == nil ? sharedZone?.ownerName : nil
        status = "Waiting for iCloud"
    }

    /// Its own zone is made if need be; a household's belongs to its owner. Not before the
    /// account's state is read: it may have been deleted as no longer its library.
    private func ensureZone() {
        guard sharedZone == nil, saved.base != nil, !unread else { return }
        engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    /// Offers everything here to iCloud, stamped as old so that anything iCloud already has wins.
    private func seed() {
        guard let engine, !waiting else { return }
        ensureZone()
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        for kind in Kind.allCases {
            for (id, item) in current(kind) {
                let name = Self.recordName(kind, id)
                guard saved.held?[name] == nil else { continue } // asked about first
                saved.meta[name] = Meta(id: id, hash: Self.hash(kind, item), order: item.order,
                                        modified: .distantPast,
                                        orderModified: .distantPast,
                                        systemFields: saved.meta[name]?.systemFields, mac: item.mac,
                                        serverModified: saved.meta[name]?.serverModified)
                pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
            }
        }
        engine.state.add(pendingRecordZoneChanges: pending)
        saved.seeded = true
        persist()
    }

    /// Changes this device made that the engine may not have kept (the app quit straight after),
    /// or that were only noted while nothing was sent.
    private func requeueUnsent() {
        guard let engine, !waiting, !viewOnly else { return }
        var pending: [CKSyncEngine.PendingRecordZoneChange] =
            saved.meta.filter(\.value.unsent).keys.map {
            .saveRecord(CKRecord.ID(recordName: $0, zoneID: zoneID))
        }
        pending += saved.deleting.map { .deleteRecord(CKRecord.ID(recordName: $0, zoneID: zoneID)) }
        guard !pending.isEmpty else { return }
        ensureZone()
        engine.state.add(pendingRecordZoneChanges: pending)
    }

    // MARK: Household sharing

    /// The share of this account's library (made if there isn't one), for Share Library.
    func makeShare() async throws -> CKShare {
        // Not while in a household (or sorting out whether it is): one household at a time.
        guard sharedZone == nil, !waiting,
              saved.joining == nil else { throw CKError(.operationCancelled) }
        let db = container.privateCloudDatabase
        _ = try? await db.save(CKRecordZone(zoneID: ownZone))
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: ownZone)
        // Not read (offline, say): not made again, as there may be one.
        do {
            if let existing = try await db.record(for: shareID) as? CKShare { return existing }
        } catch let error as CKError where Self.isMissing(error) {
            // None yet: made below.
        }
        let share = CKShare(recordZoneID: ownZone)
        share[CKShare.SystemFieldKey.title] = "setPilot Library"
        share.publicPermission = .none
        let (results, _) = try await db.modifyRecords(saving: [share], deleting: [])
        guard let saved = try results[shareID]?.get() as? CKShare else {
            throw CKError(.internalError)
        }
        return saved
    }

    /// The share to manage (Manage Household): this account's own library's, or that of the
    /// household it's in (which an administrator may manage too). Nil if there's none; throws
    /// if it couldn't be read (offline, say).
    func shareToManage() async throws -> CKShare? {
        let db = sharedZone != nil ? container.sharedCloudDatabase : container.privateCloudDatabase
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare,
                             zoneID: sharedZone != nil ? zoneID : ownZone)
        do {
            return try await db.record(for: id) as? CKShare
        } catch let error as CKError where Self.isMissing(error) {
            return nil
        }
    }

    /// What this account is in its household (Settings' rows) and, as its owner, who else is.
    /// Not read (offline): as it was.
    func refreshHousehold() async {
        // As read for this library: one finishing after a switch (or another Apple ID) is dropped,
        // or another household's people would show as this account's.
        let zone = sharedZone
        let changes = accountChanges
        let share: CKShare?
        do {
            share = try await shareToManage()
        } catch {
            guard sharedZone == zone, accountChanges == changes else { return }
            // Not read: as it was (in one, at least a member).
            if zone != nil, progress.role == .none || progress.role == .owner {
                progress.role = .member
            }
            return
        }
        guard sharedZone == zone, accountChanges == changes else { return }
        let others = (share?.participants ?? []).filter { $0.role != .owner }
        if zone == nil {
            progress.role = others.isEmpty ? .none : .owner
            progress.members = others.map(HouseholdMember.init)
            progress.ownShare = share
        } else {
            progress.role = share?.currentUserParticipant?.role == .administrator
                                ? .administrator
                                : .member
            progress.members = []
            progress.ownShare = nil
            // Only allowed to view it, or given edit access since.
            switch share?.currentUserParticipant?.permission {
            case .readOnly?: if !viewOnly { becomeViewOnly() }
            case .readWrite?: if viewOnly { editAllowed() }
            default: break
            }
        }
        progress.roleKnown = true
    }

    /// Signed out, or another Apple ID: what was known of the last one's household is nothing now.
    private func forgetRole() {
        progress.role = .none
        progress.members = []
        progress.ownShare = nil
        progress.roleKnown = false
    }

    /// The owner lets a member add and remove people (an administrator), or not.
    func setAdministrator(_ member: HouseholdMember, _ on: Bool) async {
        guard sharedZone == nil, let share = try? await shareToManage(),
              let participant =
                  share.participants.first(where: { $0.participantID == member.id }) else { return }
        participant.role = on ? .administrator : .privateUser
        do {
            let (results, _) = try await container.privateCloudDatabase.modifyRecords(
                saving: [share], deleting: [])
            if case .failure(let error)? = results[share.recordID] {
                progress.notice = Self.failed("Couldn't change that", error,
                                              then: "try again") + "."
            }
        } catch {
            progress.notice = Self.failed("Couldn't change that", error, then: "try again") + "."
        }
        await refreshHousehold()
    }

    #if os(macOS)
    /// The Mac's own screen for the share: people, what they can do, stopping sharing.
    func manageOnMac() async {
        guard let share = try? await shareToManage() else {
            progress.notice = "Couldn't open the household's sharing settings: check you're online, then try again."
            return
        }
        let provider = NSItemProvider()
        provider.registerCloudKitShare(share, container: container)
        // (Its delegate offers only invitations that let people change things: SharingWatcher.)
        guard let service = NSSharingService(named: .cloudSharing),
              service.canPerform(withItems: [provider]) else {
            progress.notice = "This Mac couldn't open the household's sharing settings. Manage it from setPilot on your iPhone or iPad."
            return
        }
        service.delegate = SharingWatcher.shared
        service.perform(withItems: [provider])
    }
    #endif

    /// An invitation opened here (from Messages or Mail): asked about, unless
    /// it's this account's own.
    func offer(_ metadata: CKShare.Metadata) {
        guard metadata.participantRole != .owner else {
            progress.notice = "That's the invitation to your own library."
            return
        }
        let zone = metadata.share.recordID.zoneID
        let household = SharedZone(zoneName: zone.zoneName, ownerName: zone.ownerName)
        // Put out of it (Keep a Copy or Start Fresh not answered yet): not in it any more, so it
        // can be joined again (joining answers the question).
        guard sharedZone != household || saved.removed == true || !atHome else {
            progress.notice = "You're already in this household."
            return
        }
        let changes = accountChanges
        Task {
            await readRoleIfSharing()
            guard accountChanges == changes else { return }
            progress.invitation = metadata
        }
    }

    /// Before asking to join while this account seems to share its own library (the joins aren't
    /// offered then): the role is read again first, as it may be from before sharing stopped
    /// (that changes nothing the account's other devices are told of), so the question offers
    /// what's true now. Not read (offline, say): it stays as it was.
    private func readRoleIfSharing() async {
        guard progress.role == .owner else { return }
        await refreshHousehold()
    }

    /// An invitation accepted: join that household's library, adding this device's library to
    /// it, or replacing this device's with it. Accepted first (which is for the whole account),
    /// then written to the account's state, which is what makes it joined: its other devices
    /// follow that. Stopped in between, it's finished at launch (Saved.joining).
    func join(_ metadata: CKShare.Metadata, addMine: Bool) async {
        // Not while this device's library is still being decided on: that's answered first.
        if saved.switchPending == true {
            progress.notice = "First answer what to do with this device's library now that iCloud is another Apple ID, then open the invitation again."
            return
        }
        if saved.signedOut != nil {
            progress.notice = "Sign in to iCloud first, then open the invitation again."
            return
        }
        let zone = metadata.share.recordID.zoneID
        // our own share
        guard metadata.participantRole != .owner,
              zone.ownerName != CKCurrentUserDefaultName else { return }
        let household = SharedZone(zoneName: zone.zoneName, ownerName: zone.ownerName)
        // Replacing: what's held here (only on this device, not sent anywhere yet) would be lost.
        if !addMine, saved.held?.isEmpty == false {
            progress.notice = "Some of this device's items haven't reached iCloud yet, so it can't join replacing them: they'd be lost. Join adding yours, or first answer the question about them."
            return
        }
        await begin()
        defer { end() }
        let changes = accountChanges
        stateWriteError = nil
        guard let seen = await look(), accountChanges == changes,
              var read = await established(seen, changes: changes),
              let state = read.state else {
            if accountChanges == changes, !outdated {
                progress.notice =
                    Self.failed("Couldn't check your current household before joining this one",
                                stateWriteError, then: "try again") + "."
            }
            return
        }
        // The account's in it already: this device follows that, rather than joining again.
        if state.home == .household(household), seen.zones.contains(household) {
            let was = sharedZone
            let followed = await settle(Seen(read: read, zones: seen.zones), changes: changes)
            if was == household, followed {
                progress.notice = "You're already in this household."
            } else if !followed, progress.householdQuestion == nil {
                progress.notice = "You're already in this household on another of your devices. This device joins it once it's caught up: check you're online, then use Sync Now."
            }
            return
        }
        // One household at a time (commitJoin checks too): asked before it's accepted, which
        // would put the account in two.
        switch await sharesOwnLibrary(state) {
        case true?:
            progress.notice = Self.sharingOwn
            return
        case nil:
            progress.notice = "Couldn't check whether you share your own library: check you're online, then try again."
            return
        case false?:
            guard accountChanges == changes else { return }
        }
        // One the account has left: not listed as left any more before it's accepted, or a
        // device reconciling meanwhile would leave it again before the join's written.
        if state.left.contains(household) {
            var over = read
            var result = SaveResult.failed
            for _ in 0..<2 {
                guard var unlisted = over.state else { break }
                unlisted.left.removeAll { $0 == household }
                result = await writeState(unlisted, over: over.record)
                guard accountChanges == changes else { return }
                guard result == .changed else { break }
                // Changed on another device meanwhile: written again over that, once, if it's
                // only its bookkeeping (the last library's items brought, say).
                over = await readState()
                guard accountChanges == changes else { return }
                if over.failed { result = .failed }
                guard let newer = over.state, newer.epoch == state.epoch,
                      newer.home == state.home else { break }
            }
            var now = StateRead(failed: true)
            if result == .saved { now = await readState() }
            guard accountChanges == changes else { return }
            guard let after = now.state, after.epoch == state.epoch,
                  !after.left.contains(household) else {
                progress.notice = result == .changed
                    ? "Your account's household was changed on another of your devices meanwhile: try again."
                    : Self.failed("Couldn't join the household",
                                  result == .failed ? stateWriteError : nil,
                                  then: "try again") + "."
                return
            }
            read = now
        }
        // Noted before it's accepted: from then on the account's in it, and this is what
        // finishes it (or, if the account's gone elsewhere meanwhile, leaves it again).
        let intent = JoinIntent(household: household, addMine: addMine, epoch: state.epoch)
        saved.joining = intent
        persist()
        // (Accepted already, on another device or here before: only the joining's left.)
        if !seen.zones.contains(household) {
            do {
                _ = try await container.accept(metadata)
            } catch {
                if accountChanges == changes {
                    saved.joining = nil
                    persist()
                }
                if let ck = error as? CKError, ck.code == .unknownItem {
                    progress.notice =
                        "That invitation is no longer there: its owner may have stopped sharing."
                } else {
                    progress.notice = Self.failed("Couldn't join the household", error,
                                                  then: "try again") + "."
                }
                return
            }
            guard accountChanges == changes else { return }
        }
        _ = await commitJoin(intent, over: read, zones: seen.zones + [household], changes: changes)
    }

    /// A household's join, or its invitation's check, that couldn't be done offline: asked again
    /// by Sync Now.
    private static let notJoinedYet = "Couldn't join the household yet: check you're online, then use Sync Now (it's asked again then)."
    private static let notCheckedYet = "Couldn't check the household's invitation yet: check you're online, then use Sync Now (it's asked again then)."
    private static let sharingOwn = "Your library is shared, or people are invited to it. To join another household, first stop sharing yours (Settings › Manage Household)."

    /// Whether the account's own library (if `state` says it's in it) is shared with others:
    /// then it's a household already. Nil if that couldn't be read.
    private func sharesOwnLibrary(_ state: AccountState) async -> Bool? {
        guard case .own(let name) = state.home else { return false }
        return await sharedWithOthers(CKRecordZone.ID(zoneName: name,
                                                      ownerName: CKCurrentUserDefaultName))
    }

    /// Whether a zone of this account's has a share with anyone else in it (people only invited
    /// too: once one accepts, they're in). Nil if that couldn't be read.
    private func sharedWithOthers(_ zone: CKRecordZone.ID) async -> Bool? {
        do {
            let share = try await container.privateCloudDatabase.record(
                for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)) as? CKShare
            return share?.participants.contains { $0.role != .owner } ?? false
        } catch let error as CKError where Self.isMissing(error) {
            return false
        } catch {
            return nil
        }
    }

    /// Writes a join to the account's state (over the version read), then follows it here.
    /// Not saved (offline): it stays noted, and is tried again by the next reconcile.
    private func commitJoin(_ intent: JoinIntent, over read: StateRead, zones: [SharedZone],
                            changes: Int) async -> Bool {
        guard let state = read.state else { return false }
        // One household at a time, and the account's own library shared with others is one:
        // checked here as well as before accepting, for a join answered or finished on a device
        // that didn't accept it. Not joined, then (it's asked about again, as accepted).
        switch await sharesOwnLibrary(state) {
        case true?:
            guard accountChanges == changes else { return false }
            saved.joining = nil
            persist()
            progress.notice = Self.sharingOwn
            // The rest as usual (it's not joined: the account's where it was).
            return await settle(Seen(read: read, zones: zones), changes: changes)
        case nil:
            due = true
            householdFailed(
                "Couldn't join the household yet: check you're online, then use Sync Now")
            return false
        case false?:
            guard accountChanges == changes else { return false }
        }
        let next = HouseholdPlan.joined(state, by: intent, base: saved.base,
                                        fetchedAsOf: saved.fetchedAsOf, now: .now)
        switch await writeState(next, over: read.record) {
        case .saved:
            guard accountChanges == changes else { return false }
            // (The intent is cleared by settle, which tells this device chose it by `writer`.)
            return await settle(Seen(read: StateRead(record: nil, state: next), zones: zones),
                                changes: changes)
        case .changed:
            // Changed on another device meanwhile: looked at again (settle tries this again, or
            // drops it if the account's gone elsewhere).
            guard let seen = await look(), accountChanges == changes else {
                due = true
                return false
            }
            return await settle(seen, changes: changes)
        case .failed:
            due = true
            householdFailed(Self.failed("Couldn't join the household yet", stateWriteError,
                                        then: "use Sync Now"))
            return false
        }
    }

    // MARK: The account's state

    /// What reconcile goes by: the account's state, and the households it's listed in (the
    /// shared database's zones, which is what says whether it's in one).
    private struct Seen {
        var read: StateRead
        var zones: [SharedZone]
    }

    struct StateRead {
        var record: CKRecord?
        var state: AccountState?
        var failed = false

        /// There, but not readable by this build (a newer setPilot's).
        var unreadable: Bool { record != nil && state == nil }
    }

    enum SaveResult { case saved, changed, failed }

    /// The account's state record: none if there isn't one, `failed` if it couldn't be read
    /// (tried a few times).
    private func readState() async -> StateRead {
        let id = CKRecord.ID(recordName: Self.stateRecordName, zoneID: Self.controlZone)
        for attempt in 0..<4 {
            do {
                let record = try await container.privateCloudDatabase.record(for: id)
                let data: Data? = record.encryptedValues["value"]
                // A newer format than this build's is unreadable, though it decodes (its new fields
                // ignored): written over, they'd be lost.
                let state = data.flatMap { try? JSONDecoder().decode(AccountState.self, from: $0) }
                return StateRead(record: record,
                                 state: state.flatMap { HouseholdPlan.readable($0) ? $0 : nil })
            } catch let error as CKError where Self.isMissing(error) {
                return StateRead()
            } catch {
                if attempt < 3 { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        return StateRead(failed: true)
    }

    /// Saves the account's state, only if it's still as read (`over`; none: only if there still
    /// isn't one). Of two devices writing at once, one is told it changed: the first wins.
    private func writeState(_ state: AccountState, over existing: CKRecord?) async -> SaveResult {
        let db = container.privateCloudDatabase
        let id = CKRecord.ID(recordName: Self.stateRecordName, zoneID: Self.controlZone)
        stateWriteError = nil
        guard let data = try? JSONEncoder().encode(state) else { return .failed }
        if existing == nil { _ = try? await db.save(CKRecordZone(zoneID: Self.controlZone)) }
        let record = existing ?? CKRecord(recordType: Self.stateRecordType, recordID: id)
        record.encryptedValues["value"] = data
        do {
            let (results, _) = try await db.modifyRecords(saving: [record], deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged)
            if case .failure(let error as CKError)? = results[id] {
                if error.code == .serverRecordChanged { return .changed }
                stateWriteError = error
                return .failed
            }
            if case .failure? = results[id] { return .failed }
            return .saved
        } catch let error as CKError where error.code == .serverRecordChanged {
            return .changed
        } catch {
            stateWriteError = error as? CKError
            return .failed
        }
    }

    /// The account's state and its households, as they are now. Nil if either couldn't be read.
    private func look() async -> Seen? {
        let read = await readState()
        guard !read.failed,
              let zones = try? await container.sharedCloudDatabase.allRecordZones() else {
            due = true
            return nil
        }
        due = false
        looked = .now
        // (A shared database can hold others' shares too: only libraries'.)
        let households = zones.map {
            SharedZone(zoneName: $0.zoneID.zoneName, ownerName: $0.zoneID.ownerName)
        }.filter { HouseholdPlan.isLibrary($0.zoneName) }
        return Seen(read: read, zones: households)
    }

    /// The account's state as read, written first if there's none yet (or iCloud's data was
    /// deleted): where this device is, or the account's first own library. Nil if it couldn't
    /// be, or it's a newer setPilot's.
    private func established(_ seen: Seen, changes: Int) async -> StateRead? {
        if seen.read.unreadable {
            needsUpdate()
            return nil
        }
        outdated = false
        if seen.read.state != nil { return seen.read }
        // (Only if there's still none: another device writing it first is followed.)
        let first = HouseholdPlan.first(base: saved.base, zones: seen.zones)
        let wrote = await writeState(first, over: nil)
        let why = wrote == .failed ? stateWriteError : nil
        let read = await readState()
        guard accountChanges == changes, !read.failed, !read.unreadable, read.state != nil else {
            due = true
            // Not the network (iCloud storage full, say): said, as trying again
            // won't help by itself.
            if accountChanges == changes, let why, !Self.isNetwork(why) {
                householdFailed(Self.failed("Couldn't start syncing", why, then: "use Sync Now"))
            }
            stateWriteError = why // (for the caller's notice)
            return nil
        }
        return read
    }

    /// One at a time (a join or leave waits for a reconcile under way).
    private func begin() async {
        while working { try? await Task.sleep(for: .milliseconds(100)) }
        working = true
    }

    private func end() {
        working = false
        if again {
            again = false
            Task { await reconcile() }
        }
    }

    /// Brings this device to where the account is: at launch, on coming back to the app, with
    /// Sync Now, when its zone goes, and when the account's state changes. Everything it does
    /// can be done again (after a quit part way, or by two devices at once) with the same
    /// result. Returns whether the device is settled in the account's library.
    @discardableResult
    func reconcile() async -> Bool {
        guard engine != nil, saved.switchPending != true,
              saved.signedOut == nil else { return false }
        if working {
            again = true
            return false
        }
        working = true
        defer { end() }
        let changes = accountChanges
        guard let seen = await look(), accountChanges == changes else { return false }
        // Another Apple ID signed in while the app was closed: the engine may not have said so
        // yet, and the last one's library mustn't be settled into this one's. Not known (the
        // check failed): nothing's done until it can be.
        guard let user = try? await container.userRecordID() else {
            due = true
            return false
        }
        guard accountChanges == changes else { return false }
        // (Noted even when none was, so a later switch while closed is told.)
        if Self.noteUser(user) {
            accountChanges += 1
            switchedAccounts()
            return false
        }
        return await settle(seen, changes: changes)
    }

    /// Back in the app: the account may have changed household on another device meanwhile (a
    /// push saying so may not have come: iOS holds them back), or a question here may have
    /// been answered there.
    func becameActive() async {
        if let looked, looked > Date.now.addingTimeInterval(-60), !due { return }
        await reconcile()
    }

    /// Pushes (silent) when the account's state changes, from a subscription to its Control
    /// zone: a device in a household syncs the shared database, so the engine wouldn't hear.
    /// Saved once a launch (the same ID again replaces it; the zone made again, so is it).
    private func subscribeToControl() {
        controlSubscribed = true
        let subscription = CKRecordZoneSubscription(zoneID: Self.controlZone,
                                                    subscriptionID: Self.controlSubscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        let changes = accountChanges
        Task {
            do {
                _ = try await container.privateCloudDatabase.save(subscription)
            } catch {
                // tried again by the next reconcile
                if accountChanges == changes { controlSubscribed = false }
            }
        }
    }

    /// A remote notification (the app delegates'): whether it was the Control zone's, which
    /// has the account's state looked at again. Others are the engine's own.
    func remoteNotification(_ userInfo: [AnyHashable: Any]) async -> Bool {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID
                == Self.controlSubscriptionID else { return false }
        await reconcile()
        return true
    }

    /// The steps of reconcile, from what was just read. Settled: a household step that couldn't
    /// be done before has gone through, so it isn't said any more.
    private func settle(_ seen: Seen, changes: Int) async -> Bool {
        let settled = await settleSteps(seen, changes: changes)
        // The line on screen too, if it still says so (a round may not follow to rewrite it).
        if settled, let text = householdProblem {
            householdProblem = nil
            if status == text { status = idleStatus }
        }
        return settled
    }

    private func settleSteps(_ seen: Seen, changes: Int) async -> Bool {
        guard let read = await established(seen, changes: changes), var state = read.state,
              saved.switchPending != true else { return false }
        // (The Control zone is there now: pushes when the account's state changes.)
        if !controlSubscribed { subscribeToControl() }
        var zones = seen.zones
        // The state's last change was chosen on this device: its intent's in it (`writer`).
        var chooser = false
        // A join begun here (accepted), not written yet.
        if let intent = saved.joining {
            var done = true
            switch HouseholdPlan.joinStep(intent, state: state, zones: zones) {
            case .commit:
                return await commitJoin(intent, over: read, zones: zones, changes: changes)
            case .chosen:
                chooser = true
            case .notListed:
                progress.notice =
                    "Joining the household didn't go through: open its invitation again."
            case .joinedElsewhere:
                break
            case .wentElsewhere(let leaves, let beingLeft):
                // Noted until what was accepted for it is left (or it'd be asked about).
                let household = intent.household
                if leaves {
                    done = await leave(household, changes: changes,
                                       when: { HouseholdPlan.declineLeaves(household, $0) })
                    if done { zones.removeAll { $0 == household } }
                }
                guard accountChanges == changes, saved.switchPending != true else { return false }
                if done, beingLeft {
                    progress.notice = "Your account's household was changed on another of your devices meanwhile, and it's leaving the one you were joining here. Open its invitation again if you want to be in it."
                } else if done {
                    progress.notice = "Your account's household was changed on another of your devices meanwhile, so the one you were joining here wasn't joined. Open its invitation again if you still want to."
                } else {
                    due = true
                }
            }
            if done {
                saved.joining = nil
                persist()
            }
        }
        // A leave chosen here, and the state's moved on: by it, or by another device first.
        if let intent = saved.leaving, let chose = HouseholdPlan.chose(intent, state: state) {
            if chose { chooser = true }
            saved.leaving = nil
            persist()
        }
        // The last library's items still to be brought three days on: taken as brought.
        if let mark = HouseholdPlan.overdueMark(state, base: saved.base, seeding: saved.seeding,
                                                now: .now) {
            let marked = await markSeeded(epoch: state.epoch, asOf: mark.asOf, late: mark.late,
                                          changes: changes)
            guard accountChanges == changes, saved.switchPending != true else { return false }
            if let now = marked.wrote {
                state = now
                if !mark.late { // (this device was bringing them)
                    saved.seeding = nil
                    persist()
                }
            } else if marked.done {
                again = true // (said already, or moved on: looked at again)
            }
        }
        // Households the account has left: left here, if still listed (and still left as read
        // again just before: one joined again since isn't).
        for zone in HouseholdPlan.toLeave(state, zones: zones) {
            if await leave(zone, changes: changes, when: { HouseholdPlan.stillLeft(zone, $0) }) {
                zones.removeAll { $0 == zone }
            }
        }
        guard accountChanges == changes, saved.switchPending != true else { return false }
        saved.account = state
        // Not in the household it's in by its state (its owner stopped sharing, or removed the
        // account): asked on every device, and the first answer is the account's (leaveHousehold).
        if HouseholdPlan.removed(state, zones: zones) {
            saved.removed = true
            saved.verify = nil
            persist()
            askRemoved()
            return false
        }
        let wasRemoved = saved.removed == true
        saved.removed = nil
        progress.leftHousehold = false
        // Read: from here this device goes by it (follow makes this
        // device's library the account's).
        let firstRead = unread
        unread = false
        switch HouseholdPlan.step(state, base: saved.base, verify: saved.verify == true,
                                  wasRemoved: wasRemoved,
                                  firstRead: firstRead, seeded: saved.seeded) {
        case .follow(let prefetch):
            // (It's still listed: not left until the last library's items have been brought.)
            if prefetch {
                _ = try? await engine?.fetchChanges()
                guard accountChanges == changes, saved.account == state,
                      saved.switchPending != true else { return false }
            }
            follow(state, chooser: chooser)
            // Asked here, and answered on another device: said so.
            if wasRemoved, !chooser { answeredElsewhere(state) }
        case .resume:
            saved.verify = nil
            resume()
        case .seed:
            persist()
            seed()
        case .requeue:
            persist()
            requeueUnsent()
        }
        // Accepted, and not the account's household: asked whether to join it.
        if let stray = HouseholdPlan.stray(state, zones: zones, joining: saved.joining?.household) {
            if saved.held == nil, askedAbout != stray {
                askedAbout = stray
                askAboutHousehold(stray)
            }
        } else if saved.pendingHousehold != nil {
            saved.pendingHousehold = nil
            persist()
            if case .noRecord? = progress.householdQuestion { progress.householdQuestion = nil }
        }
        await finishSeeding()
        await tidyZones(state, changes: changes)
        guard accountChanges == changes, saved.switchPending != true else { return false }
        if let gone, !waiting {
            self.gone = nil
            lostZone(gone.zone, resend: gone.resend)
        }
        pruneIfDue()
        Task { await refreshHousehold() }
        return !waiting
    }

    /// Leaves a household, if the account's state, read again just before, still says to
    /// (`still`): a device that's joined it again meanwhile isn't undone. Whether it's left.
    private func leave(_ zone: SharedZone, changes: Int,
                       when still: (AccountState) -> Bool) async -> Bool {
        let now = await readState()
        guard accountChanges == changes, !now.failed, let state = now.state,
              still(state) else { return false }
        return await leaveZone(zone)
    }

    /// Leaves a household (deleting its zone from the shared database takes this account out
    /// of it). Whether it's left (already gone counts).
    private func leaveZone(_ zone: SharedZone) async -> Bool {
        do {
            _ = try await container.sharedCloudDatabase.deleteRecordZone(
                withID: CKRecordZone.ID(zoneName: zone.zoneName, ownerName: zone.ownerName))
            return true
        } catch let error as CKError where Self.isMissing(error) {
            return true
        } catch {
            return false // tried again by the next reconcile
        }
    }

    /// The account's own libraries it no longer uses are deleted (no copy from before a
    /// household is kept): every library zone of its private database but the current one. Not
    /// while the last one's items are still being brought over.
    /// Stops at an account change (`changes`): the names are the last account's, and mustn't be
    /// deleted from another's database.
    private func tidyZones(_ state: AccountState, changes: Int) async {
        guard HouseholdPlan.mayTidy(state),
              let zones = try? await container.privateCloudDatabase.allRecordZones(),
              accountChanges == changes else { return }
        let names = Set(HouseholdPlan.oldLibraries(state, in: zones.map(\.zoneID.zoneName)))
        let old = zones.map(\.zoneID).filter { names.contains($0.zoneName) }
        guard !old.isEmpty else { return }
        // (Still as read: a library made since, by a device that's moved the
        // account on, isn't old.)
        let read = await readState()
        guard accountChanges == changes, read.state == state else { return }
        for zone in old {
            // Not one shared with others (or not known not to be): that would end their household.
            let shared = await sharedWithOthers(zone)
            guard accountChanges == changes else { return }
            guard HouseholdPlan.mayDelete(sharedWithOthers: shared) else { continue }
            _ = try? await container.privateCloudDatabase.deleteRecordZone(withID: zone)
        }
    }

    /// The account's state is a newer setPilot's (this build can't read it): not written over,
    /// and nothing's sent until this one's updated.
    private func needsUpdate() {
        progress.leftHousehold = false
        if !outdated {
            progress.notice = "Your account's library was changed on another of your devices, with a newer version of setPilot. Update setPilot on this device to follow it."
        }
        outdated = true
        // Said in the status too, until it's followed (nothing syncs meanwhile).
        householdFailed("Update setPilot to sync this device's library")
    }

    /// Following what another device answered, though this one was asked (or Leave
    /// was tapped): said so.
    private func answeredElsewhere(_ state: AccountState) {
        progress.notice = "This was already answered on another of your devices: \(HouseholdPlan.answered(state))."
    }

    // MARK: Following the account

    /// What's here to take to another library: items (with when each changed), when their
    /// places did where that's not the same (by record name), newer builds' items this one
    /// can't read, and deletions that hadn't gone up.
    private struct Carried {
        var items: [Kind: [String: (Item, Date)]] = [:]
        var orders: [String: Date] = [:]
        var unreadable: [String: (Item, Meta)] = [:]
        var deleting: Set<String> = []

        var count: Int { items.values.reduce(0) { $0 + $1.count } }
    }

    /// What's here that the library it was synced with hasn't had (HouseholdPlan.carried), and
    /// what was deleted here and hadn't gone.
    private func carried(all: Bool, after late: Date?) -> Carried {
        var out = Carried()
        let known = saved.base != nil
        var here: [String: HouseholdPlan.Here] = [:]
        var items: [String: (Kind, String, Item)] = [:]
        // A newer build's version brought from the last library and not sent yet, or held: that
        // version is what's taken (unreadableHere), not the older copy here.
        let newer = Set((saved.unreadable ?? [:]).keys.filter {
            saved.held?[$0] != nil || saved.meta[$0]?.unsent == true
        })
        for kind in Kind.allCases {
            for (id, item) in current(kind) {
                let name = Self.recordName(kind, id)
                guard !newer.contains(name) else { continue }
                items[name] = (kind, id, item)
                var entry = HouseholdPlan.Here(order: item.order, held: saved.held?[name]?.at)
                if entry.held == nil, known, let meta = saved.meta[name] {
                    let hash = Self.hash(kind, item)
                    // (iCloud's time only with a cut-off.) iCloud's version set aside as unreadable
                    // here has its hash and place in meta: the older one kept here isn't an edit
                    // made here, and nor is its place here. Nor is it what's late: iCloud's own
                    // version is, brought below.
                    let setAside = saved.unreadable?[name] != nil
                    entry.synced = HouseholdPlan.Synced(edited: meta.hash != hash && !setAside,
                                                        order: setAside ? item.order : meta.order,
                                                        modified: meta.modified,
                                                        orderModified: meta.orderModified,
                                                        unsent: meta.unsent,
                                                        serverModified: late == nil || setAside
                                                            ? nil : meta.serverModified)
                }
                here[name] = entry
            }
        }
        for (name, pick) in HouseholdPlan.carried(here, known: known, all: all, after: late,
                                                  now: .now) {
            guard let (kind, id, item) = items[name] else { continue }
            out.items[kind, default: [:]][id] = (item, pick.modified)
            if let moved = pick.orderModified { out.orders[name] = moved }
        }
        guard known else { return out }
        // A newer build's items as iCloud has them: all, or those it had later than the cut-off.
        // (One brought here and not sent yet is only here: unreadableHere.)
        for (name, item) in saved.unreadable ?? [:] {
            guard let meta = saved.meta[name], !meta.unsent else { continue }
            if all || late.map({ (meta.serverModified ?? .distantPast) > $0 }) == true {
                out.unreadable[name] = (item, meta)
            }
        }
        out.deleting = saved.deleting
        return out
    }

    /// A newer build's item that's only on this device (unreadableHere): its key, its stamp, and
    /// for one of iCloud's versions, that version as it is.
    private struct OnlyHere {
        var id: String
        var stamp: ChangeStamp
        var item: Item? = nil
    }

    /// A newer build's items that are only on this device, which this build can't read (so
    /// they're not in `current`, or carried), by record name: made or changed here and not sent
    /// (from `meta`, or held from an earlier question), and iCloud's versions brought from the
    /// last library and not sent yet (or held).
    private func unreadableHere() -> [String: OnlyHere] {
        var out: [String: OnlyHere] = [:]
        let held = saved.held ?? [:]
        let brought = saved.unreadable ?? [:]
        for kind in Kind.allCases {
            let undecoded = undecodedHere(kind)
            guard !undecoded.isEmpty else { continue }
            let here = current(kind)
            for (name, meta) in saved.meta where undecoded.contains(name) && meta.unsent
                && here[meta.id] == nil
                && brought[name] == nil && held[name] == nil {
                out[name] = OnlyHere(id: meta.id,
                                     stamp: ChangeStamp(hash: meta.hash, at: meta.modified,
                                                        order: meta.order, mac: meta.mac))
            }
            for (name, stamp) in held where undecoded.contains(name) && brought[name] == nil {
                if let id = itemID(name, kind), here[id] == nil {
                    out[name] = OnlyHere(id: id, stamp: stamp)
                }
            }
        }
        for (name, item) in brought {
            guard let kind = Self.kind(of: name) else { continue }
            if let stamp = held[name] {
                if let id = kind.hashed ? stamp.mac : itemID(name, kind) {
                    out[name] = OnlyHere(id: id, stamp: stamp, item: item)
                }
            } else if let meta = saved.meta[name], meta.unsent {
                out[name] = OnlyHere(id: meta.id,
                                     stamp: ChangeStamp(hash: meta.hash, at: meta.modified,
                                                        order: meta.order, mac: meta.mac),
                                     item: item)
            }
        }
        return out
    }

    /// The account's library is another than this device's (`state`): followed, as
    /// HouseholdPlan.follow says, however many joins and leaves this device missed.
    private func follow(_ state: AccountState, chooser: Bool) {
        // (Not while "another Apple ID" is open: nothing here goes to it until that's answered.)
        guard saved.switchPending != true,
              let plan = HouseholdPlan.follow(state, base: saved.base, chooser: chooser,
                                              arrival: saved.arrival,
                                              fetchedAsOf: saved.fetchedAsOf) else { return }
        let target = state.target
        // A newer build's items only here (found before a reset): held and asked about with the
        // rest, or kept with what's added.
        let unreadable = unreadableHere()
        if plan.reset {
            saved.base = nil
            saved.meta = [:]
            saved.deleting = []
            saved.unreadable = nil
            saved.fetchedAsOf = nil
        }
        switch plan.action {
        case .resume:
            saved.base = target
            // (Read just now: signed back in meanwhile, nothing's held back for it any more.)
            saved.verify = nil
            resume()
        case .replace:
            moveKeeping(Carried(), to: target, adding: false)
        case .keepHereOnly:
            moveKeeping(carried(all: plan.all, after: plan.after), to: target, adding: true,
                        alsoKept: unreadable, known: true)
        case .ask:
            let mine = carried(all: plan.all, after: plan.after)
            if mine.count == 0, unreadable.isEmpty {
                moveKeeping(Carried(), to: target, adding: false)
            } else {
                moveKeeping(mine, to: target, adding: true, holding: true, alsoKept: unreadable)
                askHeld()
            }
        case .merge:
            moveKeeping(carried(all: plan.all, after: plan.after), to: target, adding: true,
                        alsoKept: unreadable)
            if let seeding = plan.seeding {
                saved.seeding = seeding
                persist()
            }
        }
    }

    /// Switches to a library, keeping here only `mine`, which goes up to it (stamped when it
    /// changed, so the later change wins); the rest comes from the library, fetched afresh.
    /// `adding`: the library's data this build can't read stays too (what's here is added or
    /// kept, not replaced). `holding`: kept here and not sent, until the question about it is
    /// answered; that data doesn't stay then, as neither answer brings the old library, but for
    /// `alsoKept`, a newer build's items only here (unreadableHere), held with them.
    /// Not holding, `alsoKept` stays tracked as unsent, to go up once an update can read it (one
    /// of iCloud's versions goes as it is, now).
    /// `known`: kept here as if already there, not sent until changed.
    /// What's kept of sync is saved first, then the library here cut down to it: a quit in
    /// between is finished at launch (`finishSwitch`).
    private func moveKeeping(_ mine: Carried, to target: Base, adding: Bool, holding: Bool = false,
                             alsoKept: [String: OnlyHere] = [:], known: Bool = false) {
        // (Not while "another Apple ID" is open: the switch would drop the question unanswered.)
        guard saved.switchPending != true else { return }
        var next = Saved()
        next.base = target
        next.account = saved.account
        next.joining = saved.joining
        next.leaving = saved.leaving
        next.pendingHousehold = saved.pendingHousehold
        // (the same library, after a question)
        if saved.base == target { next.seeding = saved.seeding }
        next.seeded = true
        let keepUnreadable = adding && !holding
        next.finishSwitch = keepUnreadable
        let zone = Self.zone(of: target.home)
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        for (kind, list) in mine.items {
            for (id, (item, modified)) in list {
                let name = Self.recordName(kind, id)
                if holding {
                    next.held = (next.held ?? [:]).merging(
                        [name: ChangeStamp(hash: Self.hash(kind, item), at: modified)]) { $1 }
                    continue
                }
                next.meta[name] = Meta(id: id, hash: Self.hash(kind, item), order: item.order,
                                       modified: modified,
                                       orderModified: mine.orders[name] ?? modified, unsent: !known,
                                       mac: item.mac)
                if !known {
                    pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zone)))
                }
            }
        }
        if !holding, !known {
            // A newer build's items, as they are (record(for:)).
            for (name, (item, meta)) in mine.unreadable {
                next.unreadable = (next.unreadable ?? [:]).merging([name: item]) { $1 }
                next.meta[name] = Meta(id: meta.id, hash: meta.hash, order: meta.order,
                                       modified: meta.modified,
                                       orderModified: meta.orderModified, mac: meta.mac)
                pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zone)))
            }
            next.deleting = mine.deleting
            pending +=
                mine.deleting.map { .deleteRecord(CKRecord.ID(recordName: $0, zoneID: zone)) }
        }
        // (After the rest: a newer build's version wins over an older copy here of the same item.)
        for (name, only) in alsoKept where adding {
            if let item = only.item {
                next.unreadable = (next.unreadable ?? [:]).merging([name: item]) { $1 }
            }
            if holding {
                next.held = (next.held ?? [:]).merging([name: only.stamp]) { $1 }
                continue
            }
            next.meta[name] = Meta(id: only.id, hash: only.stamp.hash,
                                   order: only.stamp.order ?? only.item?.order ?? 0,
                                   modified: only.stamp.at, orderModified: only.stamp.at,
                                   unsent: !known, mac: only.stamp.mac)
            if only.item != nil, !known {
                pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zone)))
            }
        }
        saved = next
        persist()
        // Only what isn't kept is taken out (`mine` is what's here already): a quit part way
        // leaves nothing missing here that's known as synced, which would go as a deletion.
        cutDownHere(adding: keepUnreadable)
        saved.finishSwitch = nil
        persist()
        progress.householdQuestion = nil // answered by this, or moot
        progress.leftHousehold = false
        makeEngine()
        ensureZone()
        if !pending.isEmpty { engine?.state.add(pendingRecordZoneChanges: pending) }
    }

    /// Signed back in, with the account where this device left it: on from what was synced
    /// (kept meanwhile). The engine starts afresh, and a fetch from scratch reports no
    /// deletions: what was synced here and isn't in it has been deleted since, and goes here
    /// too (only once it's all come, and this device is syncing: pruneIfDue).
    private func resume() {
        saved.state = nil
        saved.pruneDue = true
        persist()
        makeEngine()
        requeueUnsent()
        pruneIfDue()
    }

    /// The deletions a fetch from scratch (resume) doesn't report, once this device is syncing:
    /// a whole fetch first (what's come so far may not be all), then what's missing from it
    /// goes here. Not through (offline, say): tried again after the next fetch (`due`).
    private func pruneIfDue() {
        guard saved.pruneDue == true, !pruning, !waiting, let engine else { return }
        pruning = true
        let changes = accountChanges
        Task {
            let fetched = (try? await engine.fetchChanges()) != nil
            pruning = false
            guard engine === self.engine, accountChanges == changes,
                  saved.pruneDue == true else { return }
            guard fetched else {
                due = true
                return
            }
            guard !waiting, let names = refetched else { return }
            refetched = nil
            saved.pruneDue = nil
            pruneMissing(names)
        }
    }

    /// This device has brought the last library's items to this one (all sent): said in the
    /// account's state, so its other devices bring only what they have that's newer.
    private func finishSeeding() async {
        guard let seeding = saved.seeding else { return }
        guard saved.base?.epoch == seeding.epoch else {
            saved.seeding = nil // the account's moved on
            return persist()
        }
        // Not all gone yet. (A newer build's item made here can't go from this build, so it isn't
        // waited for: it goes once an update can read it.)
        guard !waiting, !saved.meta.contains(where: { $0.value.unsent && outgoing($0.key) != nil })
        else { return }
        let changes = accountChanges
        let marked = await markSeeded(epoch: seeding.epoch, asOf: seeding.asOf, changes: changes)
        // (Changed meanwhile, or not saved: tried again after the next round.)
        guard marked.done, accountChanges == changes,
              saved.seeding?.epoch == seeding.epoch else { return }
        if let state = marked.wrote {
            if saved.account?.epoch == state.epoch { saved.account = state }
            // The household they came from is left now (it was read from
            // until they'd been brought).
            if case .household? = state.previous { Task { await reconcile() } }
        }
        saved.seeding = nil
        persist()
    }

    /// Says in the account's state, read again now and saved over that, that the last
    /// library's items (at `epoch`) have been brought, as of `asOf`: the household they came
    /// from is to be left then. `done`: said, already said, or moot (the account's moved on);
    /// not if it couldn't be read or saved. `wrote`: the state as saved, if it was. `late`:
    /// taken as brought at the deadline, not brought (AccountState.seededLate).
    /// Said already, but late or with no time: said again by a device that has brought them all,
    /// as of its time, so the others bring only what's newer.
    private func markSeeded(epoch: Int, asOf: Date?, late: Bool = false,
                            changes: Int) async -> (done: Bool, wrote: AccountState?) {
        let read = await readState()
        guard !read.failed, !read.unreadable, accountChanges == changes else { return (false, nil) }
        // (Nothing to write: said already, or the account's moved on.)
        guard let state = read.state,
              let next = HouseholdPlan.marked(state, epoch: epoch, asOf: asOf,
                                              late: late) else { return (true, nil) }
        guard await writeState(next, over: read.record) == .saved,
              accountChanges == changes else { return (false, nil) }
        return (true, next)
    }

    // MARK: Questions

    enum HouseholdQuestion: Equatable {
        /// In a household (joined on another device, or this device new to it), and this many
        /// items here weren't in it.
        case newItems(Int)
        /// The account has accepted a household's invitation and hasn't joined it.
        case noRecord
        /// In the account's own library, which replaced the one this device had (on another
        /// device: left starting fresh, say), and this many items here hadn't gone up.
        case leftFresh(Int)
    }

    /// Asks whether to join `household`, accepted and not joined (.noRecord).
    private func askAboutHousehold(_ household: SharedZone) {
        saved.pendingHousehold = household
        persist()
        // Whether it's only to view, read first so the question's right from the start. Not if
        // it's been joined, left or declined meanwhile, or another account signed in.
        let changes = accountChanges
        let asked = askedByPerson
        Task {
            let viewOnly = await onlyViews(household)
            guard accountChanges == changes, saved.pendingHousehold == household,
                  saved.held == nil else { return }
            // Not read (offline, say): not asked yet, as offering to add this device's items to
            // one that refuses them would strand them. Asked once a fetch goes through (`due`),
            // or from Settings' open question meanwhile.
            guard let viewOnly else {
                askedAbout = nil
                due = true
                // Asked for just now: said, as the question doesn't come.
                if asked { progress.notice = Self.notCheckedYet }
                return
            }
            await readRoleIfSharing()
            guard accountChanges == changes, saved.pendingHousehold == household,
                  saved.held == nil else { return }
            progress.pendingViewOnly = viewOnly
            progress.householdQuestion = .noRecord
            Self.showQuestion()
        }
    }

    /// Whether this account may only view household `zone`, as its share says: one accepted and
    /// not joined, from an invitation made before they were for changing things. False if there's
    /// no share; nil if it couldn't be read (tried a few times, as the state is).
    private func onlyViews(_ zone: SharedZone) async -> Bool? {
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare,
                             zoneID: Self.zone(of: .household(zone)))
        for attempt in 0..<3 {
            do {
                let record = try await container.sharedCloudDatabase.record(for: id)
                return (record as? CKShare)?.currentUserParticipant?.permission == .readOnly
            } catch let error as CKError where Self.isMissing(error) {
                return false
            } catch {
                if attempt < 2 { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        return nil
    }

    /// Asks about what's held here (Saved.held): to go to the library this device is in now,
    /// or not. With none left (deleted here meanwhile), there's nothing to ask.
    /// `showing`: not asked afresh, only kept right if it's up.
    private func askHeld(showing: Bool = true) {
        guard let held = saved.held, let base = saved.base else { return }
        guard !held.isEmpty else {
            saved.held = nil
            persist()
            if progress.householdQuestion != .noRecord { progress.householdQuestion = nil }
            // The library fetched again: its own version of one that was held wasn't taken.
            // (Not from within the change here that emptied it.)
            Task {
                guard saved.held == nil, saved.base == base, saved.signedOut == nil,
                      saved.switchPending != true else { return }
                resume()
            }
            return
        }
        let question: HouseholdQuestion = sharedZone != nil
                                              ? .newItems(held.count)
                                              : .leftFresh(held.count)
        if showing {
            progress.householdQuestion = question
            Self.showQuestion()
        } else if progress.householdQuestion != nil, progress.householdQuestion != .noRecord {
            progress.householdQuestion = question
        }
    }

    /// The questions are asked in the main window: on the Mac, opened for them (the app may be
    /// in the menu bar only).
    static func showQuestion() {
        #if os(macOS)
        HandoffRouter.shared.open(.controls)
        #endif
    }

    /// The answer to HouseholdQuestion: add this device's (held) items, leave them out, or (nil)
    /// not now, to be asked again at the next launch, with Sync Now, or from Settings' row
    /// (askAgain). For a household accepted and not joined:
    /// join it adding, or replacing.
    func answerHousehold(_ question: HouseholdQuestion?, addMine: Bool?) {
        progress.householdQuestion = nil
        guard let addMine, saved.switchPending != true, saved.signedOut == nil else { return }
        if case .noRecord? = question {
            guard let household = saved.pendingHousehold else { return }
            Task { await joinAccepted(household, addMine: addMine) }
            return
        }
        guard saved.held != nil, saved.base != nil else { return }
        releaseHeld(keeping: addMine)
        // (A household accepted and not joined, not asked about while this was open.)
        Task { await reconcile() }
    }

    /// The question about what's held here answered. Kept, they go up, as changed when they
    /// were here; or they're taken out, and the library's own versions of them (not taken
    /// while they were held) are fetched again. In place: the rest of the library here stays
    /// as it is meanwhile (answered offline, say), and what else changed here and hasn't gone
    /// stays either way.
    private func releaseHeld(keeping: Bool) {
        guard let held = saved.held else { return }
        // iCloud's versions of a newer build's items, brought from the last library
        // (kept as they are).
        let brought = held.filter { saved.unreadable?[$0.key] != nil }
        // A newer build's items made here (unreadableHere), by ID: not in `current`.
        var unreadable: [String: String] = [:]
        for kind in Kind.allCases {
            let undecoded = undecodedHere(kind)
            guard !undecoded.isEmpty else { continue }
            let here = current(kind)
            for name in held.keys where undecoded.contains(name) && brought[name] == nil {
                if let id = itemID(name, kind), here[id] == nil { unreadable[name] = id }
            }
        }
        saved.held = nil
        guard keeping else {
            dropAllHere { held[$0] != nil }
            for name in brought.keys { saved.unreadable?.removeValue(forKey: name) }
            if let model, !unreadable.isEmpty {
                applying = true
                model.library.takeFromCloud { $0.dropUnreadable(Set(unreadable.values)) }
                applying = false
            }
            persist()
            resume()
            return
        }
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        for kind in Kind.allCases {
            for (id, item) in current(kind) {
                let name = Self.recordName(kind, id)
                guard let stamp = held[name], brought[name] == nil else { continue }
                saved.meta[name] = Meta(id: id, hash: Self.hash(kind, item), order: item.order,
                                        modified: stamp.at,
                                        orderModified: stamp.at,
                                        systemFields: saved.meta[name]?.systemFields, mac: item.mac,
                                        serverModified: saved.meta[name]?.serverModified)
                saved.deleting.remove(name)
                pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
            }
        }
        // Those this build can't read stay unsent, and go once it can (after an update).
        for (name, id) in unreadable {
            guard let stamp = held[name] else { continue }
            saved.meta[name] = Meta(id: id, hash: stamp.hash, order: stamp.order ?? 0,
                                    modified: stamp.at,
                                    orderModified: stamp.at, mac: stamp.mac)
            saved.deleting.remove(name)
        }
        // iCloud's versions go now, as they are (record(for:)).
        for (name, stamp) in brought {
            guard let kind = Self.kind(of: name),
                  let id = kind.hashed ? stamp.mac : itemID(name, kind) else { continue }
            saved.meta[name] = Meta(id: id, hash: stamp.hash,
                                    order: stamp.order ?? saved.unreadable?[name]?.order ?? 0,
                                    modified: stamp.at, orderModified: stamp.at, mac: stamp.mac)
            saved.deleting.remove(name)
            pending.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
        }
        persist()
        // (Not sent yet: they're unsent, and go when it is.)
        guard !waiting, !pending.isEmpty else { return }
        ensureZone()
        engine?.state.add(pendingRecordZoneChanges: pending)
    }

    /// Joins a household the account has already accepted (on another device, which didn't
    /// finish), as answered here.
    private func joinAccepted(_ household: SharedZone, addMine: Bool) async {
        if !addMine, saved.held?.isEmpty == false {
            progress.notice = "Some of this device's items haven't reached iCloud yet, so it can't join replacing them: they'd be lost. Join adding yours, or first answer the question about them."
            return
        }
        await begin()
        defer { end() }
        let changes = accountChanges
        guard let seen = await look(), accountChanges == changes,
              let read = await established(seen, changes: changes),
              let state = read.state else {
            if accountChanges == changes, !outdated {
                progress.notice = Self.notJoinedYet
                askedAbout = nil
            }
            return
        }
        // Still there, and still not the account's (it may have been joined, or left, while the
        // question was up): otherwise as it is now.
        guard seen.zones.contains(household), state.home != .household(household),
              saved.joining == nil else {
            _ = await settle(Seen(read: read, zones: seen.zones), changes: changes)
            return
        }
        // Adding: only to one this account may change, as its share says now (it may have been
        // made view-only since the question, or not have been read then).
        if addMine {
            let viewOnly = await onlyViews(household)
            guard accountChanges == changes else { return }
            guard viewOnly == false else {
                if viewOnly == nil {
                    progress.notice = Self.notJoinedYet
                    askedAbout = nil
                } else {
                    // Asked again, as it is now: only replacing.
                    await readRoleIfSharing()
                    guard accountChanges == changes else { return }
                    progress.pendingViewOnly = true
                    progress.householdQuestion = .noRecord
                    Self.showQuestion()
                }
                return
            }
        }
        let intent = JoinIntent(household: household, addMine: addMine, epoch: state.epoch)
        saved.joining = intent
        saved.pendingHousehold = nil
        persist()
        _ = await commitJoin(intent, over: read, zones: seen.zones, changes: changes)
    }

    /// A household the account has accepted and not joined, declined (HouseholdQuestion.noRecord):
    /// left again, if the account's state, read again just before, still isn't in it (joined on
    /// another device meanwhile, it stays).
    func declineHousehold() async {
        progress.householdQuestion = nil
        guard let household = saved.pendingHousehold, saved.switchPending != true,
              saved.signedOut == nil else { return }
        await begin()
        defer { end() }
        let changes = accountChanges
        let now = await readState()
        guard accountChanges == changes else { return }
        if now.unreadable { return needsUpdate() }
        guard !now.failed, let state = now.state else {
            progress.notice =
                "Couldn't decline the household now: check you're online, then try again."
            askedAbout = nil // (asked again by Sync Now)
            return
        }
        if HouseholdPlan.declineLeaves(household, state) {
            let left = await leaveZone(household)
            guard accountChanges == changes else { return }
            guard left else {
                progress.notice =
                    "Couldn't decline the household now: check you're online, then try again."
                askedAbout = nil
                return
            }
        }
        saved.pendingHousehold = nil
        persist()
        again = true // (looked at again: followed, if it was joined meanwhile)
    }

    // MARK: Leaving a household

    /// Leaves the household (Settings' Leave Household), or answers "you're no longer in it":
    /// the account's own library becomes a copy of it (`keep`) or empty (start fresh), in a new
    /// zone. One save of the account's state, which its other devices follow; the household is
    /// left after (by whichever device gets to). Not done (offline, say): nothing changes, and
    /// it says so.
    func leaveHousehold(keep: Bool) async {
        progress.leftHousehold = false
        guard saved.switchPending != true, saved.signedOut == nil else { return }
        // Not while joining another household: that's finished first.
        if saved.joining != nil {
            progress.notice = "Joining the other household isn't through yet: check you're online, use Sync Now, then try again."
            return
        }
        // What was asked about (or is left): the account's state as this device knew it.
        guard let asked = saved.account, case .household = asked.home else { return }
        if saved.removed != true {
            // Up to date first: this copy is what it becomes.
            _ = try? await engine?.fetchChanges()
        }
        await begin()
        defer { end() }
        let changes = accountChanges
        stateWriteError = nil
        guard let seen = await look(), accountChanges == changes,
              let first = await established(seen, changes: changes),
              var state = first.state else {
            if accountChanges == changes, !outdated {
                progress.notice = Self.failed("Couldn't leave the household now", stateWriteError,
                                              then: "try again") + "."
            }
            return
        }
        // Changed on another device since (left there, or answered): followed, and said so.
        // (Unless it was this device's own leave, whose reply was lost.)
        guard state.epoch == asked.epoch, case .household = state.home else {
            let wasRemoved = saved.removed == true
            let mine = saved.leaving.map { $0.id == state.writer } ?? false
            _ = await settle(Seen(read: first, zones: seen.zones), changes: changes)
            if !wasRemoved, !mine, accountChanges == changes, saved.removed != true {
                answeredElsewhere(state)
            }
            return
        }
        var read = first
        var zones = seen.zones
        // Noted before it's written: the state saying it's this one's is what makes this
        // device the one that chose it (settle), even if the reply's lost.
        let intent = LeaveIntent(id: UUID(), epoch: state.epoch)
        saved.leaving = intent
        persist()
        for _ in 0..<3 {
            // (Always one: it's in a household, as checked above and on each retry below.)
            guard let next = HouseholdPlan.left(state, keep: keep,
                                                to: Self.firstZone + "-" + UUID().uuidString,
                                                writer: intent.id,
                                                base: saved.base, fetchedAsOf: saved.fetchedAsOf,
                                                now: .now) else { break }
            switch await writeState(next, over: read.record) {
            case .saved:
                guard accountChanges == changes else { return }
                _ = await settle(Seen(read: StateRead(record: nil, state: next), zones: zones),
                                 changes: changes)
                return
            case .changed:
                guard let now = await look(), accountChanges == changes else { return }
                // Only its bookkeeping changed (the last library's items brought, say): written
                // again over that.
                if let newer = now.read.state, newer.epoch == asked.epoch,
                   newer.home == state.home {
                    read = now.read
                    state = newer
                    zones = now.zones
                    continue
                }
                // Answered on another device at the same moment: that one's first.
                let wasRemoved = saved.removed == true
                _ = await settle(now, changes: changes)
                if !wasRemoved, saved.removed != true, let state = saved.account,
                   state.epoch != asked.epoch { answeredElsewhere(state) }
                return
            case .failed:
                progress.notice = Self.failed("Couldn't leave the household now", stateWriteError,
                                              then: "try again") + "."
                return
            }
        }
        progress.notice = "Couldn't leave the household now: check you're online, then try again."
    }

    /// Out of the household the account's in by its state, and nobody's answered yet: asked
    /// here (any of the account's devices may answer; the first does for them all). Nothing
    /// here changes or is sent meanwhile.
    private func askRemoved() {
        progress.leftSelf = tookSelfOut
        // A household the account went on to from another device, which this one was never in.
        // (Not with no library here: signed out and removed, or new to the account.)
        progress.leftElsewhere = saved.base != nil && !atHome
        progress.leftHousehold = true
        Self.showQuestion()
    }

    /// Stopped sharing in the system's sharing screen. Not the owner, that's this account taking
    /// itself out of the household (an administrator's Remove Me): asked as leaving it.
    func stoppedSharing() async {
        if sharedZone != nil, saved.signedOut == nil {
            saved.leftSelfAt = .now
            persist()
            // already asked: as leaving
            if saved.removed == true, atHome { progress.leftSelf = true }
            await reconcile()
        }
        await refreshHousehold()
    }

    /// The removal is this account's own Remove Me here: one seen within the hour after it.
    /// (Later, it may not have gone through, and the owner's removed the account since.)
    private var tookSelfOut: Bool {
        guard let at = saved.leftSelfAt else { return false }
        return at > Date.now.addingTimeInterval(-3600)
    }

    /// Asked again (Settings' rows): keeping a copy of the household it's no longer in, or not.
    func askLeftAgain() {
        // (Not while signed out or switched: leaveHousehold does nothing then.)
        guard saved.removed == true, saved.switchPending != true,
              saved.signedOut == nil else { return }
        askRemoved()
    }

    /// A question put off (Not Now) asked again (Settings' rows): about what's held here, or a
    /// household accepted and not joined (by reconcile, if it still is one).
    func askAgain() {
        guard saved.switchPending != true, saved.signedOut == nil else { return }
        if saved.held != nil {
            askHeld()
        } else if saved.pendingHousehold != nil {
            askedAbout = nil
            Task {
                askedByPerson = true
                await reconcile()
                askedByPerson = false
            }
        }
    }

    /// What's held here asked about again, unless a question's up already (Sync Now).
    private func askHeldAgain() {
        guard saved.held != nil, progress.householdQuestion == nil, saved.switchPending != true,
              saved.signedOut == nil else { return }
        askHeld()
    }

    /// The zone this device syncs with is gone. A household's: the account's out of it (asked),
    /// or has left it on another device (followed). Its own: the account's moved on (followed);
    /// or, still its library by the account's state, iCloud's data was deleted (in Settings,
    /// say): what was synced is forgotten, the library here stays, and all of it goes up
    /// again, with the next change here or (`resend`: a save found it missing) now.
    /// Noted, and done by settle once the account's state is read (a reconcile under way, or
    /// offline now, doesn't lose it).
    private func zoneGone(_ zone: CKRecordZone.ID, resend: Bool) async {
        gone = (zone, resend || (gone?.zone == zone && gone?.resend == true))
        await reconcile()
    }

    /// zoneGone, the account's state read: if the zone is still this device's library.
    private func lostZone(_ gone: CKRecordZone.ID, resend: Bool) {
        guard zoneID == gone, sharedZone == nil else { return }
        saved.fetchedAsOf = nil
        if resend {
            // Saved as new records (the old change tags would come back as "unknown item",
            // taken for deletions elsewhere).
            for name in saved.meta.keys {
                saved.meta[name]?.systemFields = nil
                saved.meta[name]?.serverModified = nil
                saved.meta[name]?.unsent = true
            }
            persist()
            requeueUnsent()
        } else {
            saved.meta = [:]
            // (But a newer build's version that's held: it's only here.)
            let held = saved.held ?? [:]
            saved.unreadable = saved.unreadable?.filter { held[$0.key] != nil }
            saved.deleting = []
            saved.seeded = false
            persist()
        }
    }

    /// Takes out of the library here the items whose record names `drop` picks.
    private func dropAllHere(_ drop: (String) -> Bool) {
        for kind in Kind.allCases {
            var changes: [String: Item?] = [:]
            for id in current(kind).keys where drop(Self.recordName(kind, id)) {
                changes.updateValue(nil, forKey: id)
            }
            apply(kind, changes)
        }
    }

    /// The library here cut down to what's kept of sync (`meta`, or held), after a switch of
    /// library. `adding`: data this build can't read stays (clearLibraryHere); otherwise only
    /// what's held of it does.
    private func cutDownHere(adding: Bool) {
        dropAllHere { saved.meta[$0] == nil && saved.held?[$0] == nil }
        guard !adding, let model else { return }
        let held = Set((saved.held ?? [:]).keys.compactMap { name in
            Self.kind(of: name).flatMap { itemID(name, $0) }
        })
        applying = true
        model.library.takeFromCloud { $0.forgetUnreadable(keeping: held) }
        applying = false
    }

    /// `keepingUnreadable`: the library's data this build can't read stays (it's never synced, so
    /// it's only here), as when what's here is added or kept.
    private func clearLibraryHere(keepingUnreadable: Bool = false) {
        guard let model else { return }
        applying = true
        model.library.takeFromCloud {
            if !keepingUnreadable { $0.forgetUnreadable() }
            $0.presets = []
            $0.customScenes = []
            $0.cctScales = [:]
        }
        model.setNamesFromCloud([:])
        model.setSigningKeysFromCloud([:])
        model.setKnownBulbsFromCloud([])
        applying = false
        noteScalesSeen()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
        updateProgress()
    }

    /// After fetching or sending: the idle line (a household problem, or idleStatus), unless a save
    /// failed (its reason stays shown until the next round of sending).
    private func finishRound() {
        lastSync = .now
        guard !sendFailed else { return }
        status = householdProblem ?? idleStatus
        // The last library's items all gone up: said in the account's state.
        if saved.seeding != nil, !working { Task { await finishSeeding() } }
    }

    /// A household step that couldn't be done yet (offline, say): said until it's tried again.
    private func householdFailed(_ text: String) {
        householdProblem = text
        status = text
    }

    /// Nothing's sent while this device's library is being sorted out: not "Up to date" then.
    private var waitingStatus: String? {
        if let note = saved.signedOut {
            return note.answered == true ? "Not signed in to iCloud" : "Waiting for your answer"
        }
        if saved.switchPending == true || saved.removed == true || saved.held != nil
           || saved.pendingHousehold != nil {
            return "Waiting for your answer"
        }
        if waiting || saved.joining != nil {
            return "Working out where this device's library goes…"
        }
        return nil
    }

    /// The household rows' state, as it is now.
    private func updateProgress() {
        // (Not while signed out or switched: it's worked out again on signing in.)
        let putOut = saved.removed == true && saved.signedOut == nil && saved.switchPending != true
        if progress.putOut != putOut { progress.putOut = putOut }
        let signedOutNow = saved.signedOut != nil
        if progress.signedOutNow != signedOutNow { progress.signedOutNow = signedOutNow }
        let sorting = waiting || saved.joining != nil || saved.pendingHousehold != nil
                      || saved.held != nil
        if progress.sortingOut != sorting { progress.sortingOut = sorting }
        // (Not while signed out or switched: askAgain does nothing then.)
        let open = (saved.held != nil || saved.pendingHousehold != nil) && saved.signedOut == nil
                   && saved.switchPending != true
        if progress.questionOpen != open { progress.questionOpen = open }
    }

    // MARK: Items here

    /// A record's name. Bulb names are filed under a hash of the MAC: record names are visible to
    /// Apple (not end-to-end encrypted), unlike the MAC kept in the record's encrypted fields.
    private static func recordName(_ kind: Kind, _ id: String) -> String {
        guard kind.hashed else { return "\(kind.rawValue).\(id)" }
        let digest = SHA256.hash(data: Data("setPilot \(kind.rawValue) \(id.lowercased())".utf8))
        return "\(kind.rawValue)." + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func kind(of name: String) -> Kind? {
        guard let dot = name.firstIndex(of: ".") else { return nil }
        return Kind(rawValue: String(name[..<dot]))
    }

    private static func hash(_ kind: Kind, _ item: Item) -> Data {
        // In one fixed form: another build's bytes (JSONEncoder) and this one's with a newer
        // build's fields put back (JSONSerialization) write the same numbers differently.
        // (Bulb names and signing keys are plain strings, not JSON: "2" and "2.0" are two names.)
        let raw = kind == .bulbName || kind == .signingKey
        var data = raw ? item.data : JSONCanon.canonical(item.data)
        data.append(Data((item.mac ?? "").utf8))
        return Data(SHA256.hash(data: data))
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys // the same content always hashes the same
        return e
    }()

    private func current(_ kind: Kind) -> [String: Item] {
        guard let model else { return [:] }
        let library = model.library
        var items: [String: Item] = [:]
        switch kind {
        case .preset:
            for (i, p) in library.presets.enumerated() {
                if let d = try? Self.encoder.encode(p) {
                    items[p.id.uuidString] = Item(data: library.withExtras(d), order: Double(i))
                }
            }
        case .customScene:
            for (i, s) in library.customScenes.enumerated() {
                if let d = try? Self.encoder.encode(s) {
                    items[s.id.uuidString] = Item(data: library.withExtras(d), order: Double(i))
                }
            }
        case .cctScale:
            for (mac, list) in library.cctScales {
                for (i, s) in list.enumerated() {
                    if let d = try? Self.encoder.encode(s) {
                        items[s.id.uuidString] = Item(data: library.withExtras(d), order: Double(i),
                                                      mac: mac)
                    }
                }
            }
        case .bulbName:
            for (mac, name) in model.names {
                items[mac] = Item(data: Data(name.utf8), order: 0, mac: mac)
            }
        case .signingKey:
            for (mac, key) in model.signingKeys {
                items[mac] = Item(data: Data(key.utf8), order: 0, mac: mac)
            }
        case .knownBulb:
            for (i, b) in model.knownBulbs.enumerated() {
                if let d = try? Self.encoder.encode(b) {
                    items[b.id] = Item(data: d, order: Double(i), mac: b.id)
                }
            }
        }
        return items
    }

    /// One item of `current(kind)`, without encoding the rest of its kind: for a record at a time
    /// (a send batch, a fetch), which would otherwise encode the whole kind for each record.
    private func current(_ kind: Kind, id: String) -> Item? {
        guard let model else { return nil }
        let library = model.library
        switch kind {
        case .preset:
            guard let i = library.presets.lastIndex(where: { $0.id.uuidString == id }),
                  let d = try? Self.encoder.encode(library.presets[i]) else { return nil }
            return Item(data: library.withExtras(d), order: Double(i))
        case .customScene:
            guard let i = library.customScenes.lastIndex(where: { $0.id.uuidString == id }),
                  let d = try? Self.encoder.encode(library.customScenes[i]) else { return nil }
            return Item(data: library.withExtras(d), order: Double(i))
        case .cctScale:
            for (mac, list) in library.cctScales {
                guard let i = list.lastIndex(where: { $0.id.uuidString == id }) else { continue }
                guard let d = try? Self.encoder.encode(list[i]) else { return nil }
                return Item(data: library.withExtras(d), order: Double(i), mac: mac)
            }
            return nil
        case .bulbName:
            return model.names[id].map { Item(data: Data($0.utf8), order: 0, mac: id) }
        case .signingKey:
            return model.signingKeys[id].map { Item(data: Data($0.utf8), order: 0, mac: id) }
        case .knownBulb:
            guard let i = model.knownBulbs.lastIndex(where: { $0.id == id }),
                  let d = try? Self.encoder.encode(model.knownBulbs[i]) else { return nil }
            return Item(data: d, order: Double(i), mac: id)
        }
    }

    /// Puts iCloud's changes into the library: a value to add or replace, or nil to delete.
    private func apply(_ kind: Kind, _ changes: [String: Item?]) {
        guard let model, !changes.isEmpty else { return }
        let library = model.library
        applying = true
        defer { applying = false }
        // Deleted in iCloud: an undecodable copy kept here goes too.
        if kind == .preset || kind == .customScene || kind == .cctScale {
            library.forgetUnreadable(Set(changes.filter { $0.value == nil }.map(\.key)))
        }
        func order(_ id: String, _ index: Int) -> Double {
            saved.meta[Self.recordName(kind, id)]?.order ?? Double(index)
        }
        func merged<T: Codable & Identifiable>(_ list: [T]) -> [T] where T.ID == UUID {
            var byID: [String: T] = [:]
            for item in list { byID[item.id.uuidString] = item }
            for (id, change) in changes {
                if let change, let v = try? JSONDecoder().decode(T.self, from: change.data) {
                    byID[id] = v
                    library.noteExtras(change.data, of: v) // a newer build's fields, kept
                } else {
                    byID[id] = nil
                }
            }
            let index = Dictionary(list.enumerated().map { ($1.id.uuidString, $0) },
                                   uniquingKeysWith: { a, _ in a })
            return byID.values.sorted {
                let a = $0.id.uuidString, b = $1.id.uuidString
                let oa = order(a, index[a] ?? Int.max), ob = order(b, index[b] ?? Int.max)
                return oa == ob ? a < b : oa < ob
            }
        }
        switch kind {
        case .preset:
            library.takeFromCloud { $0.presets = merged($0.presets) }
        case .customScene:
            library.takeFromCloud { $0.customScenes = merged($0.customScenes) }
        case .cctScale:
            // Scales can move between bulbs only by being deleted and re-added, but take
            // the MAC as given.
            var scales = library.cctScales
            for (id, change) in changes {
                for mac in scales.keys { scales[mac]?.removeAll { $0.id.uuidString == id } }
                if let change, let mac = change.mac,
                   let v = try? JSONDecoder().decode(CCTScale.self, from: change.data) {
                    library.noteExtras(change.data, of: v) // a newer build's fields, kept
                    scales[mac, default: []].append(v)
                }
            }
            for mac in scales.keys {
                scales[mac]?.sort {
                    let a = $0.id.uuidString, b = $1.id.uuidString
                    let oa = order(a, 0), ob = order(b, 0)
                    return oa == ob ? a < b : oa < ob
                }
                if scales[mac]?.isEmpty == true { scales[mac] = nil }
            }
            library.takeFromCloud { $0.cctScales = scales }
            noteScalesSeen() // (iCloud's, not deleted here)
        case .bulbName:
            var names = model.names
            for (mac, change) in changes {
                names[mac] = change.map { String(decoding: $0.data, as: UTF8.self) }
            }
            model.setNamesFromCloud(names)
        case .signingKey:
            var keys = model.signingKeys
            for (mac, change) in changes {
                keys[mac] = change.map { String(decoding: $0.data, as: UTF8.self) }
            }
            model.setSigningKeysFromCloud(keys)
        case .knownBulb:
            var byID: [String: (KnownBulb, Double)] = [:]
            for (i, b) in model.knownBulbs.enumerated() { byID[b.id] = (b, order(b.id, i)) }
            for (id, change) in changes {
                if let change,
                   let b = try? JSONDecoder().decode(KnownBulb.self, from: change.data) {
                    byID[id] = (b, order(id, Int.max))
                } else {
                    byID[id] = nil
                }
            }
            model.setKnownBulbsFromCloud(byID.values.sorted {
                $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1
            }.map(\.0))
        }
        // What's taken is noted as this build encodes it (with a newer build's fields put back),
        // which is what localChanged compares: another build's bytes for the same content may
        // differ, and would look like an edit here, sent again with every change.
        let now = current(kind)
        for (id, change) in changes {
            guard let change, let item = now[id] else { continue }
            let name = Self.recordName(kind, id)
            // (this device's own, kept)
            guard saved.meta[name]?.hash == Self.hash(kind, change) else { continue }
            saved.meta[name]?.hash = Self.hash(kind, item)
        }
    }

    // MARK: Records

    /// What goes to iCloud for a record (record(for:)), and so what's still to go of one that's
    /// unsent. For a newer build's item this one can't read: only iCloud's version brought from
    /// the last library (moveKeeping), as it is; nothing of this device's goes over one set
    /// aside, and one made here goes once an update can read it. Otherwise: the item here, as
    /// this build reads it. Nil: nothing goes from here.
    private func outgoing(_ name: String) -> (kind: Kind, meta: Meta, item: Item)? {
        guard let kind = Self.kind(of: name), let meta = saved.meta[name] else { return nil }
        if let item = saved.unreadable?[name] { return meta.unsent ? (kind, meta, item) : nil }
        return current(kind, id: meta.id).map { (kind, meta, $0) }
    }

    private func record(for id: CKRecord.ID) -> CKRecord? {
        guard let out = outgoing(id.recordName) else { return nil }
        let (kind, meta, item) = out
        // System fields from another zone (kept from before a switch of library) would save there.
        let kept = meta.systemFields.flatMap(Self.record(fromSystemFields:))
            .flatMap { $0.recordID == id ? $0 : nil }
        let record = kept ?? CKRecord(recordType: kind.rawValue, recordID: id)
        record.encryptedValues["data"] = item.data
        record.encryptedValues["mac"] = item.mac
        record["order"] = item.order
        record["modified"] = meta.modified
        record["orderModified"] = meta.orderModified
        return record
    }

    private static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    /// The item key a record's name stands for (for a bulb name, from what's known here).
    private func itemID(_ name: String, _ kind: Kind) -> String? {
        if let meta = saved.meta[name] { return meta.id }
        return kind.hashed ? nil : String(name.dropFirst(kind.rawValue.count + 1))
    }

    /// iCloud's version of a record. Its content and its place are each taken unless this
    /// device's own change to that part is newer (then ours is sent again on top). A deletion here
    /// still to go up wins over an edit from elsewhere. Returns the change to apply, if any.
    private func take(_ record: CKRecord) -> (Kind, String, Item)? {
        let name = record.recordID.recordName
        guard let kind = Self.kind(of: name),
              let data: Data = record.encryptedValues["data"] else { return nil }
        let mac: String? = record.encryptedValues["mac"]
        guard let id = kind.hashed ? mac : itemID(name, kind), !id.isEmpty else { return nil }
        if saved.deleting.contains(name) { return nil }
        let remote = Item(data: data, order: record["order"] as? Double ?? 0, mac: mac)
        let modified = record["modified"] as? Date ?? .distantPast
        let orderModified = record["orderModified"] as? Date ?? modified
        let remoteHash = Self.hash(kind, remote)
        let fields = Self.systemFields(of: record)
        guard var meta = saved.meta[name] else {
            saved.meta[name] = Meta(id: id, hash: remoteHash, order: remote.order,
                                    modified: modified,
                                    orderModified: orderModified, systemFields: fields,
                                    unsent: false, mac: mac,
                                    serverModified: record.modificationDate)
            return (kind, id, remote)
        }
        // A newer build's item brought here from the last library, newer than iCloud's: kept,
        // and sent again on top.
        if saved.unreadable?[name] != nil, meta.unsent, meta.modified > modified {
            meta.systemFields = fields
            meta.serverModified = record.modificationDate
            saved.meta[name] = meta
            if !viewOnly {
                engine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
            }
            return nil
        }
        // A newer build's, which this one can't read: set aside (readable), and
        // nothing of this device's goes over it (its place either: the save would carry
        // this device's older content).
        guard Self.canRead(kind, remote) else {
            meta.systemFields = fields
            meta.serverModified = record.modificationDate
            meta.hash = remoteHash
            meta.modified = modified
            meta.order = remote.order
            meta.orderModified = orderModified
            meta.unsent = false
            meta.mac = mac
            saved.meta[name] = meta
            return (kind, id, remote)
        }
        let keepContent = meta.modified > modified && meta.hash != remoteHash
        let keepOrder = meta.orderModified > orderModified && meta.order != remote.order
        meta.systemFields = fields
        meta.serverModified = record.modificationDate
        if !keepContent { meta.hash = remoteHash; meta.modified = modified; meta.mac = mac }
        if !keepOrder { meta.order = remote.order; meta.orderModified = orderModified }
        meta.unsent = keepContent || keepOrder
        saved.meta[name] = meta
        // (While only allowed to view the library: kept as unsent, sent once edit access is given.)
        if meta.unsent, !viewOnly {
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
        }
        if keepContent && keepOrder { return nil }
        // This device's edit is newer. One made by a newer build, which this one can't read,
        // isn't in the list here to move: it stays as it is, not replaced by the older version.
        guard let content = keepContent ? current(kind, id: id) : remote else { return nil }
        return (kind, id, Item(data: content.data, order: meta.order, mac: content.mac))
    }

    /// The records a fetch from scratch (resume) has brought so far, by name, and those this
    /// device has saved since (they're there too).
    private var refetched: Set<String>?
    /// pruneIfDue's fetch is under way.
    private var pruning = false

    /// After a fetch from scratch: what was synced here and isn't among
    /// `names` was deleted meanwhile.
    private func pruneMissing(_ names: Set<String>) {
        guard !waiting else { return }
        var changes: [Kind: [String: Item?]] = [:]
        // (Not what's still to go up, or was never in iCloud: only what was there.)
        for (name, meta) in saved.meta where !names.contains(name) && !meta.unsent
            && meta.systemFields != nil && !saved.deleting.contains(name) {
            guard let kind = Self.kind(of: name) else { continue }
            saved.meta.removeValue(forKey: name)
            saved.unreadable?.removeValue(forKey: name)
            changes[kind, default: [:]].updateValue(nil, forKey: meta.id)
        }
        for (kind, c) in changes { apply(kind, c) }
        persist()
    }

    private func handle(_ event: CKSyncEngine.Event) {
        switch event {
        case .stateUpdate(let e):
            saved.state = e.stateSerialization
            persist()

        case .accountChange(let e):
            // An engine just made (at launch, or for a library just switched to) reports the
            // account it starts with as signing in: that's not a change, and whoever made it
            // has done what's due.
            let fresh = engineFresh
            engineFresh = false
            // Signed out, then in as someone else (reported as a sign-in): as another Apple ID.
            var otherUser = false
            switch e.changeType {
            case .signIn(let user):
                otherUser = Self.noteUser(user)
            case .switchAccounts(_, let user):
                _ = Self.noteUser(user)
            default:
                break
            }
            // A fresh engine's first report of signing in isn't a change, unless it's another
            // Apple ID (a reconcile under way mustn't carry on with the last one's library);
            // signing out always is.
            var isSignIn = false
            if case .signIn = e.changeType { isSignIn = true }
            if !fresh || !isSignIn || otherUser { accountChanges += 1 }
            switch e.changeType {
            case .signOut:
                signedOut()
            case .signIn where otherUser:
                switchedAccounts()
            case .signIn:
                // (A fresh engine's sign-in is one too after signing out: what's here is noted.)
                guard !fresh || saved.signedOut != nil else { break }
                signedIn()
            // Another Apple ID: ask what to do with what's here (AccountSwitchPrompt).
            case .switchAccounts:
                switchedAccounts()
            @unknown default: break
            }

        case .fetchedDatabaseChanges(let e):
            engineFresh = false // working: a later sign-in is a real one
            // This device's library's zone is gone: a household the account's out of or has left,
            // an own library it's moved on from, or iCloud's data deleted (zoneGone).
            if saved.base != nil, e.deletions.contains(where: { $0.zoneID == zoneID }) {
                let gone = zoneID
                Task { await zoneGone(gone, resend: false) }
            }

        case .fetchedRecordZoneChanges(let e):
            // The account's state changed (a household joined or left on another device): this
            // one follows. (Heard here on the private database; in a household, by the Control
            // zone's push, or on coming back to the app.)
            if e.modifications.contains(where: { $0.record.recordID.zoneID == Self.controlZone }) {
                Task { await reconcile() }
            }
            // With no library yet, what's here isn't mixed with one: fetched afresh once it's
            // known where the account is (follow).
            guard saved.base != nil else { break }
            var changes: [Kind: [String: Item?]] = [:]
            // Only this library's zone (the private database has the account's state too, and
            // a shared one can hold others' shares).
            for m in e.modifications where m.record.recordID.zoneID == zoneID {
                let name = m.record.recordID.recordName
                refetched?.insert(name)
                if let date = m.record.modificationDate, date > (fetching ?? .distantPast) {
                    fetching = date
                }
                // Held here until the question about it is answered: not replaced by the library's.
                if saved.held?[name] != nil { continue }
                if let (kind, id, item) = take(m.record) {
                    changes[kind, default: [:]].updateValue(item, forKey: id)
                }
            }
            for d in e.deletions where d.recordID.zoneID == zoneID {
                let name = d.recordID.recordName
                if saved.held?[name] != nil { continue }
                saved.deleting.remove(name)
                saved.unreadable?.removeValue(forKey: name)
                guard let kind = Self.kind(of: name), let id = itemID(name, kind) else { continue }
                saved.meta.removeValue(forKey: name)
                changes[kind, default: [:]].updateValue(nil, forKey: id)
            }
            for (kind, c) in changes { apply(kind, readable(kind, c)) }
            persist()

        case .willSendChanges:
            sendFailed = false

        case .sentDatabaseChanges(let e):
            // This library's zone couldn't be saved (iCloud storage full, say): said, and its
            // records' "zone not found" isn't taken for a lost zone meanwhile.
            if e.savedZones.contains(where: { $0.zoneID == zoneID }) { zoneSaveError = nil }
            for failure in e.failedZoneSaves where failure.zone.zoneID == zoneID {
                switch failure.error.code {
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                     .notAuthenticated,
                     .operationCancelled, .requestRateLimited:
                    break // the engine tries again by itself
                default:
                    zoneSaveError = failure.error
                    sendFailed = true
                    status = Self.describe(failure.error)
                }
            }

        case .sentRecordZoneChanges(let e):
            for record in e.savedRecords where record.recordID.zoneID == zoneID {
                let name = record.recordID.recordName
                refetched?.insert(name)
                saved.meta[name]?.systemFields = Self.systemFields(of: record)
                saved.meta[name]?.serverModified = record.modificationDate
                // Changed again while that went (its save was already on its way): sent again.
                // (Against what would be sent now, as record(for:) builds it: not the bookkeeping.
                // A newer build's version brought here goes as it is, so it hasn't changed.)
                if let out = outgoing(name), let data: Data = record.encryptedValues["data"],
                   Self.hash(out.kind,
                             Item(data: data, order: 0, mac: record.encryptedValues["mac"]))
                    != Self.hash(out.kind, Item(data: out.item.data, order: 0, mac: out.item.mac))
                    || (record["order"] as? Double) != out.item.order {
                    engine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
                    continue
                }
                saved.meta[name]?.unsent = false
            }
            for id in e.deletedRecordIDs where id.zoneID == zoneID {
                saved.deleting.remove(id.recordName)
            }
            for (id, error) in e.failedRecordDeletes where Self.isMissing(error) {
                saved.deleting.remove(id.recordName) // already gone
            }
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            var changes: [Kind: [String: Item?]] = [:]
            var zoneMissing = false
            // Only allowed to view the household's library: what was refused stays here as
            // unsent (deletions too), and isn't sent again until edit access is given.
            var refused = sharedZone != nil
                && e.failedRecordDeletes.contains {
                    $0.key.zoneID == zoneID && $0.value.code == .permissionFailure
                }
            for failure in e.failedRecordSaves {
                let id = failure.record.recordID
                switch failure.error.code {
                case .serverRecordChanged:
                    // Changed elsewhere since we last saw it: the later change wins, part by part.
                    if let server = failure.error.serverRecord {
                        if server.recordID.zoneID == zoneID {
                            refetched?.insert(server.recordID.recordName)
                        }
                        if let (kind, itemID, item) = take(server) {
                            changes[kind, default: [:]].updateValue(item, forKey: itemID)
                        }
                    }
                case .zoneNotFound, .userDeletedZone:
                    // This library's zone is gone: why is looked at once, after the rest (never
                    // made again before it's known to be the account's still). Not if it couldn't
                    // be made: that's said already (sentDatabaseChanges).
                    if id.zoneID == zoneID {
                        if let zoneSaveError {
                            sendFailed = true
                            status = Self.describe(zoneSaveError)
                        } else {
                            zoneMissing = true
                        }
                    }
                case .permissionFailure where sharedZone != nil && id.zoneID == zoneID:
                    refused = true
                case .unknownItem:
                    let name = id.recordName
                    if saved.meta[name]?.systemFields != nil, let kind = Self.kind(of: name),
                       let key: String = kind.hashed
                                             ? failure.record.encryptedValues["mac"]
                                             : itemID(name, kind) {
                        // It was in iCloud, and another device has deleted it since: deleted here
                        // too, not brought back by a change made here meanwhile (a reorder, say).
                        saved.meta[name] = nil
                        saved.unreadable?.removeValue(forKey: name)
                        changes[kind, default: [:]].updateValue(nil, forKey: key)
                    } else {
                        // Never in iCloud (or its record lost): saved afresh.
                        saved.meta[name]?.systemFields = nil
                        saved.meta[name]?.serverModified = nil
                        retry.append(.saveRecord(id))
                    }
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                     .notAuthenticated,
                     .operationCancelled, .requestRateLimited:
                    break // the engine tries again by itself
                default:
                    sendFailed = true
                    // A household's records count against its owner's iCloud storage, not this
                    // account's: freeing space here wouldn't help.
                    status = sharedZone != nil && id.zoneID == zoneID
                             && failure.error.code == .quotaExceeded
                        ? "The household's iCloud storage is full: its owner needs to free up some space"
                        : Self.describe(failure.error)
                }
            }
            if !retry.isEmpty { engine?.state.add(pendingRecordZoneChanges: retry) }
            for (kind, c) in changes { apply(kind, readable(kind, c)) }
            persist()
            if refused { becomeViewOnly() }
            if zoneMissing {
                let gone = zoneID
                Task { await zoneGone(gone, resend: true) }
            }

        case .didFetchChanges, .didSendChanges:
            // A whole fetch done: nothing older than the newest change this device has of the
            // library (fetched, or its own saves) is missing here now.
            // (Nothing in it: the earliest, so that none means never fetched.)
            if case .didFetchChanges = event, saved.base != nil {
                let newest = saved.meta.values.compactMap(\.serverModified).max()
                let date = HouseholdPlan.fetchedAsOf(was: saved.fetchedAsOf, fetched: fetching,
                                                     newest: newest)
                fetching = nil
                if date != saved.fetchedAsOf {
                    saved.fetchedAsOf = date
                    persist()
                }
            }
            finishRound()
            // Only allowed to view: the share is read again after each fetch, so edit access
            // given meanwhile is noticed (and what's waiting goes) while the app stays open.
            if case .didFetchChanges = event, viewOnly, sharedZone != nil {
                Task { await refreshHousehold() }
            }
            // The account's state couldn't be read before (offline then): now it may be.
            if case .didFetchChanges = event, due, !working { Task { await reconcile() } }

        default:
            break
        }
    }

    private static let accountUserKey = "cloudLibrary.accountUser"

    /// Remembers the Apple ID signed in (its user record); whether it's another than the last one.
    private static func noteUser(_ user: CKRecord.ID) -> Bool {
        let last = UserDefaults.standard.string(forKey: accountUserKey)
        UserDefaults.standard.set(user.recordName, forKey: accountUserKey)
        return last != nil && last != user.recordName
    }

    /// Signed out of iCloud: what's here stays (asked whether to keep it), with what's known of
    /// what was synced, and with where (`meta`, `base`). Changes here meanwhile are noted against
    /// that (localChanged). Off the household (it's the account's), onto the private database,
    /// which waits for an account.
    private func signedOut() {
        guard saved.signedOut == nil else { return } // said once (a new engine may report it too)
        let wasShared = sharedZone != nil
        controlSubscribed = false // (the next account's own, when signed in)
        saved.signedOut = SignedOut()
        persist()
        if wasShared {
            saved.state = nil
            persist()
            makeEngine()
            engineFresh = false // made for this change
        }
        progress.leftHousehold = false
        progress.householdQuestion = nil
        forgetRole()
        householdProblem = nil // the household step was the account's
        status = "Not signed in to iCloud"
        // Keep what's here, or remove it.
        progress.signedOut = true
        Self.showQuestion()
    }

    /// The answer to "signed out of iCloud": keep what's here, or remove it from this device
    /// (then nothing here is anyone's: signing in again, it starts from the account's library).
    func answerSignedOut(keep: Bool) {
        progress.signedOut = false
        guard saved.signedOut != nil else { return }
        saved.signedOut?.answered = true
        if !keep {
            clearLibraryHere()
            saved.meta = [:]
            saved.deleting = []
            saved.unreadable = nil
            saved.held = nil
            // (Bringing the last library's items, if it was: left to its other devices, which
            // have them, or the deadline. Signing out is only this device's.)
            saved.seeding = nil
            saved.pruneDue = nil
            saved.seeded = false
            saved.base = nil
            saved.fetchedAsOf = nil
        }
        persist()
    }

    /// Signed back in (the same Apple ID): as any device coming back to the account. Its state
    /// is read again before anything's sent (`verify`), and this device stays where it was, or
    /// follows the account to where it is now, with what's changed here since (reconcile).
    private func signedIn() {
        progress.signedOut = false // moot: signed back in
        // Signed in even with another Apple ID's question still to answer: its answer's reconcile
        // mustn't wait for a sign-in that has already come.
        saved.signedOut = nil
        guard saved.switchPending != true else {
            persist()
            return
        }
        saved.verify = true
        holdSends()
        persist()
        Task {
            await reconcile()
            await refreshHousehold() // (forgotten on signing out)
        }
    }

    /// Another Apple ID: the question about what's here is asked (AccountSwitchPrompt), and the
    /// last one's library and household are nothing to this one (what's here is all new to it).
    private func switchedAccounts() {
        let wasShared = sharedZone != nil
        saved = Saved()
        saved.switchPending = true
        persist()
        if wasShared {
            // Back on the private database: a household belongs to the account that joined it.
            makeEngine()
            engineFresh = false // made for this change
        }
        holdSends()
        controlSubscribed = false
        gone = nil
        outdated = false
        householdProblem = nil // the last account's
        askedAbout = nil
        forgetRole()
        progress.leftHousehold = false
        progress.householdQuestion = nil
        progress.signedOut = false
        progress.accountSwitched = true
        Task { await refreshHousehold() } // this account's own sharing, if any
    }

    /// Whether this build can read an item of iCloud's (a newer build's may have more in it).
    private static func canRead(_ kind: Kind, _ item: Item) -> Bool {
        let d = JSONDecoder()
        switch kind {
        case .preset: return (try? d.decode(Preset.self, from: item.data)) != nil
        case .customScene: return (try? d.decode(CustomScene.self, from: item.data)) != nil
        case .cctScale: return (try? d.decode(CCTScale.self, from: item.data)) != nil
        case .knownBulb: return (try? d.decode(KnownBulb.self, from: item.data)) != nil
        case .bulbName, .signingKey: return true
        }
    }

    /// The changes this build can read; the others are set aside (`unreadable`), so they aren't
    /// taken for deletions here, and nothing here overwrites or deletes them in iCloud.
    private func readable(_ kind: Kind, _ changes: [String: Item?]) -> [String: Item?] {
        var out: [String: Item?] = [:]
        for (id, change) in changes {
            let name = Self.recordName(kind, id)
            if let item = change, !Self.canRead(kind, item) {
                saved.unreadable = (saved.unreadable ?? [:]).merging([name: item]) { $1 }
                continue
            }
            saved.unreadable?.removeValue(forKey: name)
            out[id] = change
        }
        return out
    }

    /// Items set aside as unreadable that this build can read (it's been updated): taken now.
    private func retryUnreadable() {
        guard let unreadable = saved.unreadable, !unreadable.isEmpty else { return }
        var changes: [Kind: [String: Item?]] = [:]
        for (name, item) in unreadable {
            guard let kind = Self.kind(of: name), let id = saved.meta[name]?.id,
                  Self.canRead(kind, item) else { continue }
            saved.unreadable?.removeValue(forKey: name)
            changes[kind, default: [:]].updateValue(item, forKey: id)
        }
        for (kind, c) in changes { apply(kind, c) }
        persist()
    }

    /// An error as a status line (no full stop).
    private static func describe(_ error: Error) -> String {
        if let ck = error as? CKError {
            if ck.code == .networkFailure || ck.code == .networkUnavailable {
                return "Waiting for the network"
            }
            if let plain = plainReason(ck) { return plain }
        }
        return "iCloud: \(systemText(error))"
    }

    /// The causes said in plain words.
    private static func plainReason(_ error: CKError) -> String? {
        switch error.code {
        case .notAuthenticated: "Not signed in to iCloud"
        case .quotaExceeded: "iCloud storage is full"
        case .permissionFailure: "You don't have permission for that in iCloud"
        case .accountTemporarilyUnavailable, .serviceUnavailable: "iCloud isn't available right now"
        default: nil
        }
    }

    /// The system's text, as a status line: no full stop, nor CloudKit's bare error domain.
    private static func systemText(_ error: Error) -> String {
        let text = error.localizedDescription
        if let ck = error as? CKError, text.contains("CKErrorDomain") {
            return "error \(ck.errorCode)"
        }
        var line = BulbReasons.statusLine(text)
        while line.hasSuffix(".") || line.hasSuffix(" ") { line.removeLast() }
        return line
    }

    /// Whether it's the network's (or iCloud being busy): "check you're online" fits it. Not a
    /// CloudKit error: not known, so as before.
    private static func isNetwork(_ error: Error) -> Bool {
        guard let ck = error as? CKError else { return true }
        switch ck.code {
        case .networkFailure, .networkUnavailable, .serverResponseLost, .zoneBusy,
             .requestRateLimited, .operationCancelled: return true
        default: return false
        }
    }

    /// What couldn't be done, and why, for a notice or status line (no full stop): "check
    /// you're online" only where that may be it (the network, or no error known). (Not private:
    /// the iPhone's sharing screen words its failure the same way.)
    static func failed(_ what: String, _ error: Error?, then next: String) -> String {
        guard let error, !isNetwork(error) else {
            return "\(what): check you're online, then \(next)"
        }
        if let ck = error as? CKError, let plain = plainReason(ck) {
            // (Its first word lower case after the colon: "iCloud" already is.)
            return "\(what): \(plain.prefix(1).lowercased() + plain.dropFirst())"
        }
        return "\(what) (iCloud: \(systemText(error))): \(next)"
    }

    /// Not there (already gone, or never made): a record, or its zone, deleted by the user too.
    private static func isMissing(_ error: CKError) -> Bool {
        error.code == .unknownItem || error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    /// Only allowed to view the household's library (iCloud refused a change, or the share says
    /// so): nothing's sent, and what was queued stays unsent here (Meta.unsent, `deleting`), as
    /// changes made while not syncing do. Sent once edit access is given.
    private func becomeViewOnly() {
        guard sharedZone != nil else { return }
        viewOnly = true
        if let engine {
            let zone = zoneID
            let queued = engine.state.pendingRecordZoneChanges.filter { change in
                switch change {
                case .saveRecord(let id), .deleteRecord(let id): return id.zoneID == zone
                @unknown default: return false
                }
            }
            if !queued.isEmpty { engine.state.remove(pendingRecordZoneChanges: queued) }
        }
        // (A question waiting, or another save's failure, is said first.)
        if !sendFailed { status = householdProblem ?? idleStatus }
    }

    /// Edit access given (the share says so now): what's waiting here goes.
    private func editAllowed() {
        viewOnly = false
        requeueUnsent()
        if !sendFailed { status = householdProblem ?? idleStatus }
    }

    /// The status line while only allowed to view the household's library.
    private var viewOnlyStatus: String {
        let waiting = saved.meta.values.contains(where: \.unsent) || !saved.deleting.isEmpty
        return waiting
                   ? Self.viewOnlyLine + ", and until then your changes stay on this device"
                   : Self.viewOnlyLine
    }
    private static let viewOnlyLine =
        "You can only view this household's library: its owner needs to give you edit access"

    /// The status line with nothing going on: waiting for something, only allowed to view, or up
    /// to date. (Worked out here only, so each place that settles the line says the same.)
    private var idleStatus: String {
        waitingStatus ?? (viewOnly ? viewOnlyStatus : setAsideStatus ?? "Up to date")
    }

    /// Items iCloud has from a newer build, which this one can't read: the older versions here
    /// aren't synced (nothing goes over the newer ones) until setPilot's updated here.
    private var setAsideStatus: String? {
        let n = saved.unreadable?.count ?? 0
        guard n > 0 else { return nil }
        return n == 1
            ? "1 item was changed in a newer version of setPilot: update setPilot here to sync it"
            : "\(n) items were changed in a newer version of setPilot: update setPilot here to sync them"
    }

    /// Invitations and the sharing screens: people chosen (not anyone with the link), who can
    /// change things. There's no view-only use of the library.
    nonisolated static var sharingOptions: CKAllowedSharingOptions {
        CKAllowedSharingOptions(allowedParticipantPermissionOptions: .readWrite,
                                allowedParticipantAccessOptions: .specifiedRecipientsOnly)
    }
    #endif
}

#if WIZ_ICLOUD
extension CloudLibrary: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await MainActor.run {
            // A library switched from (household joined or left) may still be finishing a round.
            guard syncEngine === self.engine else { return }
            self.handle(event)
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        // (Nothing's sent while this device isn't known to be in the account's library.)
        guard await MainActor.run(body: {
            syncEngine === self.engine && !self.waiting && !self.viewOnly
        }) else { return nil }
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            await MainActor.run {
                // A library switched from meanwhile: nothing of the new one goes to the old one's
                // zone. Held here (the question about it isn't answered): not sent.
                guard syncEngine === self.engine, !self.waiting, !self.viewOnly,
                      id.zoneID == self.zoneID,
                      self.saved.held?[id.recordName] == nil else { return nil }
                let record = self.record(for: id)
                // Gone since it was queued (deleted here or elsewhere): drop it rather
                // than offer it again.
                if record == nil {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                }
                return record
            }
        }
    }
}
#endif

/// How iCloud sync is going, for Settings.
@MainActor @Observable
final class CloudProgress {
    var status = "Not started"
    var lastSync: Date?
    /// iCloud is now another Apple ID, and what to do with this device's
    /// library hasn't been chosen.
    var accountSwitched = false
    /// The owner of the household library this account has joined, if any (their user record name).
    var household: String?
    /// What this account is in a household: not in one, its owner (sharing its own library), an
    /// administrator of the one it's in (may add and remove people), or a member.
    enum Role { case none, owner, administrator, member }
    var role = Role.none
    /// As the owner: the others in it.
    var members: [HouseholdMember] = []
    /// Put out of a household (its owner stopped sharing, or removed this account): keep a
    /// copy, or start fresh?
    var leftHousehold = false
    /// That was this account taking itself out (an administrator's Remove Me): asked as leaving.
    var leftSelf = false
    /// It's a household the account went on to from another device, which this one was never in.
    var leftElsewhere = false
    /// No longer in the household, and keeping a copy or starting fresh isn't answered yet.
    var putOut = false
    /// Where this device's library goes is being sorted out (a question open, signed back in…).
    var sortingOut = false
    /// A question about this device's items, or a household accepted and not joined, is still
    /// to be answered (put off with Not Now, say): Settings asks it again.
    var questionOpen = false
    /// The role's been read from iCloud since launch or the last account change (not just assumed).
    var roleKnown = false
    /// Signed out of iCloud: keep what's here, or remove it?
    var signedOut = false
    /// Signed out of iCloud, whether that's been answered or not: nothing's synced till signing in.
    var signedOutNow = false
    /// Something to say that isn't a question (why an invitation couldn't be accepted, say).
    var notice: String? {
        didSet {
            #if WIZ_ICLOUD
            if notice != nil { CloudLibrary.showQuestion() }
            #endif
        }
    }
    #if WIZ_ICLOUD
    /// An invitation to a household library, opened here and waiting for an answer.
    var invitation: CKShare.Metadata?
    /// This account's own library's share, if it has one (as last read): Share Library offers it
    /// rather than making another.
    var ownShare: CKShare?
    /// What's asked about a household: joining one accepted elsewhere, or what's only here.
    var householdQuestion: CloudLibrary.HouseholdQuestion?
    /// The household accepted and not joined (HouseholdQuestion.noRecord) lets this account only
    /// view it, as its share said when it was asked about.
    var pendingViewOnly = false
    #endif
}

import SwiftUI

extension View {
    /// Asks what to do with this device's library when iCloud is now another Apple ID.
    func accountSwitchPrompt() -> some View { modifier(AccountSwitchPrompt()) }
}

private struct AccountSwitchPrompt: ViewModifier {
    func body(content: Content) -> some View {
        content.alert("iCloud is now another Apple ID", isPresented: Binding(
            get: { CloudLibrary.shared.progress.accountSwitched },
            set: { if !$0 { CloudLibrary.shared.progress.accountSwitched = false } })) {
            Button("Add Them to This Account") { CloudLibrary.shared.resolveAccountSwitch(.merge) }
            Button("Keep Them on This Device Only") {
                CloudLibrary.shared.resolveAccountSwitch(.keepHereOnly)
            }
            Button("Replace Them with This Account's", role: .destructive) {
                CloudLibrary.shared.resolveAccountSwitch(.replace)
            }
        } message: {
            Text("This device has presets, custom scenes, CCT scales, bulbs and signing keys from the account it used before. Add them to this account, keep them here without adding them (anything you change is added), or replace them with this account's?")
        }
    }
}

#if WIZ_ICLOUD
import CoreTransferable

/// Share Library: an invitation to this account's library (iCloud sharing), for the share sheet.
struct HouseholdShare: Transferable {
    /// The library's share, if it has one already (as last read): offered as it is.
    var existing: CKShare? = nil

    static var transferRepresentation: some TransferRepresentation {
        CKShareTransferRepresentation { (item: HouseholdShare)
            -> CKShareTransferRepresentation<HouseholdShare>.ExportedShare in
            let container = CKContainer(identifier: CloudLibrary.containerID)
            // Only invitations that let people change things (CloudLibrary.sharingOptions).
            if let share = item.existing {
                return .existing(share, container: container,
                                 allowedSharingOptions: CloudLibrary.sharingOptions)
            }
            return .prepareShare(container: container,
                                 allowedSharingOptions: CloudLibrary.sharingOptions) {
                try await CloudLibrary.shared.makeShare()
            }
        }
    }
}
#endif

/// Someone else in the household this account owns.
struct HouseholdMember: Identifiable, Equatable {
    let id: String
    let name: String
    let isAdministrator: Bool
    let accepted: Bool
    /// Only allowed to view the library (invited that way before setPilot only offered edit
    /// access): its changes don't reach the household until the owner gives edit access.
    var viewOnly = false
}

#if WIZ_ICLOUD
extension HouseholdMember {
    init(_ p: CKShare.Participant) {
        let name = p.userIdentity.nameComponents.map {
            PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
        }
        self.init(id: p.participantID,
                  name: name.flatMap { $0.isEmpty ? nil : $0 }
                      ?? p.userIdentity.lookupInfo?.emailAddress
                      ?? p.userIdentity.lookupInfo?.phoneNumber ?? "Someone",
                  isAdministrator: p.role == .administrator,
                  accepted: p.acceptanceStatus == .accepted,
                  viewOnly: p.permission == .readOnly)
    }
}
#endif

/// Settings' household rows: share this library (and, its owner, manage who's in it), or the one
/// joined: manage it (an administrator) and leave it.
struct HouseholdRows: View {
    #if WIZ_ICLOUD
    @State private var confirmLeave = false
    /// A member's administrator toggle as just set, until the share says so.
    @State private var settingAdmin: [String: Bool] = [:]
    @Environment(\.scenePhase) private var scenePhase
    #endif

    var body: some View {
        #if WIZ_ICLOUD
        let progress = CloudLibrary.shared.progress
        if progress.putOut {
            // No longer in it, and not answered yet (it couldn't be done then, say).
            LabeledContent("Library", value: "No longer shared with you")
                .modifier(Refreshing(scenePhase: scenePhase, household: progress.household))
            Button("Keep a Copy or Start Fresh…") { CloudLibrary.shared.askLeftAgain() }
        } else if progress.household != nil {
            LabeledContent("Library", value: progress.role == .administrator
                           ? "Shared with you (you can add and remove people)"
                           : "Shared with you")
                .modifier(Refreshing(scenePhase: scenePhase, household: progress.household))
            if progress.role == .administrator { manageButton }
            // (Not while joining another, say: that's finished first.)
            if !progress.sortingOut {
                Button("Leave Household…") { confirmLeave = true }
                    .confirmationDialog("Leave the household?", isPresented: $confirmLeave) {
                        Button("Keep a Copy") {
                            Task { await CloudLibrary.shared.leaveHousehold(keep: true) }
                        }
                        Button("Start Fresh", role: .destructive) {
                            Task { await CloudLibrary.shared.leaveHousehold(keep: false) }
                        }
                    } message: {
                        Text("Keep a copy of its presets, custom scenes, CCT scales, bulbs and signing keys as your own library, or start with an empty one? Your other devices do the same.")
                    }
            }
        } else if progress.role == .owner {
            let joined = progress.members.contains(where: \.accepted)
            LabeledContent("Library", value: joined
                           ? "Shared with your household"
                           : "Shared: waiting for people to join")
                .modifier(Refreshing(scenePhase: scenePhase, household: progress.household))
            manageButton
            ForEach(progress.members) { member in
                Toggle(isOn: Binding(get: { settingAdmin[member.id] ?? member.isAdministrator },
                                     set: { on in
                                         settingAdmin[member.id] = on
                                         Task {
                                             await CloudLibrary.shared.setAdministrator(member, on)
                                             settingAdmin[member.id] = nil
                                         }
                                     })) {
                    Text(member.name)
                    Text("Administrator (can add and remove people)")
                    if !member.accepted { Text("Invited, not joined yet") }
                    if member.viewOnly {
                        Text("Can only view: give edit access in Manage Household")
                    }
                }
            }
        } else if progress.sortingOut || !progress.roleKnown {
            // Not offered until it's known this account isn't in a household or sharing already.
            LabeledContent("Library", value: progress.signedOutNow ? "Not signed in to iCloud"
                           : progress.sortingOut
                               ? "Working out where this device's library goes…"
                               : "Checking iCloud…")
                .modifier(Refreshing(scenePhase: scenePhase, household: progress.household))
        } else {
            ShareLink(item: HouseholdShare(existing: progress.ownShare),
                      preview: SharePreview("setPilot Library")) {
                Label("Share Library with Household…", systemImage: "person.2")
            }
            .modifier(Refreshing(scenePhase: scenePhase, household: progress.household))
        }
        // Put off (Not Now): nothing held goes until it's answered.
        if progress.questionOpen, progress.householdQuestion == nil {
            Button("Answer the Open Question…") { CloudLibrary.shared.askAgain() }
        }
        #endif
    }

    #if WIZ_ICLOUD
    /// The system's own screen for the household: people, what they can do, stopping sharing.
    private var manageButton: some View {
        Button("Manage Household…") {
            Task {
                #if os(iOS)
                guard let share = try? await CloudLibrary.shared.shareToManage() else {
                    CloudLibrary.shared.progress.notice = "Couldn't open the household's sharing settings: check you're online, then try again."
                    return
                }
                CloudSharingPresenter.present(share)
                #else
                await CloudLibrary.shared.manageOnMac()
                #endif
            }
        }
    }
    #endif
}

#if WIZ_ICLOUD
/// Keeps the household rows up to date: on showing, when the household changes, and on coming
/// back to the app (sharing from the share sheet, say).
private struct Refreshing: ViewModifier {
    let scenePhase: ScenePhase
    let household: String?

    func body(content: Content) -> some View {
        content
            .task(id: household) { await CloudLibrary.shared.refreshHousehold() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await CloudLibrary.shared.refreshHousehold() } }
            }
    }
}
#endif

#if WIZ_ICLOUD && os(iOS)
import UIKit

/// UICloudSharingController, presented as UIKit expects (from the top view controller), for
/// Manage Household.
@MainActor
enum CloudSharingPresenter {
    private static let watcher = Watcher()

    static func present(_ share: CKShare) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = (scenes.first { $0.activationState == .foregroundActive }
                         ?? scenes.first)?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let controller = UICloudSharingController(
            share: share, container: CKContainer(identifier: CloudLibrary.containerID))
        // Everyone can change things: there's no read-only use of the library.
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = watcher
        top.present(controller, animated: true)
    }

    private final class Watcher: NSObject, UICloudSharingControllerDelegate {
        func itemTitle(for csc: UICloudSharingController) -> String? { "setPilot Library" }

        func cloudSharingController(_ csc: UICloudSharingController,
                                    failedToSaveShareWithError error: Error) {
            Task { @MainActor in
                CloudLibrary.shared.progress.notice =
                    CloudLibrary.failed("Couldn't save the change", error, then: "try again") + "."
                await CloudLibrary.shared.refreshHousehold()
            }
        }

        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) {
            Task { @MainActor in await CloudLibrary.shared.refreshHousehold() }
        }

        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) {
            // (A member's Remove Me: leaving the household.)
            Task { @MainActor in await CloudLibrary.shared.stoppedSharing() }
        }
    }
}
#endif

#if WIZ_ICLOUD && os(macOS)
/// Refreshes the household rows when the Mac's sharing screen saves or stops sharing.
final class SharingWatcher: NSObject, NSCloudSharingServiceDelegate {
    static let shared = SharingWatcher()

    /// The sharing window offers only invitations to people chosen, who can change things
    /// (CloudLibrary.sharingOptions).
    func options(for cloudKitSharingService: NSSharingService,
                 share provider: NSItemProvider) -> NSSharingService.CloudKitOptions {
        [.allowPrivate, .allowReadWrite]
    }

    func sharingService(_ sharingService: NSSharingService, didSave share: CKShare) { refresh() }
    // (A member's Remove Me: leaving the household.)
    func sharingService(_ sharingService: NSSharingService, didStopSharing share: CKShare) {
        Task { @MainActor in await CloudLibrary.shared.stoppedSharing() }
    }

    private func refresh() { Task { @MainActor in await CloudLibrary.shared.refreshHousehold() } }
}
#endif

extension View {
    /// Asks what to do when an invitation to a household library is opened here.
    func householdInvitationPrompt() -> some View { modifier(HouseholdInvitationPrompt()) }
}

private struct HouseholdInvitationPrompt: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        #if WIZ_ICLOUD
        let progress = CloudLibrary.shared.progress
        // What's asked, as it is when it's answered (the alert's dismissal may clear it first).
        let invitation = progress.invitation
        let question = progress.householdQuestion
        // Only to view (one made before invitations were for changing things): nothing of this
        // device's could go up, so it's only joined replacing it. The same for one accepted and
        // not joined (the question below), as its share said.
        let viewOnly = invitation?.participantPermission == .readOnly
        let viewOnlyNote: String = viewOnly ? Self.viewOnlyNote : ""
        // Sharing its own library, the account can't join another: nothing to join with, as for
        // one accepted and not joined (`join` checks again, as the role may not be known yet).
        let sharing = progress.role == .owner
        content.alert("Join this household's setPilot library?",
                      isPresented: Binding(get: { progress.invitation != nil },
                                           set: { if !$0 { progress.invitation = nil } })) {
            if !sharing {
                if !viewOnly { Button("Join, Adding Mine") { answer(invitation, addMine: true) } }
                Button("Join, Replacing Mine", role: .destructive) {
                    answer(invitation, addMine: false)
                }
            }
            Button("Not Now", role: .cancel) { progress.invitation = nil }
        } message: {
            if sharing {
                Text("Your library is shared, or people are invited to it, so you can't join another household: first stop sharing yours (Settings › Manage Household).")
            } else {
                Text("Presets, custom scenes, CCT scales, bulbs and signing keys are then shared with everyone in it, on all your devices."
                     + " Replacing yours doesn't keep them."
                     + viewOnlyNote
                     + (progress.putOut
                        ? " This also answers what to do about the household you're no longer in."
                        : progress.household != nil
                            ? " You leave the household you're in now." : ""))
            }
        }
        // Put out of the household (or this account took itself out): a copy, or a fresh start.
        .alert(progress.leftSelf ? "You've left the household"
                   : progress.leftElsewhere ? "Your account is no longer in its household"
                   : "You're no longer in the household",
               isPresented: Binding(get: { progress.leftHousehold },
                                    set: { if !$0 { progress.leftHousehold = false } })) {
            Button("Keep a Copy") { Task { await CloudLibrary.shared.leaveHousehold(keep: true) } }
            Button("Start Fresh", role: .destructive) {
                Task { await CloudLibrary.shared.leaveHousehold(keep: false) }
            }
        } message: {
            if progress.leftElsewhere {
                Text("On another of your devices, your account joined another household, and has since been taken out of that one: its owner stopped sharing it or removed you, or you removed yourself. Keep a copy of that household's presets, custom scenes, CCT scales, bulbs and signing keys as your own library (your devices that were in it bring it, and this one keeps what it hadn't synced), or start with an empty one? Your other devices do the same.")
            } else {
                Text((progress.leftSelf ? "" : "Its owner stopped sharing it or removed you, or you removed yourself on another of your devices. ")
                     + "Keep a copy of its presets, custom scenes, CCT scales, bulbs and signing keys as your own library, or start with an empty one? Your other devices do the same.")
            }
        }
        // Signed out of iCloud: what's here stays, or goes.
        .alert("Signed out of iCloud",
               isPresented: Binding(get: { progress.signedOut },
                                    set: { if !$0 { progress.signedOut = false } })) {
            Button("Keep Them") { CloudLibrary.shared.answerSignedOut(keep: true) }
            Button("Remove Them", role: .destructive) {
                CloudLibrary.shared.answerSignedOut(keep: false)
            }
        } message: {
            Text("Keep this device's presets, custom scenes, CCT scales, bulbs and signing keys, or remove them from it? When you sign in again, what you've changed meanwhile is added to your library or your household's.")
        }
        .alert(progress.notice ?? "",
               isPresented: Binding(get: { progress.notice != nil },
                                    set: { if !$0 { progress.notice = nil } })) {
            Button("OK") { progress.notice = nil }
        }
        // A household accepted and not joined, or what's only here after a change elsewhere.
        .alert(householdTitle(progress.householdQuestion),
               isPresented: Binding(get: { progress.householdQuestion != nil },
                                    set: { if !$0 { progress.householdQuestion = nil } })) {
            if case .noRecord? = progress.householdQuestion {
                // (Sharing its own library, the account can't join another: only declined.)
                if progress.role != .owner {
                    if !progress.pendingViewOnly {
                        Button("Join, Adding Mine") {
                            CloudLibrary.shared.answerHousehold(question, addMine: true)
                        }
                    }
                    Button("Join, Replacing Mine", role: .destructive) {
                        CloudLibrary.shared.answerHousehold(question, addMine: false)
                    }
                }
                Button("Decline") { Task { await CloudLibrary.shared.declineHousehold() } }
            } else if case .leftFresh? = progress.householdQuestion {
                Button("Keep Them") { CloudLibrary.shared.answerHousehold(question, addMine: true) }
                Button("Remove Them", role: .destructive) {
                    CloudLibrary.shared.answerHousehold(question, addMine: false)
                }
            } else {
                Button("Add Them") { CloudLibrary.shared.answerHousehold(question, addMine: true) }
                Button("Leave Them Out", role: .destructive) {
                    CloudLibrary.shared.answerHousehold(question, addMine: false)
                }
            }
            if case .leftFresh? = progress.householdQuestion {} else {
                Button("Not Now", role: .cancel) {
                    CloudLibrary.shared.answerHousehold(question, addMine: nil)
                }
            }
        } message: {
            Text(householdMessage(progress.householdQuestion, sharing: progress.role == .owner,
                                  viewOnly: progress.pendingViewOnly))
        }
        // Coming back to the app: the account may have joined or left a household on another
        // device meanwhile, or a question here been answered there (a device in a household
        // doesn't sync the private database: it's told by the Control zone's push, which iOS
        // may hold back).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await CloudLibrary.shared.becameActive() } }
        }
        #else
        content
        #endif
    }

    #if WIZ_ICLOUD
    private static let viewOnlyNote = " You'll only be able to view it: its owner needs to give you edit access to change anything."

    private func householdTitle(_ question: CloudLibrary.HouseholdQuestion?) -> String {
        if case .newItems(let n)? = question {
            return n == 1
                       ? "1 item here isn't in the household"
                       : "\(n) items here aren't in the household"
        }
        if case .leftFresh(let n)? = question {
            return n == 1
                       ? "1 item here is only on this device"
                       : "\(n) items here are only on this device"
        }
        return "Your account accepted a household's invitation"
    }

    private func householdMessage(_ question: CloudLibrary.HouseholdQuestion?, sharing: Bool,
                                  viewOnly: Bool) -> String {
        if case .newItems? = question {
            return "Your account's library is now this household's, and these items on this device aren't in it: it was joined on another of your devices replacing what was there, say, or this device hadn't synced with it before. Add them to the household, or leave them out?"
        }
        if case .leftFresh? = question {
            return "Your account's library was replaced on another of your devices since this one last synced (a household left starting fresh, say), and these items on this device hadn't reached it. Keep them in your library, or remove them?"
        }
        if sharing {
            return "It was accepted, and joining it wasn't finished. Your library is shared, or people are invited to it, so you can't join another household: decline it, or first stop sharing yours (Settings › Manage Household)."
        }
        if viewOnly {
            return "It was accepted, and joining it wasn't finished. Join it now, replacing your presets, custom scenes, CCT scales, bulbs and signing keys on all your devices with the household's (yours aren't kept), or decline it?" + Self.viewOnlyNote
        }
        return "It was accepted, and joining it wasn't finished. Join it now, adding your presets, custom scenes, CCT scales, bulbs and signing keys to it, or replacing them on all your devices with the household's (yours aren't kept), or decline it?"
    }

    private func answer(_ metadata: CKShare.Metadata?, addMine: Bool) {
        guard let metadata else { return }
        CloudLibrary.shared.progress.invitation = nil
        Task { await CloudLibrary.shared.join(metadata, addMine: addMine) }
    }
    #endif
}
