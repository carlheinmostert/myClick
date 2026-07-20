import XCTest
import RecognitionKit
@testable import MyClick

/// Tests for `RosterAuthority` (Phase 1 of the central roster owner). Three contracts:
///
///   1. **The publisher.** `people` is seeded synchronously from the owned store at init, and every
///      mutator forwards to the one writer and re-publishes.
///   2. **The #473 rehydrate, NOW PERSISTED.** A reinstall heal `upsert`s the people whose CAPTURES were
///      genuinely rebuilt from the server, but NEVER persists a cloud-only / synced row (no rebuildable
///      captures) — the privacy rule (never write a capture you couldn't decrypt, never a zero-capture
///      record). Idempotent (a second call no-ops) and fail-soft (a throwing server source keeps the
///      existing list).
///   3. **The delete purges the server, and KEEPS TRYING UNTIL IT DOES.** A delete tombstones the id,
///      removes it locally, then purges server-side; a failed purge stays owed and is driven to completion
///      by `reconcilePendingPurges`. See the section comment above those tests for the fail-open that
///      shipped because this third contract was documented but never implemented.
///
/// The server seams are injected as deterministic doubles (no live server / crypto / auth), matching the
/// #473 test idiom in `BackendRosterProviderTests` (a fake name source + a fake capture rebuild).
final class RosterAuthorityTests: XCTestCase {
    /// Each test gets its own keychain account so the keychain-stored roster key is isolated and removed
    /// in tearDown — no cross-test bleed (mirrors `RosterStoreTests`).
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        cryptoKeys.forEach { $0.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    private func isolatedCryptoKey() -> RosterCryptoKey {
        let k = RosterCryptoKey(account: "test." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(k)
        return k
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }

    private func tempStore(at url: URL? = nil) -> RosterStore {
        RosterStore(fileURL: url ?? tempURL(), cryptoKey: isolatedCryptoKey())
    }

    private func capture(_ value: Float, pose: String = "straight") -> QualityCapture {
        QualityCapture(pose: pose, embedding: try! Embedding(values: (0..<512).map { _ in value }),
                       score: -1, yaw: 0, pitch: 0)
    }

    private func person(_ name: String, id: UUID = UUID()) -> EnrolledPerson {
        EnrolledPerson(id: id, name: name, captures: [capture(0.1)])
    }

    /// A `MyPersonRow` for a server-owned person id (the rest of the row is union-irrelevant filler).
    private func personRow(_ id: UUID) -> MyPersonRow {
        MyPersonRow(personID: id, displayNameCiphertextBase64: nil, isSelf: false,
                    ageBandCiphertextBase64: nil, ageBandLegacy: nil,
                    nameNeedsBackfill: true, ageBandNeedsBackfill: true)
    }

    // MARK: - the publisher

    @MainActor
    func test_people_seededSynchronouslyFromStoreAtInit() throws {
        let store = tempStore()
        try store.add(person("Ada"))
        // The authority must show the warm on-disk roster on the very first read — no async load.
        let authority = RosterAuthority(store: store)
        XCTAssertEqual(authority.people.map(\.name), ["Ada"])
    }

    @MainActor
    func test_mutators_forwardToStore_andRepublishPeople() async throws {
        let store = tempStore()
        let authority = RosterAuthority(store: store, tombstone: tombstone(), deleteApi: SpyDeletionApi())
        XCTAssertTrue(authority.people.isEmpty)

        let ada = person("Ada")
        try authority.add(ada)
        XCTAssertEqual(authority.people.map(\.name), ["Ada"], "add re-publishes")
        XCTAssertEqual(store.all().map(\.name), ["Ada"], "and forwards to the one writer")

        try authority.rename(ada.id, to: "Annie")
        XCTAssertEqual(authority.people.first?.name, "Annie", "rename re-publishes")
        XCTAssertEqual(store.all().first?.name, "Annie")

        let fresh = (0..<4).map { capture(Float($0)) }
        try authority.replaceTemplates(ada.id, with: fresh)
        XCTAssertEqual(authority.people.first?.captures.count, 4, "replaceTemplates re-publishes")

        try authority.upsert(EnrolledPerson(id: ada.id, name: "Annie", captures: [capture(0.9)]))
        XCTAssertEqual(authority.people.first?.captures.count, 1, "upsert re-publishes")

        try await authority.delete(ada.id)
        XCTAssertTrue(authority.people.isEmpty, "delete re-publishes")
        XCTAssertTrue(store.all().isEmpty)
    }

    /// ITEM 2 — the "add" twin of the #504 delete-refresh test. Enrolment persists a person via
    /// `RosterAuthority.upsert` (the enrolment site now routes through the shared authority instead of
    /// `store.upsert` directly), so the just-enrolled person must appear in the published `people` AT ONCE
    /// — which is exactly what the Clicks opt-in picker binds. Before the fix, enrolment wrote to the store
    /// directly and the publisher never re-fired, so the picker stayed stale until a restart re-seeded it.
    @MainActor
    func test_enrol_viaUpsert_immediatelyRepublishesPeople() throws {
        let store = tempStore()
        let authority = RosterAuthority(store: store, tombstone: tombstone(), deleteApi: SpyDeletionApi())
        XCTAssertTrue(authority.people.isEmpty, "precondition: no one enrolled yet")

        // Enrol a brand-new person the way the enrolment site now does (through the shared authority).
        let mila = person("Mila")
        try authority.upsert(mila)

        XCTAssertEqual(authority.people.map(\.name), ["Mila"],
                       "the just-enrolled person appears in the published people at once (the picker source)")
        XCTAssertEqual(store.all().map(\.id), [mila.id], "and it was forwarded to the one writer")

        // A second enrol (e.g. enrolment's idempotent auto-save under one id) keeps a single, refreshed row.
        try authority.upsert(EnrolledPerson(id: mila.id, name: "Mila R", captures: mila.captures))
        XCTAssertEqual(authority.people.map(\.name), ["Mila R"], "a re-enrol under one id re-publishes in place")
        XCTAssertEqual(authority.people.count, 1, "no duplicate row from the idempotent re-save")
    }

    // MARK: - #473 rehydrate: persists rebuilt-capture people, NOT cloud-only rows

    @MainActor
    func test_rehydrate_persistsRebuiltCapturePeople_butNotCloudOnlyRows() async throws {
        let store = tempStore()
        // A reinstall: the local roster starts EMPTY (the file is wiped on uninstall).
        let rebuilt = UUID()    // server owns this person AND we can rebuild their captures from the family Click
        let cloudOnly = UUID()  // server owns this person but we CANNOT rebuild their captures
        let names = [rebuilt: "Mila", cloudOnly: "Theo"]

        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [rebuilt, cloudOnly].map(self.personRow), names: names) },
            reconstructFamilyPersons: {
                // Only `rebuilt` has rebuildable captures; `cloudOnly` is absent from the map.
                [rebuilt: EnrolledPerson(id: rebuilt, name: "placeholder",
                                         captures: [self.capture(0.5), self.capture(0.6)])]
            })

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())

        // PERSISTED: the rebuilt-capture person is written to roster.json with their real captures + the
        // durable server name.
        let onDisk = store.all()
        XCTAssertEqual(onDisk.map(\.id), [rebuilt], "only the rebuilt-capture person is persisted")
        XCTAssertEqual(onDisk.first?.name, "Mila", "the durable server name is kept, not the rebuild placeholder")
        XCTAssertEqual(onDisk.first?.captures.count, 2, "their real captures are persisted")

        // NOT PERSISTED: the cloud-only person is never written (privacy — no decryptable capture, never a
        // zero-capture record). But it IS published, and flagged.
        XCTAssertFalse(onDisk.contains { $0.id == cloudOnly }, "a cloud-only row is never written to disk")
        XCTAssertEqual(Set(authority.people.map(\.id)), [rebuilt, cloudOnly], "both are PUBLISHED")
        XCTAssertEqual(authority.serverSourcedIDs, [rebuilt, cloudOnly], "both are server-sourced (no local record)")
        XCTAssertEqual(authority.cloudOnlyIDs, [cloudOnly], "only the un-rebuildable one is cloud-only")
        XCTAssertFalse(authority.isRehydrating, "the in-flight flag is cleared when the heal finishes")
    }

    @MainActor
    func test_rehydrate_isIdempotent_secondCallForSameAccountNoOps() async throws {
        let store = tempStore()
        let rebuilt = UUID()
        let refreshes = RefreshCounter()
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(rebuilt)], names: [rebuilt: "Mila"],
                                           onRefresh: { refreshes.bump() }) },
            reconstructFamilyPersons: {
                [rebuilt: EnrolledPerson(id: rebuilt, name: "p", captures: [self.capture(0.5)])]
            })

        let account = UUID()
        await authority.rehydrateFromServerIfNeeded(accountID: account)
        await authority.rehydrateFromServerIfNeeded(accountID: account)

        XCTAssertEqual(refreshes.value, 1, "a repeat call for the same account short-circuits (one server round-trip)")
        XCTAssertEqual(store.all().map(\.id), [rebuilt], "the person is persisted exactly once, no duplicate")
    }

    @MainActor
    func test_rehydrate_failSoft_throwingServerSourceKeepsExistingPeople() async throws {
        let store = tempStore()
        // A warm local roster already on disk — the heal must NOT blank it on a transport blip.
        let existing = person("Ada")
        try store.add(existing)
        let authority = RosterAuthority(store: store)
        // Re-seed people from the store (the explicit add above happened after init in this test).
        authority.reloadFromStore()
        XCTAssertEqual(authority.people.map(\.name), ["Ada"])

        // A server source whose refresh "fails" (returns no rows) keeps the local-only list.
        let failing = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [], names: [:]) },
            reconstructFamilyPersons: { [:] })
        await failing.rehydrateFromServerIfNeeded(accountID: UUID())
        XCTAssertEqual(failing.people.map(\.name), ["Ada"], "an empty/failed refresh keeps the warm list, never blanks it")
        XCTAssertEqual(store.all().map(\.name), ["Ada"], "and never clobbers the on-disk roster")
    }

    @MainActor
    func test_rehydrate_notSignedIn_isNoOp() async throws {
        let store = tempStore()
        try store.add(person("Ada"))
        var refreshed = false
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(UUID())], names: [:],
                                           onRefresh: { refreshed = true }) },
            reconstructFamilyPersons: { [:] })
        authority.reloadFromStore()

        await authority.rehydrateFromServerIfNeeded(accountID: nil)
        XCTAssertFalse(refreshed, "no account → no server round-trip")
        XCTAssertEqual(authority.people.map(\.name), ["Ada"], "the warm list is untouched when signed out")
    }

    // MARK: - delete purges the server (the founder bug: a local delete left the server rows, and the
    //         #473 heal then resurrected the person on next launch)

    private func tombstone() -> DeletionTombstone {
        DeletionTombstone(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".tombstone.json"))
    }

    /// Deleting a person must (1) tombstone the id, (2) remove it locally, AND (3) call the SERVER purge
    /// RPC. Before this fix the server rows were left behind, which is what let the reinstall-heal
    /// resurrect the person.
    @MainActor
    func test_delete_recordsTombstone_andCallsServerPurge() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let api = SpyDeletionApi()
        let bone = tombstone()
        let authority = RosterAuthority(store: store, tombstone: bone, deleteApi: api)
        authority.reloadFromStore()

        try await authority.delete(ada.id)

        XCTAssertTrue(store.all().isEmpty, "the local roster row is removed")
        XCTAssertTrue(authority.people.isEmpty, "and the published people refresh (the #504 regression)")
        let purged = await api.deleted
        XCTAssertEqual(purged, [ada.id], "the server purge RPC is called for the deleted person")
        XCTAssertTrue(bone.contains(ada.id), "the id is tombstoned so a heal before the purge confirms can't resurrect it")
    }

    /// #504 — a delete must immediately refresh the published `people`. (Covered above too, but pinned on
    /// its own so a future change to the publish path can't silently regress the live-list update.)
    @MainActor
    func test_delete_refreshesPublishedPeople() async throws {
        let store = tempStore()
        let ada = person("Ada")
        let bob = person("Bob")
        try store.add(ada)
        try store.add(bob)
        let authority = RosterAuthority(store: store, tombstone: tombstone(), deleteApi: SpyDeletionApi())
        XCTAssertEqual(Set(authority.people.map(\.name)), ["Ada", "Bob"])

        try await authority.delete(ada.id)
        XCTAssertEqual(authority.people.map(\.name), ["Bob"], "the deleted person disappears from the live list at once")
    }

    /// FIX 1 — an inline RENAME must immediately refresh the published `people` (the twin of the #504
    /// delete fix). The person-detail edit historically called `store.rename` directly, which persisted
    /// the new name but never re-published `RosterAuthority.people`, so the Clicks opt-in picker / the
    /// live recognised list kept the OLD name until a restart re-seeded the publisher from disk. Routing
    /// through `authority.rename` re-reads the store and re-publishes at once.
    @MainActor
    func test_rename_refreshesPublishedPeople() throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let authority = RosterAuthority(store: store, tombstone: tombstone(), deleteApi: SpyDeletionApi())
        XCTAssertEqual(authority.people.map(\.name), ["Ada"])

        try authority.rename(ada.id, to: "Annie")
        XCTAssertEqual(authority.people.first?.name, "Annie",
                       "the renamed person shows the new name in the live list at once (the picker source)")
        XCTAssertEqual(authority.people.first?.id, ada.id, "same row, renamed in place — no duplicate")
        XCTAssertEqual(store.all().first?.name, "Annie", "and the rename was forwarded to the one writer")
    }

    /// A transport failure on the server purge must NOT lose the tombstone (the tombstone is what prevents
    /// resurrection until a later purge succeeds), and must NOT abort the local removal. It surfaces by
    /// rethrowing so a caller can retry — but the tombstone + local delete have already landed.
    @MainActor
    func test_delete_serverPurgeFailure_keepsTombstone_andStillRemovesLocally() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let api = SpyDeletionApi(failure: SpyDeletionApi.Boom())
        let bone = tombstone()
        let authority = RosterAuthority(store: store, tombstone: bone, deleteApi: api)
        authority.reloadFromStore()

        do {
            try await authority.delete(ada.id)
            XCTFail("a server purge transport failure should surface (rethrow) so the caller can retry")
        } catch {
            // expected
        }

        XCTAssertTrue(bone.contains(ada.id), "the tombstone is KEPT on a purge failure (it's what blocks resurrection)")
        XCTAssertTrue(store.all().isEmpty, "the local removal still landed (the local delete is recorded before the RPC)")
    }

    // MARK: - the purge reconciler (the fail-open that shipped: a failed purge was never retried)
    //
    // THE BUG, device-confirmed 2026-07-20. `delete` tombstoned the id, removed the person locally, then
    // called `delete_person` — and when that RPC failed, nothing anywhere ever called it again. No queue,
    // no reconciler, no driver; `deleteApi.deletePerson` had exactly one call site in the whole app. The
    // person vanished from My Family permanently while staying fully live on the server — embedding,
    // opt-in and key wrap intact — and the camera went on matching them by name with a strong score. A
    // relaunch did not help. The doc comment claimed the purge "will retry"; nothing implemented it.
    //
    // These tests pin the mechanism that now does, and are written so they FAIL if it is removed again.

    /// A SUCCESSFUL purge marks the entry confirmed, so the reconciler does not re-run it forever — but
    /// leaves the tombstone in place as the heal guard until the server's own roster agrees.
    @MainActor
    func test_delete_serverPurgeSuccess_marksConfirmed_soNoRetryIsOwed() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let bone = tombstone()
        let authority = RosterAuthority(store: store, tombstone: bone, deleteApi: SpyDeletionApi())
        authority.reloadFromStore()

        try await authority.delete(ada.id)

        XCTAssertEqual(bone.state(of: ada.id), .purgeConfirmed, "a landed purge is recorded as confirmed")
        XCTAssertTrue(bone.pendingPurgeIDs().isEmpty, "so nothing is owed a retry")
        XCTAssertTrue(bone.contains(ada.id), "the heal guard still holds until the server roster agrees")
        XCTAssertEqual(authority.unconfirmedPurgeCount, 0, "and the published backlog reads clean")
    }

    /// A FAILED purge leaves the id purge-unconfirmed — the state the reconciler keys on — and publishes
    /// the backlog so the failure is visible rather than an os_log line nobody reads.
    @MainActor
    func test_delete_serverPurgeFailure_leavesPurgeUnconfirmed_andPublishesTheBacklog() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let bone = tombstone()
        let authority = RosterAuthority(store: store, tombstone: bone,
                                        deleteApi: SpyDeletionApi(failure: SpyDeletionApi.Boom()))
        authority.reloadFromStore()

        _ = try? await authority.delete(ada.id)

        XCTAssertEqual(bone.state(of: ada.id), .pendingPurge,
                       "a failed purge stays OWED — this is what the reconciler picks up")
        XCTAssertEqual(authority.unconfirmedPurgeCount, 1, "the backlog is published, not silent")
        XCTAssertNotNil(authority.lastPurgeFailure, "and the reason is retained for the readout")
    }

    /// THE REGRESSION TEST for the shipped fail-open, end to end: a delete whose purge failed is driven to
    /// completion by a later reconcile pass — the exact thing that did not exist, which is why a person
    /// stayed live on the server forever. The API fails once (the original delete) then succeeds (the
    /// retry), mimicking a transport blip that clears.
    @MainActor
    func test_reconcilePendingPurges_retriesAFailedPurge_andConfirmsIt() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let bone = tombstone()
        let api = RecoveringDeletionApi(failuresBeforeSuccess: 1)
        let authority = RosterAuthority(store: store, tombstone: bone, deleteApi: api)
        authority.reloadFromStore()

        // The delete: local removal lands, the server purge does not.
        _ = try? await authority.delete(ada.id)
        XCTAssertEqual(bone.pendingPurgeIDs(), [ada.id], "precondition: the purge is owed")
        let afterDelete = await api.callCount
        XCTAssertEqual(afterDelete, 1)

        // The reconcile pass — launch / foreground / reconnect all run exactly this.
        await authority.reconcilePendingPurges()

        let calls = await api.calls
        XCTAssertEqual(calls.count, 2, "the purge RPC is CALLED AGAIN for the unconfirmed id")
        XCTAssertEqual(calls, [ada.id, ada.id], "and for the right person")
        XCTAssertEqual(bone.state(of: ada.id), .purgeConfirmed, "the retry lands and is recorded")
        XCTAssertTrue(bone.pendingPurgeIDs().isEmpty, "nothing is owed any more")
        XCTAssertEqual(authority.unconfirmedPurgeCount, 0, "and the published backlog clears")
        XCTAssertNil(authority.lastPurgeFailure, "a resolved failure does not linger as a stale alarm")
    }

    /// The retry SURVIVES A RELAUNCH. The founder's report was that restarting the app did not help; the
    /// tombstone is re-read from disk, so a fresh authority over the same file still owes — and settles —
    /// the purge. Without durable state this is the test that goes red.
    @MainActor
    func test_reconcilePendingPurges_settlesAPurgeOwedFromAPreviousLaunch() async throws {
        let tombstoneURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".tombstone.json")
        let orphaned = UUID()

        // Launch 1: the delete's purge failed and the app was killed.
        DeletionTombstone(fileURL: tombstoneURL).record(orphaned)

        // Launch 2: a brand-new authority over the same tombstone file.
        let api = RecoveringDeletionApi(failuresBeforeSuccess: 0)
        let authority = RosterAuthority(store: tempStore(),
                                        tombstone: DeletionTombstone(fileURL: tombstoneURL),
                                        deleteApi: api)
        XCTAssertEqual(authority.unconfirmedPurgeCount, 1,
                       "the backlog is seeded from DISK at init, before anything runs")

        await authority.reconcilePendingPurges()

        let calls = await api.calls
        XCTAssertEqual(calls, [orphaned], "the purge owed by the previous launch is finally run")
        XCTAssertEqual(DeletionTombstone(fileURL: tombstoneURL).state(of: orphaned), .purgeConfirmed,
                       "and the confirmation is persisted, so launch 3 does not re-run it")
    }

    /// A LEGACY tombstone file (the bare `[UUID]` array every existing install holds) is reconciled too —
    /// the field devices carrying an unretried purge right now are exactly these.
    @MainActor
    func test_reconcilePendingPurges_drivesLegacyFormatEntries() async throws {
        let tombstoneURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".tombstone.json")
        let legacy = UUID()
        try JSONEncoder().encode([legacy]).write(to: tombstoneURL)

        let api = RecoveringDeletionApi(failuresBeforeSuccess: 0)
        let authority = RosterAuthority(store: tempStore(),
                                        tombstone: DeletionTombstone(fileURL: tombstoneURL),
                                        deleteApi: api)
        await authority.reconcilePendingPurges()

        let calls = await api.calls
        XCTAssertEqual(calls, [legacy],
                       "an id from the pre-state on-disk format is purged, not assumed already done")
    }

    /// A CONFIRMED entry is never re-purged — the reconciler drives outstanding work, it does not spam the
    /// server on every foreground.
    @MainActor
    func test_reconcilePendingPurges_skipsConfirmedEntries() async throws {
        let store = tempStore()
        let ada = person("Ada")
        try store.add(ada)
        let api = RecoveringDeletionApi(failuresBeforeSuccess: 0)
        let authority = RosterAuthority(store: store, tombstone: tombstone(), deleteApi: api)
        authority.reloadFromStore()

        try await authority.delete(ada.id)          // purge succeeds → confirmed
        await authority.reconcilePendingPurges()
        await authority.reconcilePendingPurges()

        let callCount = await api.callCount
        XCTAssertEqual(callCount, 1, "only the original delete called the RPC")
    }

    /// Nothing pending → no RPC at all. The healthy resting state must be free.
    @MainActor
    func test_reconcilePendingPurges_withNothingPending_makesNoServerCall() async throws {
        let api = RecoveringDeletionApi(failuresBeforeSuccess: 0)
        let authority = RosterAuthority(store: tempStore(), tombstone: tombstone(), deleteApi: api)

        await authority.reconcilePendingPurges()

        let callCount = await api.callCount
        XCTAssertEqual(callCount, 0, "no outstanding purges → no server round-trip")
    }

    /// A retry that fails again keeps the entry owed (so the NEXT launch/foreground tries once more) and
    /// keeps the failure visible. It must never throw: every caller is a lifecycle hook where throwing
    /// would take out unrelated launch work.
    @MainActor
    func test_reconcilePendingPurges_persistentFailure_staysOwed_andStaysVisible() async throws {
        let tombstoneURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".tombstone.json")
        let stuck = UUID()
        DeletionTombstone(fileURL: tombstoneURL).record(stuck)
        let bone = DeletionTombstone(fileURL: tombstoneURL)
        let authority = RosterAuthority(store: tempStore(), tombstone: bone,
                                        deleteApi: SpyDeletionApi(failure: SpyDeletionApi.Boom()))

        await authority.reconcilePendingPurges()    // does not throw

        XCTAssertEqual(bone.pendingPurgeIDs(), [stuck], "a still-failing purge remains owed")
        XCTAssertEqual(authority.unconfirmedPurgeCount, 1, "and the backlog stays published")
        XCTAssertNotNil(authority.lastPurgeFailure, "with a reason a developer can read")
        XCTAssertTrue(bone.contains(stuck), "the heal guard holds throughout")
    }

    /// The resurrection bug, fixed: a tombstoned id that the server STILL returns (the purge hasn't
    /// confirmed yet, e.g. it failed and we relaunched) must be neither published NOR upserted by the heal.
    @MainActor
    func test_rehydrate_doesNotResurrectATombstonedPerson() async throws {
        let store = tempStore()
        let deleted = UUID()      // deliberately deleted; server purge not yet confirmed
        let kept = UUID()         // a genuine reinstall-gap person — must still heal (don't break #473)
        let names = [deleted: "Ghost", kept: "Mila"]
        let bone = tombstone()
        bone.record(deleted)

        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [deleted, kept].map(self.personRow), names: names) },
            reconstructFamilyPersons: {
                // Both are rebuildable from the server — only the tombstone should keep `deleted` out.
                [deleted: EnrolledPerson(id: deleted, name: "p", captures: [self.capture(0.5)]),
                 kept: EnrolledPerson(id: kept, name: "p", captures: [self.capture(0.6)])]
            },
            tombstone: bone,
            deleteApi: SpyDeletionApi())

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())

        XCTAssertFalse(store.all().contains { $0.id == deleted }, "a tombstoned person is NEVER written back to disk")
        XCTAssertFalse(authority.people.contains { $0.id == deleted }, "and is NEVER published")
        XCTAssertFalse(authority.serverSourcedIDs.contains(deleted), "and is not flagged server-sourced")
        XCTAssertTrue(store.all().contains { $0.id == kept }, "a NON-tombstoned reinstall-gap person still heals (#473 intact)")
        XCTAssertTrue(authority.people.contains { $0.id == kept })
    }

    /// When a SUCCESSFUL refresh (non-empty rows) NO LONGER includes a tombstoned id (the purge has been
    /// confirmed server-side), the tombstone entry is pruned — it has done its job. A still-present id is
    /// kept tombstoned. We deliberately prune ONLY against a non-empty row set: an empty/failed refresh is
    /// indistinguishable from a transport blip in the `ServerNameSourcing` contract, so pruning on empty
    /// could drop a tombstone before the purge truly landed and let the NEXT heal resurrect the person.
    @MainActor
    func test_rehydrate_prunesConfirmedTombstone_keepsAStillPresentOne() async throws {
        let store = tempStore()
        let purged = UUID()       // tombstoned AND already gone from the server (purge confirmed)
        let stillThere = UUID()   // tombstoned but the server STILL returns it (purge not yet confirmed)
        let other = UUID()        // an unrelated server person, so the row set is non-empty (a real refresh)
        let bone = tombstone()
        bone.record(purged)
        bone.record(stillThere)

        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [stillThere, other].map(self.personRow),
                                           names: [stillThere: "Kept", other: "Other"]) },
            reconstructFamilyPersons: { [:] },
            tombstone: bone,
            deleteApi: SpyDeletionApi())

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())

        XCTAssertFalse(bone.contains(purged), "a tombstone the server no longer returns is pruned (purge confirmed)")
        XCTAssertTrue(bone.contains(stillThere), "a tombstone the server STILL returns is kept (purge not yet confirmed)")
    }

    @MainActor
    func test_rehydrate_respectsUnreadableRoster_neverClobbersAPreservedRoster() async throws {
        // A present-but-undecryptable roster: write bytes that are neither the sealed shape nor a known
        // legacy shape under one key, then open the store under a DIFFERENT key so load() preserves it
        // aside and sets `hasUnreadableRoster`.
        let url = tempURL()
        try Data("not a roster".utf8).write(to: url)
        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster, "precondition: the roster is present-but-unreadable")

        var refreshed = false
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(UUID())], names: [:],
                                           onRefresh: { refreshed = true }) },
            reconstructFamilyPersons: {
                [UUID(): EnrolledPerson(id: UUID(), name: "x", captures: [self.capture(0.5)])]
            })

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())
        XCTAssertFalse(refreshed, "a preserved (unreadable) roster is never healed-over — no server round-trip")
        XCTAssertTrue(store.all().isEmpty, "nothing is written into a preserved roster's empty in-memory list")
    }
}

// MARK: - test doubles

/// A deterministic `ServerNameSourcing`: returns primed `MyPersonRow`s + names, and counts refreshes so
/// the idempotency test can assert "exactly one server round-trip". `onRefresh` lets a test observe the call.
private final class FakeServerNames: ServerNameSourcing {
    private let rows: [MyPersonRow]
    private let names: [UUID: String]
    private let onRefresh: () -> Void
    init(rows: [MyPersonRow], names: [UUID: String], onRefresh: @escaping () -> Void = {}) {
        self.rows = rows
        self.names = names
        self.onRefresh = onRefresh
    }
    func refresh() async { onRefresh() }
    func ownedPersons() -> [MyPersonRow] { rows }
    func nameByID() -> [UUID: String] { names }
}

/// A spy `PersonDeletionApi`: records the ids it was asked to purge, and can be primed to fail (a
/// transport blip) so the fail-soft-but-keep-the-tombstone contract is testable without a live server.
/// The recorder is an `actor` so the recording is concurrency-safe without `NSLock` in an async context
/// (the Swift-6-mode lock-in-async warning), while the spy itself stays a simple value the tests inject.
private final class SpyDeletionApi: PersonDeletionApi, @unchecked Sendable {
    struct Boom: Error {}
    private actor Recorder {
        private(set) var ids: [UUID] = []
        func append(_ id: UUID) { ids.append(id) }
    }
    private let recorder = Recorder()
    private let failure: Error?
    init(failure: Error? = nil) { self.failure = failure }
    func deletePerson(personID: UUID) async throws {
        await recorder.append(personID)
        if let failure { throw failure }
    }
    /// The recorded ids. Awaited from the `@MainActor` tests after the delete completes.
    var deleted: [UUID] { get async { await recorder.ids } }
}

/// A `PersonDeletionApi` that fails its first N calls and succeeds thereafter — the shape of a transport
/// blip that clears, which is exactly the case the purge reconciler exists for. Records every id it was
/// asked to purge IN ORDER, so a test can assert the RPC was genuinely CALLED AGAIN rather than merely
/// that some state flipped. (Separate from `SpyDeletionApi`, whose failure is constant for the life of the
/// spy and so can never model a recovery.)
private final class RecoveringDeletionApi: PersonDeletionApi, @unchecked Sendable {
    struct Boom: Error {}
    private actor Recorder {
        private(set) var calls: [UUID] = []
        private var remainingFailures: Int
        init(remainingFailures: Int) { self.remainingFailures = remainingFailures }
        /// Record the call and report whether it should fail (consuming one primed failure if so).
        func record(_ id: UUID) -> Bool {
            calls.append(id)
            guard remainingFailures > 0 else { return false }
            remainingFailures -= 1
            return true
        }
    }
    private let recorder: Recorder
    init(failuresBeforeSuccess: Int) {
        recorder = Recorder(remainingFailures: failuresBeforeSuccess)
    }
    func deletePerson(personID: UUID) async throws {
        if await recorder.record(personID) { throw Boom() }
    }
    /// Every id the RPC was called with, in order — including repeats, which is the point.
    var calls: [UUID] { get async { await recorder.calls } }
    var callCount: Int { get async { await recorder.calls.count } }
}

/// A tiny thread-safe counter so the idempotency test can count refreshes across `async` calls without a
/// data-race warning.
private final class RefreshCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
