import XCTest
@testable import MyClick

/// A fake `MembershipAdminApi` that records call ORDER (shared with the distributor below via
/// the `calls` log) so the tests can assert distribute-then-admit ordering and that a failed
/// distribute never reaches `admit_member`.
private final class FakeMembershipAdminApi: MembershipAdminApi, @unchecked Sendable {
    var pending: Result<[PendingMemberRow], Error> = .success([])
    var admit: Result<Void, Error> = .success(())
    var remove: Result<Void, Error> = .success(())
    /// Shared call log (appended to by both fakes) — the ordering oracle.
    let calls: CallLog
    private(set) var admittedAccounts: [UUID] = []
    private(set) var removedAccounts: [UUID] = []

    init(calls: CallLog) { self.calls = calls }

    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] { try pending.get() }
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        calls.append(.admit(accountID))
        admittedAccounts.append(accountID)
        try admit.get()
    }
    func removeMember(clickID: UUID, accountID: UUID) async throws {
        removedAccounts.append(accountID)
        try remove.get()
    }
}

/// A fake `GroupKeyDistributing` recording each distribute call (and its order, via `calls`).
private final class FakeDistributor: GroupKeyDistributing, @unchecked Sendable {
    var result: Result<Void, Error> = .success(())
    let calls: CallLog
    private(set) var distributedTo: [UUID] = []

    init(calls: CallLog) { self.calls = calls }

    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        calls.append(.distribute(newMemberID))
        distributedTo.append(newMemberID)
        try result.get()
    }
}

/// A tiny shared, ordered call log so the two fakes record into ONE sequence — the only way to
/// assert "distribute happened before admit". A reference type so both fakes share it.
private final class CallLog: @unchecked Sendable {
    enum Call: Equatable { case distribute(UUID); case admit(UUID) }
    private(set) var calls: [Call] = []
    func append(_ c: Call) { calls.append(c) }
}

@MainActor
final class PendingMembersModelTests: XCTestCase {
    /// Admit is gated by `ClicksHubFreshnessGate.requireFreshForAdmin` (added with the offline-resilience
    /// slices), which reads `ClicksHubSyncCoordinator.shared`. These model tests exercise the admit
    /// orchestration itself, not the freshness gate, so we arrange the "recent sync" precondition — a
    /// fresh hub bundle — via the DEBUG test seam. Reset in tearDown so suites stay isolated.
    override func setUp() {
        super.setUp()
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = true
    }

    override func tearDown() {
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = nil
        super.tearDown()
    }

    private func row(_ id: UUID = UUID()) -> PendingMemberRow {
        PendingMemberRow(accountID: id, joinedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// A pending row whose name is E2EE at rest (migration 0027): the read carries the name as
    /// ciphertext, never plaintext. The test base64-encodes the name into the ciphertext field and
    /// injects a `decryptName` closure that decodes it back — so the model resolves the seeded name
    /// without crypto, mirroring `PendingApprovalsModelTests`.
    private func namedRow(_ name: String, id: UUID = UUID()) -> PendingMemberRow {
        PendingMemberRow(accountID: id, joinedAt: Date(timeIntervalSince1970: 1_700_000_000),
                         pendingNameCiphertextBase64: Data(name.utf8).base64EncodedString())
    }

    /// The model under test with a decrypt closure that decodes the base64 the `namedRow` helper encoded.
    private func model(api: MembershipAdminApi, distributor: GroupKeyDistributing) -> PendingMembersModel {
        PendingMembersModel(clickID: UUID(), api: api, distributor: distributor, decryptName: { r in
            r.pendingNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    // MARK: - Load

    func test_load_success_showsRows() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let r = row()
        api.pending = .success([r])
        let m = PendingMembersModel(clickID: UUID(), api: api, distributor: FakeDistributor(calls: log))
        await m.load()
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded, got \(m.state)") }
        XCTAssertEqual(rows, [r])
    }

    // MARK: - #3: the admit queue shows the member's decrypted NAME, not a bare id

    func test_load_decryptsPendingMemberName() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let r = namedRow("Lauren")
        api.pending = .success([r])
        let m = model(api: api, distributor: FakeDistributor(calls: log))

        await m.load()

        // The name is decrypted on-device — the ciphertext column is NOT the readable name.
        XCTAssertEqual(m.displayName(forAccount: r.accountID), "Lauren",
                       "the pending member's name decrypts on-device so the admin knows who they're admitting")
    }

    /// FAIL-CLOSED: a pending name that can't be decrypted (a different admin than the inviter — the
    /// beta multi-admin gap — or no name set) shows NO decrypted name; the row falls back to the
    /// neutral id-stub, never a leaked or wrong name.
    func test_load_undecryptableName_failsClosed_noName() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let r = namedRow("Secret")
        api.pending = .success([r])
        // A decrypt seam that always fails (a different admin's identity key).
        let m = PendingMembersModel(clickID: UUID(), api: api,
                                    distributor: FakeDistributor(calls: log), decryptName: { _ in nil })

        await m.load()

        XCTAssertNil(m.displayName(forAccount: r.accountID),
                     "no name shown when the pending name can't be decrypted (fail-closed)")
    }

    func test_admit_dropsResolvedName() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let r = namedRow("Lauren")
        api.pending = .success([r])
        let m = model(api: api, distributor: FakeDistributor(calls: log))
        await m.load()
        XCTAssertEqual(m.displayName(forAccount: r.accountID), "Lauren")

        await m.admit(r.accountID)

        XCTAssertNil(m.displayName(forAccount: r.accountID), "the resolved name is dropped when the row is admitted")
    }

    func test_load_failure_failsLoud() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        api.pending = .failure(URLError(.notConnectedToInternet))
        let m = PendingMembersModel(clickID: UUID(), api: api, distributor: FakeDistributor(calls: log))
        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    // MARK: - Admit ordering: distribute FIRST, then admit_member (§6.2)

    func test_admit_distributesGroupKeyBeforeFlippingActive() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let dist = FakeDistributor(calls: log)
        let r = row()
        api.pending = .success([r])
        let m = PendingMembersModel(clickID: UUID(), api: api, distributor: dist)
        await m.load()
        await m.admit(r.accountID)

        // The crypto distribution ran BEFORE the membership flip — the protocol-mandated order.
        XCTAssertEqual(log.calls, [.distribute(r.accountID), .admit(r.accountID)])
        XCTAssertEqual(dist.distributedTo, [r.accountID])
        XCTAssertEqual(api.admittedAccounts, [r.accountID])
        XCTAssertNil(m.admitFailure)
        // The admitted member is dropped from the local pending queue.
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty)
    }

    // MARK: - Fail-loud on distribute failure: admit_member is NEVER reached (no keyless member)

    func test_admit_distributeFailure_doesNotAdmit_memberStaysPending() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let dist = FakeDistributor(calls: log)
        dist.result = .failure(CryptoCore.NoCurrentGroupKeyError(clickID: UUID()))
        let r = row()
        api.pending = .success([r])
        let m = PendingMembersModel(clickID: UUID(), api: api, distributor: dist)
        await m.load()
        await m.admit(r.accountID)

        // Distribution was attempted; admit_member was NEVER called (we must not activate a
        // member who holds no group key).
        XCTAssertEqual(log.calls, [.distribute(r.accountID)])
        XCTAssertTrue(api.admittedAccounts.isEmpty, "admit_member must not run after a failed distribute")
        // Fails loud, and the member stays in the pending queue so the admin can retry.
        XCTAssertNotNil(m.admitFailure)
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows, [r], "a member whose distribute failed must remain pending")
    }

    // MARK: - Fail-loud on admit failure: distribute ran, but the flip didn't take

    func test_admit_admitRpcFailure_failsLoud_memberStaysPending() async {
        let log = CallLog()
        let api = FakeMembershipAdminApi(calls: log)
        let dist = FakeDistributor(calls: log)
        api.admit = .failure(URLError(.timedOut))
        let r = row()
        api.pending = .success([r])
        let m = PendingMembersModel(clickID: UUID(), api: api, distributor: dist)
        await m.load()
        await m.admit(r.accountID)

        XCTAssertEqual(log.calls, [.distribute(r.accountID), .admit(r.accountID)])
        XCTAssertNotNil(m.admitFailure)
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows, [r], "a member whose admit_member failed must remain pending")
    }
}
