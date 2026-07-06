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
    /// Approve/reject are gated by `ClicksHubFreshnessGate.requireFreshForAdmin` (added with the
    /// offline-resilience slices), which reads `ClicksHubSyncCoordinator.shared`. These tests exercise
    /// the approve/reject flow itself, not the freshness gate, so we arrange the "recent sync"
    /// precondition — a fresh hub bundle — via the DEBUG test seam. Reset in tearDown for isolation.
    override func setUp() {
        super.setUp()
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = true
    }

    override func tearDown() {
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = nil
        super.tearDown()
    }

    /// A pending row whose child name is E2EE at rest (migration 0020/0022): the read carries name
    /// ciphertext + the `.group` wrap + a version, never plaintext. The test base64-encodes the name
    /// into the ciphertext field and injects a `decryptName` closure that decodes it back — so the
    /// model resolves the seeded name without crypto.
    private func row(_ name: String = "Mila") -> PendingApprovalRow {
        PendingApprovalRow(optinID: UUID(), personID: UUID(),
                           displayNameCiphertextBase64: Data(name.utf8).base64EncodedString(),
                           nameNeedsBackfill: false,
                           groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                           optedInAt: Date(timeIntervalSince1970: 1_718_000_000),
                           consentRef: nil, outlierFlag: false)
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded.
    private func model(clickID: UUID = UUID(), api: OptInApprovalApi) -> PendingApprovalsModel {
        PendingApprovalsModel(clickID: clickID, api: api, decryptName: { r in
            r.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    func test_load_success_decryptsRowNames() async {
        let api = FakeApprovalApi()
        let r = row("Mila")
        api.pending = .success([r])
        let m = model(api: api)

        await m.load()
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        // The name is decrypted on-device — the ciphertext column is NOT the readable name.
        XCTAssertEqual(m.displayName(forOptin: r.optinID), "Mila", "the pending child's name decrypts on-device")
    }

    /// FAIL-CLOSED: a pending child's name that can't be decrypted (the admin holds no key / a malformed
    /// partial opt-in with no wrap) shows NO name — never the server's non-PII placeholder/stub.
    func test_load_undecryptableName_failsClosed_noName() async {
        let api = FakeApprovalApi()
        let r = row("Secret")
        api.pending = .success([r])
        // A decrypt seam that always fails.
        let m = PendingApprovalsModel(clickID: UUID(), api: api, decryptName: { _ in nil })

        await m.load()
        XCTAssertNil(m.displayName(forOptin: r.optinID), "no name shown when the pending name can't be decrypted")
    }

    func test_load_failure_failsLoud() async {
        let api = FakeApprovalApi()
        api.pending = .failure(NSError(domain: "rpc", code: 1))
        let m = model(api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    func test_approve_success_dropsRow_andConfirms() async {
        let api = FakeApprovalApi()
        let r = row("Mila")
        api.pending = .success([r])
        let m = model(api: api)
        await m.load()

        await m.approve(r.optinID)

        XCTAssertEqual(api.approved, [r.optinID])
        XCTAssertNil(m.actionFailure)
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty, "an approved opt-in drops out of the list")
        // #338: a visible confirmation is set so the admin sees it took (it previously felt like nothing
        // happened). The confirmation names the decrypted child.
        XCTAssertNotNil(m.actionConfirmation, "a successful approve shows a confirmation")
        XCTAssertTrue(m.actionConfirmation?.contains("Mila") ?? false, "the confirmation names the child")
    }

    func test_reject_success_dropsRow_andConfirms() async {
        let api = FakeApprovalApi()
        let r = row("Mila")
        api.pending = .success([r])
        let m = model(api: api)
        await m.load()

        await m.reject(r.optinID)

        XCTAssertEqual(api.rejected, [r.optinID])
        XCTAssertNil(m.actionFailure)
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty, "a rejected opt-in drops out of the list")
        XCTAssertNotNil(m.actionConfirmation, "a successful reject shows a confirmation")
    }

    func test_approve_failure_failsLoud_rowStays_noConfirmation() async {
        let api = FakeApprovalApi()
        let r = row()
        api.pending = .success([r])
        api.approveResult = .failure(NSError(domain: "rpc", code: 1))
        let m = model(api: api)
        await m.load()

        await m.approve(r.optinID)

        XCTAssertNotNil(m.actionFailure, "a failed approve fails loud")
        XCTAssertNil(m.actionConfirmation, "a failed approve shows NO success confirmation")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.optinID), [r.optinID], "the row stays so the admin can retry")
    }
}
