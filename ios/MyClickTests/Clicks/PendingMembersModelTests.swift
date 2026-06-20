import XCTest
@testable import MyClick

/// A fake `MembershipAdminApi` that records call ORDER (shared with the distributor below via
/// the `calls` log) so the tests can assert distribute-then-admit ordering and that a failed
/// distribute never reaches `admit_member`.
private final class FakeMembershipAdminApi: MembershipAdminApi, @unchecked Sendable {
    var pending: Result<[PendingMemberRow], Error> = .success([])
    var admit: Result<Void, Error> = .success(())
    /// Shared call log (appended to by both fakes) — the ordering oracle.
    let calls: CallLog
    private(set) var admittedAccounts: [UUID] = []

    init(calls: CallLog) { self.calls = calls }

    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] { try pending.get() }
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        calls.append(.admit(accountID))
        admittedAccounts.append(accountID)
        try admit.get()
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
    private func row(_ id: UUID = UUID()) -> PendingMemberRow {
        PendingMemberRow(accountID: id, joinedAt: Date(timeIntervalSince1970: 1_700_000_000))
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
