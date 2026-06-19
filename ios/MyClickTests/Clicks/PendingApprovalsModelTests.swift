import XCTest
@testable import MyClick

/// A fake `OptInApprovalApi` recording approve / reject calls so the tests can assert the list →
/// approve / reject → drop-on-success behaviour, and that a failure leaves the row in place.
private final class FakeApprovalApi: OptInApprovalApi, @unchecked Sendable {
    var pending: Result<[PendingApprovalRow], Error> = .success([])
    var approveResult: Result<Void, Error> = .success(())
    var rejectResult: Result<Void, Error> = .success(())
    private(set) var approved: [UUID] = []
    private(set) var rejected: [UUID] = []

    func getPendingApprovals(clickID: UUID) async throws -> [PendingApprovalRow] { try pending.get() }
    func approveOptin(optinID: UUID) async throws { approved.append(optinID); try approveResult.get() }
    func rejectOptin(optinID: UUID, reason: String?) async throws { rejected.append(optinID); try rejectResult.get() }
}

@MainActor
final class PendingApprovalsModelTests: XCTestCase {

    private func row(_ name: String = "Mila") -> PendingApprovalRow {
        PendingApprovalRow(optinID: UUID(), personID: UUID(), displayName: name,
                           optedInAt: Date(timeIntervalSince1970: 1_718_000_000),
                           consentRef: nil, outlierFlag: false)
    }

    func test_load_success_showsRowsWithNames() async {
        let api = FakeApprovalApi()
        let r = row("Mila")
        api.pending = .success([r])
        let model = PendingApprovalsModel(clickID: UUID(), api: api)

        await model.load()
        guard case .loaded(let rows) = model.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.displayName), ["Mila"], "approvals show the child's real name")
    }

    func test_load_failure_failsLoud() async {
        let api = FakeApprovalApi()
        api.pending = .failure(NSError(domain: "rpc", code: 1))
        let model = PendingApprovalsModel(clickID: UUID(), api: api)

        await model.load()
        guard case .failed = model.state else { return XCTFail("expected failed") }
    }

    func test_approve_success_dropsRowAndCallsApprove() async {
        let api = FakeApprovalApi()
        let r = row()
        api.pending = .success([r])
        let model = PendingApprovalsModel(clickID: UUID(), api: api)
        await model.load()

        await model.approve(r.optinID)

        XCTAssertEqual(api.approved, [r.optinID])
        XCTAssertNil(model.actionFailure)
        guard case .loaded(let rows) = model.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty, "an approved opt-in drops out of the list")
    }

    func test_reject_success_dropsRowAndCallsReject() async {
        let api = FakeApprovalApi()
        let r = row()
        api.pending = .success([r])
        let model = PendingApprovalsModel(clickID: UUID(), api: api)
        await model.load()

        await model.reject(r.optinID)

        XCTAssertEqual(api.rejected, [r.optinID])
        XCTAssertNil(model.actionFailure)
        guard case .loaded(let rows) = model.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty, "a rejected opt-in drops out of the list")
    }

    func test_approve_failure_failsLoud_rowStays() async {
        let api = FakeApprovalApi()
        let r = row()
        api.pending = .success([r])
        api.approveResult = .failure(NSError(domain: "rpc", code: 1))
        let model = PendingApprovalsModel(clickID: UUID(), api: api)
        await model.load()

        await model.approve(r.optinID)

        XCTAssertNotNil(model.actionFailure, "a failed approve fails loud")
        guard case .loaded(let rows) = model.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.optinID), [r.optinID], "the row stays so the admin can retry")
    }
}
