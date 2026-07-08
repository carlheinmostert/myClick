import Foundation
import os
import RecognitionKit

/// The single owner of the device's local roster of enrolled people (Phase 1 of the central
/// RosterAuthority, founder-approved). Today the local `RosterStore` is constructed independently at
/// many sites (`RosterStore.production()` scattered across the camera, the Clicks screens, the name
/// source, …); each construction reads the same warm `roster.json`, but there is no ONE in-memory
/// publisher of "who is enrolled", so a surface that wants a live, reinstall-healed list has to
/// re-implement the #473 server-merge itself (only `RosterListView` did — which is exactly why the
/// Clicks opt-in picker showed an empty list right after a reinstall). This type is that one publisher.
///
/// ## What it owns
///
/// `RosterAuthority` OWNS exactly one `RosterStore` — the same kind every site already shares by
/// reading the same file — and re-publishes the enrolled `people` whenever the roster changes. It is
/// the SINGLE WRITER: every mutation (add / upsert / delete / rename / correction / template replace /
/// capture or variant removal) FORWARDS to the owned store and then re-reads `store.all()` to refresh
/// `people`. Reads (`all()`, `name(for:)`, `nameSnapshot()`) pass straight through. Recognition keeps
/// reading the SAME `RosterStore` object (handed in via `store`), so recognition stays byte-identical —
/// this type adds a publisher and a server-rehydrate step ON TOP of the existing store, it does not
/// replace or re-path it.
///
/// ## The rehydrate step (#473, now persisted)
///
/// `rehydrateFromServerIfNeeded` lifts the EXACT server-merge `RosterListView.mergeServerPeople` ran
/// (the durable `ServerBackedNameSource` rows + names, plus `OwnerFamilyRoster`'s capture rebuild) and
/// adds the step that view never had: it PERSISTS the recovered people to `roster.json` via
/// `store.upsert` — but ONLY the rows whose captures were genuinely rebuilt from the server. A
/// cloud-only / synced row (no rebuildable captures) is PUBLISHED so the user sees they're still
/// recognised, but is NEVER written to disk: persisting a zero-capture record, or a capture we could
/// not decrypt, would be a privacy violation (we never write a biometric we couldn't actually
/// reconstruct). It respects `store.hasUnreadableRoster` (a present-but-undecryptable roster is never
/// clobbered) and is idempotent + fail-soft (a transport / decrypt blip keeps the current list, logs
/// loudly, never blanks or crashes).
@MainActor
final class RosterAuthority: ObservableObject {
    private static let log = Logger(subsystem: "camera.myclick", category: "RosterAuthority")

    /// The owned local roster — the ONE writer. Exposed read-only as `store` so recognition (and the
    /// not-yet-migrated Phase 2-4 sites) read the IDENTICAL object, never a fresh construction.
    private let rosterStore: RosterStore

    /// The published enrolled people. Seeded SYNCHRONOUSLY from `store.all()` at init so the first
    /// render already has the warm on-disk roster (no empty flash before an async load). Re-published
    /// by every mutator and by `rehydrateFromServerIfNeeded`.
    @Published private(set) var people: [EnrolledPerson]

    /// #473 — EVERY server-sourced person id absent from the LOCAL roster (whether their captures were
    /// rebuilt or not). These have no local record to swipe-delete; a consuming list uses this to skip
    /// the swipe handler. Strictly the superset of `cloudOnlyIDs`. Empty until the first rehydrate.
    @Published private(set) var serverSourcedIDs: Set<UUID> = []

    /// #473 — the DISPLAY pivot: the subset of server-sourced people whose CAPTURES could NOT be
    /// rebuilt (no family Click, a decrypt failure, or a fail-closed roster miss). A consuming row shows
    /// the honest "synced · recognised here" line instead of a capture count for these. Strictly a
    /// subset of `serverSourcedIDs`. Empty until the first rehydrate.
    @Published private(set) var cloudOnlyIDs: Set<UUID> = []

    /// True only while a `rehydrateFromServerIfNeeded` round-trip is in flight, so a surface can show a
    /// calm "checking your account…" affordance without ever blanking the warm list.
    @Published private(set) var isRehydrating: Bool = false

    /// A factory for the durable, reinstall-surviving name + row source (#473). A factory (not a stored
    /// instance) so each rehydrate gets a fresh server round-trip, matching `mergeServerPeople`, which
    /// constructed a new `ServerBackedNameSource()` every call. Injectable for tests.
    private let serverNames: () -> ServerNameSourcing

    /// Rebuild the owner's family persons' CAPTURES from the server (#473 captures half). Defaults to
    /// the real `OwnerFamilyRoster.reconstructedFamilyPersons`; injectable for tests so the family-Click
    /// decrypt round-trip is a deterministic seam.
    private let reconstructFamilyPersons: () async -> [UUID: EnrolledPerson]

    /// The durable record of deliberately-deleted person ids — the half of the "delete must purge the
    /// server" fix that tells a DELIBERATE delete apart from a REINSTALL gap. A `delete` records the id
    /// here; `rehydrateFromServerIfNeeded` SKIPS any tombstoned id (so a heal before the server purge
    /// confirms can never resurrect a deliberately-deleted person), and prunes the entry once the server
    /// no longer returns it. Persisted (survives launches); injectable for tests.
    private let tombstone: DeletionTombstone

    /// The SERVER purge seam: `delete_person` (migration 0056) removes the person's crypto rows, opt-ins,
    /// guardianships, and the person row. Defaults to the shared `Backend.api`; injectable for tests as a
    /// spy. Called fail-soft inside `delete` — a transport failure rethrows so the caller can retry, but
    /// the tombstone + local removal have already landed (the tombstone is what blocks resurrection until a
    /// later purge succeeds).
    private let deleteApi: PersonDeletionApi

    /// The account id of the LAST rehydrate, so a repeat call for the same account can short-circuit the
    /// already-done work. Cleared when the account changes. Lets the sign-in fire be safely idempotent.
    private var lastRehydratedAccountID: UUID?

    /// The encrypted hub-snapshot store (offline hardening, 2026-07-08): the durable home of the
    /// NON-BIOMETRIC owned-person identity metadata (`ClicksHubSnapshot.personNames`, id + display name
    /// only). A successful rehydrate WRITES it through; a cold OFFLINE launch reads it back via
    /// `hydrateCloudPersonsFromSnapshot` so cloud-enrolled people are still confirmable. Injectable so
    /// tests run against an isolated store.
    private let snapshotStore: ClicksHubSnapshotStore

    // MARK: - Construction

    /// The production authority: owns the shared production `RosterStore` (with its real encrypted
    /// sidecar store, already launch-reconciled). The app root constructs exactly one of these.
    static func production() -> RosterAuthority {
        RosterAuthority(store: RosterStore.production())
    }

    /// Build over an explicit `RosterStore` (the production path passes the shared store). The server
    /// seams default to the real #473 collaborators; tests inject deterministic ones.
    init(store: RosterStore,
         serverNames: @escaping () -> ServerNameSourcing = { ServerBackedNameSource() },
         reconstructFamilyPersons: @escaping () async -> [UUID: EnrolledPerson] = {
             await OwnerFamilyRoster.reconstructedFamilyPersons()
         },
         tombstone: DeletionTombstone = DeletionTombstone(),
         deleteApi: PersonDeletionApi = Backend.api,
         snapshotStore: ClicksHubSnapshotStore = .shared) {
        self.rosterStore = store
        self.serverNames = serverNames
        self.reconstructFamilyPersons = reconstructFamilyPersons
        self.tombstone = tombstone
        self.deleteApi = deleteApi
        self.snapshotStore = snapshotStore
        // Seed synchronously so the first render already shows the warm on-disk roster.
        self.people = store.all()
    }

    #if DEBUG
    /// DEBUG seam: build the authority over an already-constructed store with explicit server seams, so
    /// a rig / test can drive the rehydrate against deterministic fakes. Mirrors `init(store:)` but makes
    /// the seams positional-friendly for tests.
    static func testing(store: RosterStore,
                        serverNames: @escaping () -> ServerNameSourcing = { ServerBackedNameSource() },
                        reconstructFamilyPersons: @escaping () async -> [UUID: EnrolledPerson] = { [:] },
                        tombstone: DeletionTombstone = DeletionTombstone(),
                        deleteApi: PersonDeletionApi = Backend.api,
                        snapshotStore: ClicksHubSnapshotStore = .shared)
        -> RosterAuthority {
        RosterAuthority(store: store, serverNames: serverNames,
                        reconstructFamilyPersons: reconstructFamilyPersons,
                        tombstone: tombstone, deleteApi: deleteApi,
                        snapshotStore: snapshotStore)
    }
    #endif

    /// The owned store, read-only. Recognition (`ViewfinderModel`) and the still-unmigrated Phase 2-4
    /// sites read THIS exact object — never a fresh `RosterStore.production()` — so the recognition
    /// roster source stays byte-identical and there is one local roster object in the app.
    var store: RosterStore { rosterStore }

    // MARK: - Reads (pass-through)

    /// The locally-enrolled people, straight from the owned store. (`people` is the published mirror.)
    func all() -> [EnrolledPerson] { rosterStore.all() }

    /// The local roster name for a person id, or `nil` when not enrolled locally.
    func name(for id: UUID) -> String? { rosterStore.all().first(where: { $0.id == id })?.name }

    /// A snapshot of every local roster name by id — the same seed `ServerBackedNameSource` takes.
    func nameSnapshot() -> [UUID: String] {
        Dictionary(rosterStore.all().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// True when this person id was deliberately deleted and its server purge has not yet confirmed — a
    /// server-sourced heal (this authority's own rehydrate, OR the legacy `RosterListView.mergeServerPeople`)
    /// must SKIP it, or a deleted person whose purge failed (e.g. offline) would visually reappear. Exposes
    /// the durable tombstone read so any heal path can stay resurrection-correct.
    func isTombstoned(_ id: UUID) -> Bool { tombstone.contains(id) }

    /// Re-read the owned store and re-publish `people`. The single republish primitive; every mutator
    /// calls it after forwarding, and a consumer can call it after an out-of-band store change.
    func reloadFromStore() {
        people = rosterStore.all()
    }

    // MARK: - Mutators (forward to the one writer, then republish)

    func add(_ person: EnrolledPerson) throws {
        try rosterStore.add(person)
        reloadFromStore()
    }

    func upsert(_ person: EnrolledPerson) throws {
        try rosterStore.upsert(person)
        reloadFromStore()
    }

    /// The SINGLE delete path (every call site routes here): purge the person LOCALLY and on the SERVER,
    /// guarded by a durable tombstone so a heal can never resurrect them.
    ///
    /// Order is deliberate and is the whole fix:
    ///   1. RECORD the id in the persisted tombstone FIRST. This is what blocks `rehydrateFromServerIfNeeded`
    ///      from re-adding the person if the server purge fails or a relaunch races it. It must land before
    ///      anything that can throw, so a deliberate delete is never silently undone.
    ///   2. Remove the person from the LOCAL roster + re-publish (`store.delete` shreds their sidecars; the
    ///      published `people` refresh is the #504 fix — the live list updates at once).
    ///   3. Call the SERVER purge RPC (`delete_person`, migration 0056). Fail-soft on transport: a failure
    ///      RETHROWS so the caller can surface a retry, but the tombstone + local removal have already
    ///      landed — the person stays gone locally and the tombstone keeps them out of the heal until a
    ///      later purge succeeds. The tombstone entry is pruned by the next heal once the server confirms
    ///      the person is gone.
    ///
    /// `throws` from step 2 (a local disk / sidecar-shred error) also surfaces loudly — but the tombstone
    /// is already recorded, so even that path cannot leave a delete that the heal would resurrect.
    func delete(_ id: UUID) async throws {
        // 1. Durable tombstone FIRST — the resurrection guard, recorded before anything that can throw.
        tombstone.record(id)
        // 2. Local removal + re-publish (the #504 live-list refresh).
        try rosterStore.delete(id)
        reloadFromStore()
        // 3. Server purge (fail-soft: rethrow for retry, but the tombstone already protects against the heal).
        do {
            try await deleteApi.deletePerson(personID: id)
        } catch {
            Self.log.error(
                "server purge failed for a deleted person (tombstoned + removed locally; will retry; heal stays blocked): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    func rename(_ id: UUID, to name: String) throws {
        try rosterStore.rename(id, to: name)
        reloadFromStore()
    }

    @discardableResult
    func appendCorrection(toPersonID personID: UUID,
                          embedding: Embedding,
                          pose: String,
                          score: Double,
                          yaw: Double,
                          pitch: Double,
                          variant: String?,
                          occludesEyes: Bool,
                          maxCaptures: Int = EnrolledPerson.defaultMaxCapturesPerPerson) throws -> UUID? {
        let id = try rosterStore.appendCorrection(
            toPersonID: personID, embedding: embedding, pose: pose, score: score,
            yaw: yaw, pitch: pitch, variant: variant, occludesEyes: occludesEyes,
            maxCaptures: maxCaptures)
        reloadFromStore()
        return id
    }

    func replaceTemplates(_ id: UUID, with captures: [QualityCapture]) throws {
        try rosterStore.replaceTemplates(id, with: captures)
        reloadFromStore()
    }

    func removeCapture(personID: UUID, captureID: UUID) throws {
        try rosterStore.removeCapture(personID: personID, captureID: captureID)
        reloadFromStore()
    }

    func removeVariant(personID: UUID, variant: String?) throws {
        try rosterStore.removeVariant(personID: personID, variant: variant)
        reloadFromStore()
    }

    func renameVariant(personID: UUID, from: String, to rawName: String) throws {
        try rosterStore.renameVariant(personID: personID, from: from, to: rawName)
        reloadFromStore()
    }

    // MARK: - #473 server rehydrate (lifted from RosterListView.mergeServerPeople, now persisted)

    /// Heal the local roster from the server after a reinstall (or the first sign-in on a new device),
    /// and PERSIST what we could genuinely rebuild. This LIFTS the exact #473 merge `RosterListView`
    /// ran — the durable `ServerBackedNameSource` rows + names plus `OwnerFamilyRoster`'s capture
    /// rebuild — and adds the missing step that view never had: it writes the rebuilt-capture people
    /// back to `roster.json` so EVERY surface that reads the store (the Clicks opt-in picker, the camera
    /// name source, …) sees them, not just the My Family list that re-merged in memory.
    ///
    /// PRIVACY (the load-bearing rule):
    ///   - A person whose captures were genuinely REBUILT from the server (the owner holds the family
    ///     Click key, the blobs decrypted) is `upsert`-ed: a real biometric the device can hold.
    ///   - A CLOUD-ONLY / synced row (no rebuildable captures — no family Click, a decrypt failure, or a
    ///     fail-closed miss) is PUBLISHED (so the user sees they're still recognised) but NEVER persisted.
    ///     We do not write a capture we couldn't decrypt, and we never write a zero-capture record.
    ///
    /// FAIL-SOFT + IDEMPOTENT (matches `mergeServerPeople`):
    ///   - Not signed in → no server to source from → keep the current list, no-op.
    ///   - `store.hasUnreadableRoster` → a present-but-undecryptable roster is preserved aside; we must
    ///     never let a rehydrate clobber it, so we keep the published list and skip persistence.
    ///   - A failed refresh / empty server rows → keep the local-only list (never blanks it).
    ///   - A second call for the same account short-circuits (the work is already persisted/published).
    ///   - Any thrown `upsert` is caught per-person and logged loudly; the in-memory publish still lands,
    ///     so a single disk hiccup never aborts the whole heal or crashes.
    func rehydrateFromServerIfNeeded(accountID: UUID?) async {
        guard let accountID else { return }            // not signed in → no server to source from

        // Idempotent: a repeat call for the SAME account is a no-op (the heal already ran). A different
        // account resets the latch (e.g. the DEBUG switcher), so its own heal runs once.
        if lastRehydratedAccountID == accountID { return }

        // PRESERVED-ROSTER GUARD: a present-but-undecryptable roster is held aside (RosterStore.load). We
        // must never overwrite it — keep whatever is published and do not run the persisting heal.
        if rosterStore.hasUnreadableRoster {
            Self.log.error("rehydrate skipped: local roster is present-but-unreadable, never clobbering it")
            return
        }

        isRehydrating = true
        defer { isRehydrating = false }

        // --- The #473 merge, lifted VERBATIM from RosterListView.mergeServerPeople ---
        let serverNameSource = serverNames()
        await serverNameSource.refresh()               // one server round-trip populates rows + names
        let rows = serverNameSource.ownedPersons()
        guard !rows.isEmpty else { return }            // nothing on the server (or refresh failed) → keep local
        let names = serverNameSource.nameByID()
        // Rebuild the owner's family persons' CAPTURES from the server (fail-soft → empty map). Keyed by
        // person id so each cloud row can claim its real captures; a person absent here gets the
        // synced/empty fallback below.
        let reconstructed = await reconstructFamilyPersons()
        let local = rosterStore.all()
        let localIDs = Set(local.map(\.id))
        // TOMBSTONE PRUNE (the "delete must purge the server" fix, confirmation half): any id we
        // deliberately deleted that the server NO LONGER returns has had its purge confirmed — drop its
        // tombstone so it doesn't linger forever. The set of ids the server still owns is exactly `rows`.
        let serverIDs = Set(rows.map(\.personID))
        for tombstoned in tombstone.all() where !serverIDs.contains(tombstoned) {
            tombstone.remove(tombstoned)
        }
        var cloud: [EnrolledPerson] = []
        var synced: Set<UUID> = []
        var serverSourced: Set<UUID> = []
        // The rebuilt-capture people to PERSIST (the new step). A cloud-only row never lands here.
        var toPersist: [EnrolledPerson] = []
        // SKIP tombstoned ids (the resurrection guard): a person the owner deliberately deleted whose
        // server purge has not yet confirmed is still on the server but must be neither published nor
        // persisted — otherwise the heal resurrects them. `!tombstone.contains` is the only line that
        // changes the #473 merge; a non-tombstoned reinstall-gap person heals exactly as before.
        for row in rows where !localIDs.contains(row.personID) && !tombstone.contains(row.personID) {
            let name = names[row.personID] ?? Self.cloudPersonNamePlaceholder
            serverSourced.insert(row.personID)   // no local record → swipe-delete skips it (rebuilt or not)
            if let rebuilt = reconstructed[row.personID], !rebuilt.captures.isEmpty {
                // Real captures rebuilt from the server → the NORMAL capture-count row (name + "N captures
                // on file"). Keep the durable server NAME (the reconstruction used a placeholder name).
                let person = EnrolledPerson(id: row.personID, name: name, captures: rebuilt.captures)
                cloud.append(person)
                // THE MISSING STEP (#473 persisted): a person we could genuinely rebuild is written back
                // to roster.json, so every store reader — not just this in-memory publish — sees them.
                toPersist.append(person)
            } else {
                // No rebuildable captures → the honest cloud-only "synced · recognised here" row, no count.
                // PUBLISHED but NOT persisted (privacy: never write a capture we couldn't decrypt, never a
                // zero-capture record).
                cloud.append(EnrolledPerson(id: row.personID, name: name, captures: []))
                synced.insert(row.personID)
            }
        }

        // Persist the rebuilt-capture people FIRST (fail-soft per person), then publish. `upsert` re-reads
        // the disk through the one writer; a thrown write is logged loudly and skipped, never aborts the heal.
        for person in toPersist {
            do {
                try rosterStore.upsert(person)
            } catch {
                Self.log.error(
                    "rehydrate persist failed for a rebuilt person (publishing it anyway): \(String(describing: error), privacy: .public)")
            }
        }

        // Publish: the local roster (now including any just-persisted people) plus the cloud-only rows that
        // were not persisted. Re-read the store so a just-upserted person is reflected once, not twice.
        let persistedLocal = rosterStore.all()
        let persistedIDs = Set(persistedLocal.map(\.id))
        let cloudOnly = cloud.filter { !persistedIDs.contains($0.id) }
        people = persistedLocal + cloudOnly
        cloudOnlyIDs = synced
        serverSourcedIDs = serverSourced
        lastRehydratedAccountID = accountID

        // OFFLINE HARDENING WRITE-THROUGH (2026-07-08): persist the heal's IDENTITY METADATA — person id
        // + display name, for EVERY server-owned person — into the encrypted hub snapshot
        // (`personNames`), so the NEXT cold launch can confirm these identities OFFLINE (see
        // `hydrateCloudPersonsFromSnapshot`). Strictly non-biometric: no captures, no embeddings, no key
        // material — a cloud-only person still never lands in `roster.json` (the privacy rule above is
        // untouched). No-op when no hub snapshot exists yet (the hub sync mints the bundle; identity
        // metadata joins it once there is one).
        let identityMetadata = Dictionary(
            rows.map { ($0.personID, names[$0.personID] ?? Self.cloudPersonNamePlaceholder) },
            uniquingKeysWith: { first, _ in first })
        snapshotStore.updateIfPresent(accountID: accountID) { snapshot in
            snapshot.personNames = identityMetadata
        }
    }

    /// OFFLINE IDENTITY HYDRATION (offline hardening, 2026-07-08): publish cloud-person identity
    /// metadata (id + name ONLY) from the persisted hub snapshot, so a cold launch WITHOUT connectivity
    /// still lists — and can confirm — people enrolled from another device. The server rehydrate
    /// (`rehydrateFromServerIfNeeded`) cannot run offline (provisioning fails before its seam fires), so
    /// this is the launch-path counterpart that reads back what the last successful heal wrote through.
    ///
    /// SAME PRIVACY SHAPE as the online heal's cloud-only branch: published, never persisted to
    /// `roster.json` (no biometric is written — a snapshot row has no captures to write). Recognition of
    /// these people offline does NOT depend on this method — the camera already decrypts them from the
    /// snapshot's `perClickCapture` roster ciphertext; this restores the id+name half (the published
    /// roster row, the identify picker, and the `FaceIdentityHydration` name→id heal for id-less legacy
    /// faces), which is what lens verdicts key consent on.
    ///
    /// FAIL-SOFT + NON-CLOBBERING: no snapshot / empty metadata → keep the local list; a TOMBSTONED id
    /// is skipped (a deliberate delete stays deleted offline); ids already in the local roster are
    /// untouched; and once the ONLINE heal has run for this account (`lastRehydratedAccountID`), this is
    /// a no-op — the server truth already published.
    func hydrateCloudPersonsFromSnapshot(accountID: UUID) {
        guard lastRehydratedAccountID != accountID else { return }
        guard let snapshot = snapshotStore.load(accountID: accountID), !snapshot.personNames.isEmpty else {
            return
        }
        let local = rosterStore.all()
        let localIDs = Set(local.map(\.id))
        var cloudOnly: [EnrolledPerson] = []
        var hydratedIDs: Set<UUID> = []
        for (personID, name) in snapshot.personNames
        where !localIDs.contains(personID) && !tombstone.contains(personID) {
            cloudOnly.append(EnrolledPerson(id: personID, name: name, captures: []))
            hydratedIDs.insert(personID)
        }
        guard !hydratedIDs.isEmpty else { return }
        // Deterministic order (by name, then id) so the published list is stable across launches.
        cloudOnly.sort { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        people = local + cloudOnly
        cloudOnlyIDs = hydratedIDs
        serverSourcedIDs = hydratedIDs
    }

    /// The honest label for a server-sourced person whose name could not be resolved (server decrypt
    /// failed AND no local roster name to fall back to — rare post-reinstall edge). Never a blank.
    /// Lifted from `RosterListView.cloudPersonNamePlaceholder`.
    private static let cloudPersonNamePlaceholder = "Your person"
}

/// The read surface `RosterAuthority` needs from the durable #473 name + row source: one server
/// round-trip (`refresh`), then the synchronous snapshots of the owner's rows and their resolved names.
/// `ServerBackedNameSource` already provides exactly these three; the protocol is a seam so a test can
/// inject a deterministic source without a live server, crypto, or auth session.
protocol ServerNameSourcing {
    /// Rebuild from the server (fail-soft inside the implementation — a blip keeps the last-good cache).
    func refresh() async
    /// The owner's person rows from the last successful refresh (the reinstall-surviving ROW set).
    func ownedPersons() -> [MyPersonRow]
    /// The resolved name-by-id snapshot from the last successful refresh.
    func nameByID() -> [UUID: String]
}

extension ServerBackedNameSource: ServerNameSourcing {}

/// The narrow SERVER purge seam `RosterAuthority.delete` depends on: one RPC that removes a person and all
/// their server rows (`delete_person`, migration 0056). Named as a protocol so the delete is unit-testable
/// with a spy (no live server / crypto / auth); `ApiClient` already implements `deletePerson`, so the
/// conformance adds nothing.
protocol PersonDeletionApi: Sendable {
    /// Purge the person server-side (guardian-gated + idempotent server-side). Throws on transport failure
    /// so the caller can retry; the tombstone keeps the heal blocked until a retry succeeds.
    func deletePerson(personID: UUID) async throws
}

extension ApiClient: PersonDeletionApi {}
