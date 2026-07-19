import XCTest
@testable import MyClick

/// A fake covering BOTH reads `ActionableCountsModel` now makes: the Click-keyed server-blind counts and
/// the ACCOUNT-scoped co-guardian request list. Each side can be failed independently so the fail-soft
/// (§9) rules can be pinned per source.
private final class FakeCountsApi: ActionableCountsApi, GuardianshipRequestApi, @unchecked Sendable {
    var counts: Result<[ActionableCountRow], Error> = .success([])
    var requests: Result<[GuardianshipRequestRow], Error> = .success([])

    func myActionableCounts() async throws -> [ActionableCountRow] { try counts.get() }
    func listGuardianshipRequestsForMe() async throws -> [GuardianshipRequestRow] { try requests.get() }
    func acceptGuardianshipRequest(requestID: UUID) async throws {}
    func declineGuardianshipRequest(requestID: UUID) async throws {}
}

@MainActor
final class ActionableCountsModelTests: XCTestCase {

    private func request() -> GuardianshipRequestRow {
        GuardianshipRequestRow(requestID: UUID(), personID: UUID(), clickID: UUID(),
                               requesterAccountID: UUID(),
                               createdAt: Date(timeIntervalSince1970: 1_718_000_000))
    }

    func test_coGuardianRequestsAreAccountScoped_notClickKeyed() async {
        // The whole reason this count is separate: the RPC spans every child the caller guards, across
        // Clicks. Folding it into `totalByClick` would need a Click key it does not have.
        let api = FakeCountsApi()
        let clickID = UUID()
        api.counts = .success([ActionableCountRow(clickID: clickID, pendingAdmits: 1, pendingApprovals: 0)])
        api.requests = .success([request(), request()])
        let model = ActionableCountsModel(api: api)

        await model.load()

        XCTAssertEqual(model.coGuardianRequests, 2)
        XCTAssertEqual(model.total(forClick: clickID), 1,
                       "the Click badge must not absorb the account-scoped requests")
    }

    func test_grandTotalRollsUpBothScopes() async {
        // The My Clicks button badge is a drill-down promise: button -> hub -> My Family row -> inbox. If
        // the requests were left out the button would read 0 while a row inside it reads 1.
        let api = FakeCountsApi()
        api.counts = .success([ActionableCountRow(clickID: UUID(), pendingAdmits: 2, pendingApprovals: 1)])
        api.requests = .success([request()])
        let model = ActionableCountsModel(api: api)

        await model.load()

        XCTAssertEqual(model.grandTotal, 4, "3 Click-owed + 1 co-guardian request")
    }

    func test_failedRequestRead_keepsLastKnownCount_andMarksStale() async {
        // §9 fail-soft: an unreachable count is never collapsed to a confident zero.
        let api = FakeCountsApi()
        api.requests = .success([request(), request()])
        let model = ActionableCountsModel(api: api)
        await model.load()
        XCTAssertFalse(model.isStale)

        api.requests = .failure(NSError(domain: "net", code: 1))
        await model.load()

        XCTAssertEqual(model.coGuardianRequests, 2, "last-known count is kept, never blanked to 0")
        XCTAssertTrue(model.isStale, "a failed read on EITHER source marks the badges last-known")
    }

    func test_failedClickRead_alsoMarksStale_withoutLosingRequestCount() async {
        let api = FakeCountsApi()
        api.counts = .failure(NSError(domain: "net", code: 1))
        api.requests = .success([request()])
        let model = ActionableCountsModel(api: api)

        await model.load()

        XCTAssertEqual(model.coGuardianRequests, 1, "the healthy source still lands")
        XCTAssertTrue(model.isStale)
        XCTAssertTrue(model.hasLoaded)
    }

    func test_resolvedRequests_dropTheCountOnReload() async {
        // The accept happens inside My Family; the hub reloads through RosterListView's onChange. This
        // pins that a reload actually clears the badge once the queue is empty.
        let api = FakeCountsApi()
        api.requests = .success([request()])
        let model = ActionableCountsModel(api: api)
        await model.load()
        XCTAssertEqual(model.coGuardianRequests, 1)

        api.requests = .success([])
        await model.load()

        XCTAssertEqual(model.coGuardianRequests, 0)
        XCTAssertFalse(model.isStale, "a clean read is a confident zero")
    }
}
