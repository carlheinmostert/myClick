import XCTest
@testable import MyClick

/// Programmable hub-bundle API — adds an optional delay so `isSyncing` can be observed mid-flight.
private final class SlowHubBundleApi: ClicksReadApi, PremisesListing, ActionableCountsApi, ClicksHubRevisionApi, @unchecked Sendable {
    var delayNanoseconds: UInt64 = 50_000_000
    var revision: ClicksHubRevisionRow = ClicksHubRevisionRow(revision: "test-rev", changedAt: Date())
    private(set) var listMyClicksCount = 0
    private(set) var revisionFetchCount = 0

    func listMyClicks() async throws -> [MyClickRow] {
        listMyClicksCount += 1
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return [MyClickRow(clickID: UUID(),
                           nameCiphertextBase64: nil,
                           nameNeedsBackfill: false,
                           category: .family,
                           canCapture: false,
                           isAdmin: true,
                           state: .active,
                           memberCount: 1)]
    }

    func listMyPremises() async throws -> [PremisesRow] {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return []
    }

    func myActionableCounts() async throws -> [ActionableCountRow] {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return []
    }

    func getMyClicksHubRevision() async throws -> ClicksHubRevisionRow {
        revisionFetchCount += 1
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return revision
    }
}

extension SlowHubBundleApi: KeyDistributionApi {
    func storeEmbedding(personID: UUID, templateIndex: Int, ciphertextBase64: String, modelVersion: String) async throws -> UUID {
        UUID()
    }

    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int { 0 }

    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID {
        UUID()
    }

    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int, memberWraps: [MemberWrap],
                        rewrappedContentKeys: [RewrappedContentKey], nameReseals: GroupNameReseals,
                        removedAccountID: UUID?) async throws -> UUID {
        UUID()
    }

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow] { [] }

    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] { [] }

    func fetchAccountPubkey(accountID: UUID) async throws -> String? { nil }

    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: String) async throws {}

    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapRow] { [] }

    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow] { [] }

    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? { nil }

    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { [] }
}

@MainActor
final class ClicksHubSyncCoordinatorTests: XCTestCase {
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        for key in cryptoKeys { key.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    private func isolatedSnapshotStore(accountID: UUID) -> ClicksHubSnapshotStore {
        let key = RosterCryptoKey(account: "test.hub.sync." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(key)
        return ClicksHubSnapshotStore(cryptoKey: key)
    }

    private func coordinator(api: SlowHubBundleApi, accountID: UUID) -> ClicksHubSyncCoordinator {
        ClicksHubSyncCoordinator(api: api,
                                 snapshotStore: isolatedSnapshotStore(accountID: accountID),
                                 accountIDs: FakeAccountIDs(id: accountID),
                                 nameCache: ClickNameCache(),
                                 fetchDistributeConsent: { _ in [:] })
    }

    func test_sync_setsIsSyncingDuringFlight() async {
        let accountID = UUID()
        let api = SlowHubBundleApi()
        let coordinator = coordinator(api: api, accountID: accountID)

        XCTAssertFalse(coordinator.isSyncing)

        let syncTask = Task { await coordinator.sync(accountID: accountID) }
        try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertTrue(coordinator.isSyncing)

        await syncTask.value
        XCTAssertFalse(coordinator.isSyncing)
    }

    func test_sync_ignoresDuplicateWhileInFlight() async {
        let accountID = UUID()
        let api = SlowHubBundleApi()
        let coordinator = coordinator(api: api, accountID: accountID)

        async let first: Void = coordinator.sync(accountID: accountID)
        async let second: Void = coordinator.sync(accountID: accountID)
        _ = await (first, second)

        XCTAssertEqual(api.listMyClicksCount, 1)
        XCTAssertFalse(coordinator.isSyncing)
    }

    func test_sync_skipsFullFetchWhenRevisionUnchanged() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let row = MyClickRow(clickID: clickID,
                             nameCiphertextBase64: nil,
                             nameNeedsBackfill: false,
                             category: .peer,
                             canCapture: true,
                             isAdmin: true,
                             state: .active,
                             memberCount: 2)
        let existing = ClicksHubSnapshot(
            accountID: accountID,
            fetchedAt: Date().addingTimeInterval(-3600),
            serverRevision: "stable-rev",
            clicks: [row],
            resolvedClickNames: [clickID: "Test"],
            premises: [],
            actionableCounts: [:],
            perClickCapture: [:])
        let key = RosterCryptoKey(account: "test.hub.sync.rev." + UUID().uuidString, forceBareKey: true)
        defer { key.deleteStoredKey() }
        let snapshotStore = ClicksHubSnapshotStore(cryptoKey: key)
        try snapshotStore.save(existing)

        let api = SlowHubBundleApi()
        api.revision = ClicksHubRevisionRow(revision: "stable-rev", changedAt: Date())
        let coordinator = ClicksHubSyncCoordinator(
            api: api,
            snapshotStore: snapshotStore,
            accountIDs: FakeAccountIDs(id: accountID),
            nameCache: ClickNameCache(),
            fetchDistributeConsent: { _ in [:] })

        await coordinator.sync(accountID: accountID)

        XCTAssertEqual(api.revisionFetchCount, 1)
        XCTAssertEqual(api.listMyClicksCount, 0)
        XCTAssertFalse(coordinator.isStale)
        let reloaded = snapshotStore.load(accountID: accountID)
        XCTAssertEqual(reloaded?.serverRevision, "stable-rev")
        XCTAssertTrue(reloaded?.isFresh ?? false)
    }
}
