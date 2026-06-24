import XCTest
@testable import MyClick

/// A fake `GuardianshipRequestApi` recording accept / decline calls so the tests can assert the
/// list → accept / decline → drop-on-success behaviour, and that a failure leaves the row in place.
private final class FakeGuardianshipRequestApi: GuardianshipRequestApi, @unchecked Sendable {
    var pending: Result<[GuardianshipRequestRow], Error> = .success([])
    var acceptResult: Result<Void, Error> = .success(())
    var declineResult: Result<Void, Error> = .success(())
    private(set) var accepted: [UUID] = []
    private(set) var declined: [UUID] = []

    func listGuardianshipRequestsForMe() async throws -> [GuardianshipRequestRow] { try pending.get() }
    func acceptGuardianshipRequest(requestID: UUID) async throws { accepted.append(requestID); try acceptResult.get() }
    func declineGuardianshipRequest(requestID: UUID) async throws { declined.append(requestID); try declineResult.get() }
}

@MainActor
final class GuardianshipRequestsModelTests: XCTestCase {

    private func row() -> GuardianshipRequestRow {
        GuardianshipRequestRow(requestID: UUID(), personID: UUID(), clickID: UUID(),
                               requesterAccountID: UUID(),
                               createdAt: Date(timeIntervalSince1970: 1_718_000_000))
    }

    func test_load_success_listsRows() async {
        let api = FakeGuardianshipRequestApi()
        api.pending = .success([row(), row()])
        let m = GuardianshipRequestsModel(api: api)

        await m.load()
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(m.hasContent)
    }

    func test_load_empty_hasNoContent() async {
        let api = FakeGuardianshipRequestApi()
        api.pending = .success([])
        let m = GuardianshipRequestsModel(api: api)

        await m.load()
        XCTAssertTrue(m.rows.isEmpty)
        XCTAssertFalse(m.hasContent, "zero requests adds no section to the hub")
    }

    func test_load_failure_failsLoud_hasContent() async {
        let api = FakeGuardianshipRequestApi()
        api.pending = .failure(NSError(domain: "net", code: 1))
        let m = GuardianshipRequestsModel(api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
        XCTAssertTrue(m.hasContent, "a failed load still surfaces (the error is shown, not swallowed)")
    }

    func test_accept_success_dropsRow_andConfirms() async {
        let api = FakeGuardianshipRequestApi()
        let r = row()
        api.pending = .success([r])
        let m = GuardianshipRequestsModel(api: api)
        await m.load()

        await m.accept(r.requestID)

        XCTAssertEqual(api.accepted, [r.requestID])
        XCTAssertTrue(m.rows.isEmpty, "the accepted row drops from the list")
        XCTAssertNotNil(m.actionConfirmation, "a visible confirmation is shown on success")
        XCTAssertNil(m.actionFailure)
    }

    func test_decline_success_dropsRow() async {
        let api = FakeGuardianshipRequestApi()
        let r = row()
        api.pending = .success([r])
        let m = GuardianshipRequestsModel(api: api)
        await m.load()

        await m.decline(r.requestID)

        XCTAssertEqual(api.declined, [r.requestID])
        XCTAssertTrue(m.rows.isEmpty)
        XCTAssertNotNil(m.actionConfirmation)
    }

    func test_accept_failure_failsLoud_keepsRow() async {
        let api = FakeGuardianshipRequestApi()
        let r = row()
        api.pending = .success([r])
        api.acceptResult = .failure(NSError(domain: "rpc", code: 1))
        let m = GuardianshipRequestsModel(api: api)
        await m.load()

        await m.accept(r.requestID)

        XCTAssertNotNil(m.actionFailure, "a failed accept fails loud")
        XCTAssertEqual(m.rows.count, 1, "the row stays so the guardian can retry")
    }
}
