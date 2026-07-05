import XCTest
@testable import MyClick

/// Programmable hub-bundle API — adds an optional delay so `isSyncing` can be observed mid-flight.
private final class SlowHubBundleApi: ClicksReadApi, PremisesListing, ActionableCountsApi, @unchecked Sendable {
    var delayNanoseconds: UInt64 = 50_000_000
    private(set) var listMyClicksCount = 0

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
                                 nameCache: ClickNameCache())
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
}
