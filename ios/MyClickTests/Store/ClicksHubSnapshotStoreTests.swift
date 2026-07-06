import XCTest
@testable import MyClick

final class ClicksHubSnapshotStoreTests: XCTestCase {
    private var cryptoKeys: [RosterCryptoKey] = []
    private var tempDirs: [URL] = []

    override func tearDown() {
        for key in cryptoKeys { key.deleteStoredKey() }
        cryptoKeys.removeAll()
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func isolatedStore(accountID: UUID) -> ClicksHubSnapshotStore {
        let key = RosterCryptoKey(account: "test.hub." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(key)
        return ClicksHubSnapshotStore(cryptoKey: key)
    }

    private func sampleSnapshot(accountID: UUID) -> ClicksHubSnapshot {
        let clickID = UUID()
        let row = MyClickRow(clickID: clickID,
                               nameCiphertextBase64: nil,
                               nameNeedsBackfill: false,
                               category: .family,
                               canCapture: true,
                               isAdmin: true,
                               state: .active,
                               memberCount: 1)
        return ClicksHubSnapshot(
            accountID: accountID,
            serverRevision: "test-rev",
            clicks: [row],
            resolvedClickNames: [clickID: "My Family"],
            premises: [],
            actionableCounts: [:],
            perClickCapture: [:])
    }

    func test_saveAndLoad_roundTripsSnapshot() throws {
        let accountID = UUID()
        let store = isolatedStore(accountID: accountID)
        let snapshot = sampleSnapshot(accountID: accountID)
        try store.save(snapshot)
        let loaded = store.load(accountID: accountID)
        XCTAssertEqual(loaded, snapshot)
    }

    func test_load_missingAccount_returnsNil() {
        let store = isolatedStore(accountID: UUID())
        XCTAssertNil(store.load(accountID: UUID()))
    }

    func test_clear_removesPersistedSnapshot() throws {
        let accountID = UUID()
        let store = isolatedStore(accountID: accountID)
        try store.save(sampleSnapshot(accountID: accountID))
        store.clear(accountID: accountID)
        XCTAssertNil(store.load(accountID: accountID))
    }
}

final class CachedHubListingTests: XCTestCase {
    func test_membershipListing_servesSnapshotOnTransportFailure() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let row = MyClickRow(clickID: clickID,
                               nameCiphertextBase64: nil,
                               nameNeedsBackfill: false,
                               category: .peer,
                               canCapture: true,
                               isAdmin: false,
                               state: .active,
                               memberCount: 2)
        let snapshot = ClicksHubSnapshot(
            accountID: accountID,
            serverRevision: "rev",
            clicks: [row],
            resolvedClickNames: [:],
            premises: [],
            actionableCounts: [:],
            perClickCapture: [:])
        let key = RosterCryptoKey(account: "test.cached." + UUID().uuidString, forceBareKey: true)
        defer { key.deleteStoredKey() }
        let snapshotStore = ClicksHubSnapshotStore(cryptoKey: key)
        try snapshotStore.save(snapshot)

        let listing = CachedMembershipListing(
            live: FakeMemberships(failure: FakeMemberships.ListFailed()),
            snapshotStore: snapshotStore,
            accountIDs: FakeAccountIDs(id: accountID))

        let rows = try await listing.listMyClicks()
        XCTAssertEqual(rows, [row])
    }

    func test_membershipListing_rethrowsWhenNoSnapshot() async {
        let accountID = UUID()
        let key = RosterCryptoKey(account: "test.cached." + UUID().uuidString, forceBareKey: true)
        defer { key.deleteStoredKey() }
        let snapshotStore = ClicksHubSnapshotStore(cryptoKey: key)
        let listing = CachedMembershipListing(
            live: FakeMemberships(failure: FakeMemberships.ListFailed()),
            snapshotStore: snapshotStore,
            accountIDs: FakeAccountIDs(id: accountID))

        do {
            _ = try await listing.listMyClicks()
            XCTFail("expected throw")
        } catch {
            XCTAssertTrue(error is FakeMemberships.ListFailed)
        }
    }
}
