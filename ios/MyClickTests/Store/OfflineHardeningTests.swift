import XCTest
import CoreGraphics
@testable import MyClick

/// OFFLINE HARDENING (2026-07-08): the cold-launch-offline scenarios for the two objects that now ride
/// the encrypted hub snapshot — the per-Click distribute/consent maps and the cloud-person identity
/// metadata. The scenarios pin the brief's five contracts:
///
///   (a) a snapshot-hydrated consent map resolves lens verdicts correctly offline (member kept,
///       non-member obscured) and the chip coverage count agrees with the same hydrated data;
///   (b) a snapshot beyond the 24h tolerance hydrates NOTHING — the Click reads not-loaded
///       (fail-closed obscure) and staleness surfaces through the hub's existing `isStale` signal;
///   (c) a failed refresh never clobbers the persisted copy (57be119e extended to disk);
///   (d) a cloud person identified in a prior online session is confirmed offline (published id +
///       name, FaceIdentityHydration heals their id-less faces), unknown persons stay obscured, and
///       NOTHING biometric is persisted (roster.json untouched);
///   (e) an old-format snapshot without the new fields loads cleanly (backwards compat, schema v1).
@MainActor
final class OfflineHardeningTests: XCTestCase {
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        cryptoKeys.forEach { $0.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    // MARK: - Isolated fixtures

    private func isolatedSnapshotStore() -> ClicksHubSnapshotStore {
        let key = RosterCryptoKey(account: "test.offline." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(key)
        return ClicksHubSnapshotStore(cryptoKey: key)
    }

    private func clickRow(_ clickID: UUID, canCapture: Bool = true) -> MyClickRow {
        MyClickRow(clickID: clickID,
                   nameCiphertextBase64: nil,
                   nameNeedsBackfill: false,
                   category: .peer,
                   canCapture: canCapture,
                   isAdmin: false,
                   state: .active,
                   memberCount: 3)
    }

    private func snapshot(accountID: UUID,
                          clicks: [MyClickRow] = [],
                          fetchedAt: Date = Date(),
                          personNames: [UUID: String] = [:],
                          distributeConsent: [UUID: CachedDistributeConsent]? = nil) -> ClicksHubSnapshot {
        ClicksHubSnapshot(accountID: accountID,
                          fetchedAt: fetchedAt,
                          serverRevision: "rev-1",
                          clicks: clicks,
                          resolvedClickNames: [:],
                          premises: [],
                          actionableCounts: [:],
                          perClickCapture: [:],
                          personNames: personNames,
                          distributeConsent: distributeConsent)
    }

    private func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.offline.armed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    private func model(streamingClickIDs: [UUID],
                       distributeByClick: @escaping (UUID) async -> [UUID: Bool]?) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: OfflineHardeningTestRelay(),
            clickName: { _ in "Click" },
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            distributeByClick: distributeByClick,
            armedStore: isolatedArmedStore())
    }

    private func face(name: String, personID: UUID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: name, personID: personID)
    }

    // MARK: - Snapshot tolerance semantics (the shared 24h bar)

    func test_snapshot_consentEntryWithinTolerance_isUsable() {
        let clickID = UUID()
        let member = UUID()
        let entry = CachedDistributeConsent(fetchedAt: Date().addingTimeInterval(-3600),
                                            map: [member: true])
        let snap = snapshot(accountID: UUID(), distributeConsent: [clickID: entry])
        XCTAssertEqual(snap.usableDistributeConsent(for: clickID), [member: true])
        XCTAssertEqual(snap.usableDistributeConsentMaps()[clickID], [member: true])
    }

    func test_snapshot_consentEntryBeyondTolerance_isWithheld() {
        let clickID = UUID()
        let entry = CachedDistributeConsent(
            fetchedAt: Date().addingTimeInterval(-(ClicksHubSnapshot.toleranceInterval + 60)),
            map: [UUID(): true])
        let snap = snapshot(accountID: UUID(), distributeConsent: [clickID: entry])
        XCTAssertNil(snap.usableDistributeConsent(for: clickID),
                     "an expired consent copy is never usable — fail-closed")
        XCTAssertTrue(snap.usableDistributeConsentMaps().isEmpty)
    }

    // MARK: - (e) Backwards compatibility: old-format snapshots load cleanly

    func test_oldFormatSnapshot_withoutNewField_decodesAndRoundTripsCleanly() throws {
        let accountID = UUID()
        // A snapshot built without the new field encodes to the OLD JSON shape (the optional is omitted).
        let old = snapshot(accountID: accountID, clicks: [clickRow(UUID())])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        // Belt-and-braces: assert the key really is absent, then decode the old shape.
        XCTAssertNil(json["distributeConsent"])
        json.removeValue(forKey: "distributeConsent")
        let decoded = try JSONDecoder().decode(
            ClicksHubSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.distributeConsent)
        XCTAssertTrue(decoded.usableDistributeConsentMaps().isEmpty, "nothing hydrates — fail-closed")

        // And the encrypted store round-trips it (the real cold-launch read path).
        let store = isolatedSnapshotStore()
        try store.save(old)
        XCTAssertEqual(store.load(accountID: accountID)?.clicks, old.clicks)
    }

    // MARK: - Write-through + offline fallback (DistributeConsentSnapshot)

    func test_consentWriteThrough_recordsIntoSnapshot_andServesWithinTolerance() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let member = UUID()
        let store = isolatedSnapshotStore()
        try store.save(snapshot(accountID: accountID, clicks: [clickRow(clickID)]))

        let consent = DistributeConsentSnapshot(store: store, accountIDs: FakeAccountIDs(id: accountID))
        await consent.recordSuccessfulRead(clickID: clickID, map: [member: true])

        let served = await consent.usableMap(clickID: clickID)
        XCTAssertEqual(served, [member: true])
        let maps = await consent.usableMaps()
        XCTAssertEqual(maps[clickID], [member: true])
        // And the persisted bundle itself carries it (survives relaunch).
        XCTAssertEqual(store.load(accountID: accountID)?.usableDistributeConsent(for: clickID),
                       [member: true])
    }

    func test_consentWriteThrough_noSnapshot_isSafeNoOp() async {
        let store = isolatedSnapshotStore()
        let accountID = UUID()
        let consent = DistributeConsentSnapshot(store: store, accountIDs: FakeAccountIDs(id: accountID))
        await consent.recordSuccessfulRead(clickID: UUID(), map: [UUID(): true])
        let map = await consent.usableMap(clickID: UUID())
        XCTAssertNil(map)
        XCTAssertNil(store.load(accountID: accountID), "a write-through never mints a bundle")
    }

    // MARK: - (a) Cold offline launch: hydrated consent map => correct lens verdicts + agreeing chip

    func test_hydratedConsentMap_lensVerdictsCorrectOffline_memberKept_nonMemberObscured() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let memberID = UUID()
        let nonMemberID = UUID()
        let store = isolatedSnapshotStore()
        try store.save(snapshot(
            accountID: accountID,
            clicks: [clickRow(clickID)],
            distributeConsent: [clickID: CachedDistributeConsent(fetchedAt: Date().addingTimeInterval(-600),
                                                                 map: [memberID: true])]))

        // OFFLINE: every live read fails (nil). The model is hydrated from the snapshot instead —
        // exactly what PublishModelHolder.configure does via context.snapshotDistribute().
        let m = model(streamingClickIDs: [clickID], distributeByClick: { _ in nil })
        let consent = DistributeConsentSnapshot(store: store, accountIDs: FakeAccountIDs(id: accountID))
        m.seedDistributeCache(await consent.usableMaps())

        guard case .loaded(let map) = m.distributeLoadState(for: clickID) else {
            return XCTFail("snapshot-hydrated map must read LOADED (usable), got \(m.distributeLoadState(for: clickID))")
        }
        XCTAssertEqual(map, [memberID: true])

        // The lens verdicts read the SAME map the view hands the engine (model.distributeCache[dest]).
        let faces = [face(name: "Mila", personID: memberID),
                     face(name: "Stranger kid", personID: nonMemberID)]
        let verdicts = DestinationRender.verdicts(faces: faces,
                                                  distributeByPerson: m.distributeCache[clickID] ?? [:])
        XCTAssertEqual(verdicts[0].decision, .keep, "consented member stays clear offline")
        XCTAssertEqual(verdicts[1].decision, .obscure, "non-member re-blurs offline")
        XCTAssertEqual(verdicts[1].reason, .absentFromMap)

        // The Click-chip coverage count (the health indicator) agrees with the hydrated data.
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [],
                                    faces: faces)
        XCTAssertEqual(m.coverage(of: frame, in: clickID), 1)
    }

    // MARK: - (b) Beyond tolerance: notLoaded fail-closed + staleness surfaced the hub's way

    func test_snapshotBeyondTolerance_hydratesNothing_failClosed_andHubIsStale() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let memberID = UUID()
        let store = isolatedSnapshotStore()
        let expired = Date().addingTimeInterval(-(ClicksHubSnapshot.toleranceInterval + 3600))
        try store.save(snapshot(
            accountID: accountID,
            clicks: [clickRow(clickID)],
            fetchedAt: expired,
            distributeConsent: [clickID: CachedDistributeConsent(fetchedAt: expired,
                                                                 map: [memberID: true])]))

        let consent = DistributeConsentSnapshot(store: store, accountIDs: FakeAccountIDs(id: accountID))
        let m = model(streamingClickIDs: [clickID], distributeByClick: { _ in nil })
        m.seedDistributeCache(await consent.usableMaps())

        XCTAssertEqual(m.distributeLoadState(for: clickID), .notLoaded,
                       "an expired consent copy hydrates nothing — fail-closed")
        let faces = [face(name: "Mila", personID: memberID)]
        let verdicts = DestinationRender.verdicts(faces: faces,
                                                  distributeByPerson: m.distributeCache[clickID] ?? [:])
        XCTAssertEqual(verdicts[0].decision, .obscure, "even a true member obscures beyond tolerance")
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [],
                                    faces: faces)
        XCTAssertEqual(m.coverage(of: frame, in: clickID), 0, "the chip agrees: zero coverage")

        // Staleness surfaces through the hub's EXISTING pattern: hydrating an expired snapshot flips
        // the coordinator's isStale, which drives the hub footer's stale caption — no new chrome.
        let coordinator = ClicksHubSyncCoordinator(api: OfflineHardeningHubApi(clicks: [], revision: "x"),
                                                   snapshotStore: store,
                                                   accountIDs: FakeAccountIDs(id: accountID),
                                                   nameCache: ClickNameCache(),
                                                   fetchDistributeConsent: { _ in [:] })
        coordinator.hydrateFromDisk(accountID: accountID)
        XCTAssertTrue(coordinator.isStale, "the snapshot-driven stale signal is the staleness surface")
    }

    // MARK: - (c) A failed refresh never clobbers the persisted copy

    func test_failedConsentFetchDuringSync_keepsPersistedEntry() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let member = UUID()
        let store = isolatedSnapshotStore()
        let goodStamp = Date().addingTimeInterval(-1800)
        try store.save(snapshot(
            accountID: accountID,
            clicks: [clickRow(clickID)],
            personNames: [member: "Mila"],
            distributeConsent: [clickID: CachedDistributeConsent(fetchedAt: goodStamp,
                                                                 map: [member: true])]))

        struct Boom: Error {}
        let api = OfflineHardeningHubApi(clicks: [clickRow(clickID)], revision: "rev-2")
        let coordinator = ClicksHubSyncCoordinator(api: api,
                                                   storagePort: EmptyStoragePort(),
                                                   snapshotStore: store,
                                                   accountIDs: FakeAccountIDs(id: accountID),
                                                   nameCache: ClickNameCache(),
                                                   decryptName: { _ in nil },
                                                   backfillName: { _ in nil },
                                                   fetchDistributeConsent: { _ in throw Boom() })
        await coordinator.sync(accountID: accountID)

        let reloaded = store.load(accountID: accountID)
        XCTAssertEqual(reloaded?.serverRevision, "rev-2", "the full fetch itself landed")
        let entry = reloaded?.distributeConsent?[clickID]
        XCTAssertEqual(entry?.map, [member: true], "the failed consent fetch never clobbers the map")
        XCTAssertEqual(entry?.fetchedAt.timeIntervalSince1970 ?? 0,
                       goodStamp.timeIntervalSince1970, accuracy: 1,
                       "the entry's stamp is untouched (it was not refreshed)")
        XCTAssertEqual(reloaded?.personNames, [member: "Mila"],
                       "identity metadata is carried across a full re-fetch, never blanked")
    }

    func test_successfulConsentFetchDuringSync_refreshesPersistedEntry() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let member = UUID()
        let newMember = UUID()
        let store = isolatedSnapshotStore()
        try store.save(snapshot(
            accountID: accountID,
            clicks: [clickRow(clickID)],
            distributeConsent: [clickID: CachedDistributeConsent(fetchedAt: Date().addingTimeInterval(-9000),
                                                                 map: [member: true])]))

        let api = OfflineHardeningHubApi(clicks: [clickRow(clickID)], revision: "rev-3")
        let coordinator = ClicksHubSyncCoordinator(api: api,
                                                   storagePort: EmptyStoragePort(),
                                                   snapshotStore: store,
                                                   accountIDs: FakeAccountIDs(id: accountID),
                                                   nameCache: ClickNameCache(),
                                                   decryptName: { _ in nil },
                                                   backfillName: { _ in nil },
                                                   fetchDistributeConsent: { _ in [newMember: true, member: false] })
        await coordinator.sync(accountID: accountID)

        let entry = store.load(accountID: accountID)?.distributeConsent?[clickID]
        XCTAssertEqual(entry?.map, [newMember: true, member: false],
                       "a successful fetch replaces the entry (the only thing that may)")
    }

    func test_failedLiveRefresh_keepsSeededMap_marksStale_neverClobbers() async {
        // The in-memory half of (c): a seeded (snapshot-hydrated) map survives a failed live refresh
        // exactly like any other last-known-good map (57be119e) — kept, marked stale, still deciding.
        let clickID = UUID()
        let member = UUID()
        let m = model(streamingClickIDs: [clickID], distributeByClick: { _ in nil })
        m.seedDistributeCache([clickID: [member: true]])

        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [],
                                    faces: [face(name: "Mila", personID: member)])
        m.setCurrentFrame(frame)   // triggers the refresh sweep; the read fails (offline)
        var attempts = 0
        while !m.distributeStaleClicks.contains(clickID), attempts < 400 {
            await Task.yield(); attempts += 1
        }
        XCTAssertEqual(m.distributeCache[clickID], [member: true], "failure never clobbers the seeded map")
        guard case .stale(let kept) = m.distributeLoadState(for: clickID) else {
            return XCTFail("expected .stale after the failed refresh, got \(m.distributeLoadState(for: clickID))")
        }
        XCTAssertEqual(kept, [member: true])
        XCTAssertEqual(m.coverage(of: frame, in: clickID), 1, "the kept map still decides (over-blur-safe)")
    }

    // MARK: - (d) Cloud person identified in a prior session => confirmed offline

    func test_rehydrate_writesIdentityMetadataThroughToSnapshot() async throws {
        let accountID = UUID()
        let cloudPerson = UUID()
        let snapshotStore = isolatedSnapshotStore()
        try snapshotStore.save(snapshot(accountID: accountID, clicks: [clickRow(UUID())]))

        let store = RosterStore(fileURL: FileManager.default.temporaryDirectory
                                    .appendingPathComponent(UUID().uuidString + ".json"),
                                cryptoKey: isolatedRosterKey())
        let authority = RosterAuthority(
            store: store,
            serverNames: { OfflineFakeServerNames(rows: [self.personRow(cloudPerson)],
                                                  names: [cloudPerson: "Mila"]) },
            reconstructFamilyPersons: { [:] },
            tombstone: isolatedTombstone(),
            deleteApi: OfflineSpyDeletionApi(),
            snapshotStore: snapshotStore)
        await authority.rehydrateFromServerIfNeeded(accountID: accountID)

        XCTAssertEqual(snapshotStore.load(accountID: accountID)?.personNames, [cloudPerson: "Mila"],
                       "the heal writes the id+name metadata through to the snapshot")
        XCTAssertTrue(store.all().isEmpty, "no biometric persisted: a cloud-only row never lands in roster.json")
    }

    func test_cloudPersonConfirmedOffline_fromSnapshot_unknownStaysObscured() throws {
        let accountID = UUID()
        let cloudPerson = UUID()
        let tombstoned = UUID()
        let clickID = UUID()
        let snapshotStore = isolatedSnapshotStore()
        try snapshotStore.save(snapshot(
            accountID: accountID,
            clicks: [clickRow(clickID)],
            personNames: [cloudPerson: "Mila", tombstoned: "Deleted kid"],
            distributeConsent: [clickID: CachedDistributeConsent(map: [cloudPerson: true])]))

        let store = RosterStore(fileURL: FileManager.default.temporaryDirectory
                                    .appendingPathComponent(UUID().uuidString + ".json"),
                                cryptoKey: isolatedRosterKey())
        let tomb = isolatedTombstone()
        tomb.record(tombstoned)
        let authority = RosterAuthority(store: store,
                                        serverNames: { OfflineFakeServerNames(rows: [], names: [:]) },
                                        reconstructFamilyPersons: { [:] },
                                        tombstone: tomb,
                                        deleteApi: OfflineSpyDeletionApi(),
                                        snapshotStore: snapshotStore)

        // COLD OFFLINE LAUNCH: the server heal cannot run; the snapshot hydration publishes identity.
        authority.hydrateCloudPersonsFromSnapshot(accountID: accountID)

        XCTAssertEqual(authority.people.map(\.name), ["Mila"], "cloud person published by name offline")
        XCTAssertEqual(authority.people.first?.id, cloudPerson)
        XCTAssertTrue(authority.cloudOnlyIDs.contains(cloudPerson))
        XCTAssertFalse(authority.people.contains { $0.id == tombstoned },
                       "a deliberately-deleted person stays deleted offline")
        XCTAssertTrue(store.all().isEmpty, "published only — roster.json untouched (no biometric persisted)")

        // The verdict path: an id-less legacy face of the cloud person HEALS (name → id) from the
        // published roster, and the hydrated consent map then keeps them clear; an unknown face never
        // gains an id and stays obscured.
        let roster = authority.people.map { (id: $0.id, name: $0.name) }
        let faces = [face(name: "Mila", personID: nil),
                     face(name: "Unknown kid", personID: nil)]
        let healed = FaceIdentityHydration.hydrated(faces, roster: roster)
        XCTAssertTrue(healed.changed)
        XCTAssertEqual(healed.faces[0].personID, cloudPerson, "cloud person's identity confirmed offline")
        XCTAssertNil(healed.faces[1].personID, "an unknown name heals nothing — fail-closed")

        let snap = snapshotStore.load(accountID: accountID)!
        let verdicts = DestinationRender.verdicts(faces: healed.faces,
                                                  distributeByPerson: snap.usableDistributeConsent(for: clickID) ?? [:])
        XCTAssertEqual(verdicts[0].decision, .keep, "kept in their Click offline")
        XCTAssertEqual(verdicts[1].decision, .obscure, "unknown person still obscured")
    }

    func test_hydrateCloudPersons_noOpsAfterOnlineHeal_andWithoutSnapshot() async throws {
        let accountID = UUID()
        let cloudPerson = UUID()
        let snapshotStore = isolatedSnapshotStore()
        try snapshotStore.save(snapshot(accountID: accountID,
                                        personNames: [cloudPerson: "Mila"]))
        let store = RosterStore(fileURL: FileManager.default.temporaryDirectory
                                    .appendingPathComponent(UUID().uuidString + ".json"),
                                cryptoKey: isolatedRosterKey())
        let authority = RosterAuthority(
            store: store,
            serverNames: { OfflineFakeServerNames(rows: [self.personRow(cloudPerson)],
                                                  names: [cloudPerson: "Mila (server)"]) },
            reconstructFamilyPersons: { [:] },
            tombstone: isolatedTombstone(),
            deleteApi: OfflineSpyDeletionApi(),
            snapshotStore: snapshotStore)

        // Online heal ran → the snapshot hydration must not overwrite the server truth.
        await authority.rehydrateFromServerIfNeeded(accountID: accountID)
        XCTAssertEqual(authority.people.map(\.name), ["Mila (server)"])
        authority.hydrateCloudPersonsFromSnapshot(accountID: accountID)
        XCTAssertEqual(authority.people.map(\.name), ["Mila (server)"],
                       "the offline hydration is a no-op once the online heal has run")

        // And with no snapshot at all: nothing published, nothing crashes.
        let bare = RosterAuthority(store: store,
                                   serverNames: { OfflineFakeServerNames(rows: [], names: [:]) },
                                   reconstructFamilyPersons: { [:] },
                                   tombstone: isolatedTombstone(),
                                   deleteApi: OfflineSpyDeletionApi(),
                                   snapshotStore: isolatedSnapshotStore())
        bare.hydrateCloudPersonsFromSnapshot(accountID: UUID())
        XCTAssertTrue(bare.people.isEmpty)
    }

    // MARK: - Fixture helpers (roster side)

    private func isolatedRosterKey() -> RosterCryptoKey {
        let k = RosterCryptoKey(account: "test.offline.roster." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(k)
        return k
    }

    private func isolatedTombstone() -> DeletionTombstone {
        DeletionTombstone(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".tombstone.json"))
    }

    private func personRow(_ id: UUID) -> MyPersonRow {
        MyPersonRow(personID: id, displayNameCiphertextBase64: nil, isSelf: false,
                    ageBandCiphertextBase64: nil, ageBandLegacy: nil,
                    nameNeedsBackfill: true, ageBandNeedsBackfill: true)
    }
}

// MARK: - Test doubles

/// A deterministic `ServerNameSourcing` (mirrors RosterAuthorityTests' FakeServerNames, which is private
/// to that file).
private final class OfflineFakeServerNames: ServerNameSourcing, @unchecked Sendable {
    private let rows: [MyPersonRow]
    private let names: [UUID: String]
    init(rows: [MyPersonRow], names: [UUID: String]) {
        self.rows = rows
        self.names = names
    }
    func refresh() async {}
    func ownedPersons() -> [MyPersonRow] { rows }
    func nameByID() -> [UUID: String] { names }
}

private final class OfflineSpyDeletionApi: PersonDeletionApi {
    func deletePerson(personID: UUID) async throws {}
}

/// The 5-protocol hub-bundle API fake for the sync tests (the file-private `SlowHubBundleApi` in
/// `ClicksHubSyncCoordinatorTests` is not visible here).
private final class OfflineHardeningHubApi: ClicksReadApi, PremisesListing, ActionableCountsApi,
    ClicksHubRevisionApi, @unchecked Sendable {
    private let clicks: [MyClickRow]
    private let revision: String
    init(clicks: [MyClickRow], revision: String) {
        self.clicks = clicks
        self.revision = revision
    }
    func listMyClicks() async throws -> [MyClickRow] { clicks }
    func listMyPremises() async throws -> [PremisesRow] { [] }
    func myActionableCounts() async throws -> [ActionableCountRow] { [] }
    func getMyClicksHubRevision() async throws -> ClicksHubRevisionRow {
        ClicksHubRevisionRow(revision: revision, changedAt: Date())
    }
}

extension OfflineHardeningHubApi: KeyDistributionApi {
    func storeEmbedding(personID: UUID, templateIndex: Int, ciphertextBase64: String,
                        modelVersion: String) async throws -> UUID { UUID() }
    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int { 0 }
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID {
        UUID()
    }
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int, memberWraps: [MemberWrap],
                        rewrappedContentKeys: [RewrappedContentKey], nameReseals: GroupNameReseals,
                        removedAccountID: UUID?) async throws -> UUID { UUID() }
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow] { [] }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] { [] }
    func fetchAccountPubkey(accountID: UUID) async throws -> String? { nil }
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: String) async throws {}
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapRow] { [] }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow] { [] }
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? { nil }
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { [] }
}

/// An inert `StoragePort` so the coordinator's per-Click capture-cache fetch runs without a live
/// backend (mirrors `ThrowingPutVaultWrapPort`'s stubs, minus the throw).
private final class EmptyStoragePort: StoragePort {
    func storeOwnedTemplate(personID: UUID, templateIndex: Int, embeddingCiphertext: Data,
                            wrappedContentKey: Data, modelVersion: String) async throws {}
    func storeOwnedTemplateSet(personID: UUID, templateCiphertexts: [Data], wrappedContentKey: Data,
                               modelVersion: String) async throws {}
    func restoreOwnedTemplateCiphertexts(personID: UUID, templateCiphertexts: [Data],
                                         modelVersion: String) async throws {}
    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? { nil }
    func storeGroupContentKeyWrap(personID: UUID, groupKeyVersionID: UUID,
                                  wrappedContentKey: Data) async throws {}
    func storeContentKeyWraps(personID: UUID, wraps: [ContentKeyWrapEntry]) async throws {}
    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int,
                            memberWraps: [GroupKeyMemberWrap]) async throws -> UUID { UUID() }
    @discardableResult
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int,
                        memberWraps: [GroupKeyMemberWrap],
                        rewrappedContentKeys: [GroupRewrappedContentKey],
                        nameReseals: GroupNameReSeals,
                        removedAccountID: UUID?) async throws -> UUID { UUID() }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] { [] }
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws {}
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] { [] }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] { [] }
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] { [] }
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? { nil }
    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID] { [] }
}

/// Inert relay for the publish-model fixtures (mirrors the file-private `DistributeCacheTestRelay`).
private final class OfflineHardeningTestRelay: StreamRelayApiClient {
    func listAllStreams(side: StreamSide) async throws -> [StreamEntry] { [] }
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
    }
    func subscribedClicks() async throws -> [StreamClick] { [] }
    func lightTableCaptures() async throws -> [StreamCapture] { [] }
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        throw StreamRelayError.malformedResponse
    }
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        throw StreamRelayError.malformedResponse
    }
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture,
                             expectedVersion: Int) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws {
        throw StreamRelayError.malformedResponse
    }
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws {
        throw StreamRelayError.malformedResponse
    }
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws {
        throw StreamRelayError.malformedResponse
    }
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        throw StreamRelayError.malformedResponse
    }
}
