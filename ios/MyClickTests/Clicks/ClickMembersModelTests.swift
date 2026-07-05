import XCTest
@testable import MyClick

/// A fake `ClickMembersApi` recording setAdmin / removeMember calls so the tests can assert the
/// list → decrypt → admin-toggle behaviour and that a failure leaves the flag unchanged.
private final class FakeMembersApi: ClickMembersApi, @unchecked Sendable {
    var members: Result<[ClickMemberRow], Error> = .success([])
    var setAdminResult: Result<Void, Error> = .success(())
    var removeResult: Result<Void, Error> = .success(())
    var setScopeResult: Result<Void, Error> = .success(())
    var setNotificationsResult: Result<Void, Error> = .success(())
    var requestRoleResult: Result<Void, Error> = .success(())
    var approveRoleResult: Result<Void, Error> = .success(())
    var declineRoleResult: Result<Void, Error> = .success(())
    var revokeRoleResult: Result<Void, Error> = .success(())
    var captureRequests: Result<[CaptureRequestRow], Error> = .success([])
    private(set) var setAdminCalls: [(accountID: UUID, isAdmin: Bool)] = []
    private(set) var removed: [UUID] = []
    private(set) var setScopeCalls: [ReceiveScope] = []
    private(set) var setNotificationsCalls: [Bool] = []
    private(set) var requestedRole: [UUID] = []
    private(set) var approvedRole: [UUID] = []
    private(set) var declinedRole: [UUID] = []
    private(set) var revokedRole: [UUID] = []
    /// Monotonic op log so a test can assert the flip → rotate ORDERING across the two seams.
    private(set) var ops: [String] = []

    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] { try members.get() }
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws {
        setAdminCalls.append((accountID, isAdmin)); try setAdminResult.get()
    }
    func removeMember(clickID: UUID, accountID: UUID) async throws {
        ops.append("remove"); removed.append(accountID); try removeResult.get()
    }
    func setReceiveScope(clickID: UUID, scope: ReceiveScope) async throws {
        setScopeCalls.append(scope); try setScopeResult.get()
    }
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws {
        setNotificationsCalls.append(enabled); try setNotificationsResult.get()
    }
    func requestCapture(clickID: UUID) async throws {
        requestedRole.append(clickID); try requestRoleResult.get()
    }
    func approveCapture(clickID: UUID, accountID: UUID) async throws {
        approvedRole.append(accountID); try approveRoleResult.get()
    }
    func declineCapture(clickID: UUID, accountID: UUID) async throws {
        declinedRole.append(accountID); try declineRoleResult.get()
    }
    func revokeCapture(clickID: UUID, accountID: UUID) async throws {
        revokedRole.append(accountID); try revokeRoleResult.get()
    }
    func listPendingCaptureRequests(clickID: UUID) async throws -> [CaptureRequestRow] {
        try captureRequests.get()
    }
    /// Called by the rotator fake so the flip → rotate ordering lands in one shared, ordered log.
    func opsAppendRotate() { ops.append("rotate") }
}

/// A fake `GroupKeyRotating` recording the rotation call (and the removed account it was handed),
/// sharing the API fake's op log so a test can prove the rotation ran AFTER the state flip.
private final class FakeRotator: GroupKeyRotating, @unchecked Sendable {
    var result: Result<Void, Error> = .success(())
    private(set) var rotations: [(clickID: UUID, removedAccountID: UUID?)] = []
    let opLog: () -> Void
    init(onRotate: @escaping () -> Void = {}) { self.opLog = onRotate }

    @discardableResult
    func rotateGroupKey(forClick clickID: UUID, removedAccountID: UUID?) async throws -> DistributedGroupKey {
        opLog()
        rotations.append((clickID, removedAccountID))
        try result.get()
        return DistributedGroupKey(versionID: UUID(), version: 2)
    }
}

@MainActor
final class ClickMembersModelTests: XCTestCase {

    /// A member row whose name is E2EE at rest (migration 0027): the read carries the name as
    /// ciphertext, never plaintext. The test base64-encodes the name into the ciphertext field and
    /// injects a `decryptName` closure that decodes it back — so the model resolves the seeded name
    /// without crypto, mirroring `PendingApprovalsModelTests`.
    private func row(_ name: String?, id: UUID = UUID(), isAdmin: Bool = false, canCapture: Bool = false) -> ClickMemberRow {
        ClickMemberRow(accountID: id, isAdmin: isAdmin, canCapture: canCapture,
                       memberNameCiphertextBase64: name.map { Data($0.utf8).base64EncodedString() },
                       memberNameVersion: name == nil ? nil : 1)
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded.
    private func model(selfID: UUID? = nil, viewerIsAdmin: Bool = false, api: ClickMembersApi,
                       rotator: GroupKeyRotating = FakeRotator()) -> ClickMembersModel {
        ClickMembersModel(clickID: UUID(), selfAccountID: selfID, viewerIsAdmin: viewerIsAdmin,
                          api: api, rotator: rotator, decryptName: { r in
            r.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    // MARK: - Load + decrypt

    func test_load_decryptsMemberNames() async {
        let api = FakeMembersApi()
        let r = row("Carl")
        api.members = .success([r])
        let m = model(api: api)

        await m.load()

        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(members.first?.name, "Carl", "a co-member's name decrypts on-device")
        XCTAssertEqual(members.first?.displayName, "Carl")
    }

    /// FAIL-CLOSED: a member whose name can't be decrypted (no ciphertext, or the viewer holds no key)
    /// shows the neutral "Member <id-stub>" placeholder — never plaintext leakage or a wrong name.
    func test_load_undecryptableName_failsClosed_toIdStub() async {
        let api = FakeMembersApi()
        let id = UUID()
        api.members = .success([row(nil, id: id)])   // no name ciphertext at all
        let m = model(api: api)

        await m.load()

        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertNil(members.first?.name, "no decrypted name when there's no ciphertext")
        XCTAssertEqual(members.first?.displayName, "Member \(String(id.uuidString.prefix(8)))",
                       "an undecryptable member shows the neutral id-stub, not a leaked name")
    }

    func test_load_failure_failsLoud() async {
        let api = FakeMembersApi()
        api.members = .failure(URLError(.notConnectedToInternet))
        let m = model(api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    func test_load_marksSelfRow() async {
        let api = FakeMembersApi()
        let me = UUID()
        api.members = .success([row("Me", id: me), row("Them")])
        let m = model(selfID: me, api: api)

        await m.load()

        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.first(where: { $0.accountID == me })?.isSelf, true)
        XCTAssertEqual(members.filter { $0.isSelf }.count, 1, "exactly the viewer's own row is marked self")
    }

    func test_load_sortsAdminsThenCapturersThenId() async {
        let api = FakeMembersApi()
        let plain = row("Plain", id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)
        let capturer = row("Cap", id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, canCapture: true)
        let admin = row("Admin", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, isAdmin: true)
        api.members = .success([plain, capturer, admin])
        let m = model(api: api)

        await m.load()

        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.map(\.name), ["Admin", "Cap", "Plain"], "admins first, then capturers, then the rest")
    }

    // MARK: - Admin governance (admin viewer only)

    func test_setAdmin_grant_success_updatesFlagLocally() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Carl"), row("Them", id: target)])
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api)
        await m.load()

        await m.setAdmin(target, to: true)

        XCTAssertEqual(api.setAdminCalls.map(\.accountID), [target])
        XCTAssertEqual(api.setAdminCalls.first?.isAdmin, true)
        XCTAssertNil(m.changeFailure)
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.first(where: { $0.accountID == target })?.isAdmin, true,
                       "the flag flips locally so the toggle updates immediately")
    }

    func test_setAdmin_failure_failsLoud_flagUnchanged() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target)])
        api.setAdminResult = .failure(URLError(.timedOut))
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api)
        await m.load()

        await m.setAdmin(target, to: true)

        XCTAssertNotNil(m.changeFailure, "a failed admin change fails loud")
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.first(where: { $0.accountID == target })?.isAdmin, false,
                       "the flag is unchanged when the write fails")
    }

    /// A non-admin viewer has no governance affordance — `setAdmin` is a no-op (the server would reject
    /// it anyway, but the model never even attempts the call).
    func test_setAdmin_nonAdminViewer_isNoOp() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target)])
        let m = model(selfID: UUID(), viewerIsAdmin: false, api: api)
        await m.load()

        await m.setAdmin(target, to: true)

        XCTAssertTrue(api.setAdminCalls.isEmpty, "a non-admin viewer never calls set_admin")
    }

    /// The viewer can never revoke their OWN admin from this surface — a self-revoke could lock the
    /// only admin out of a Click they govern.
    func test_setAdmin_refusesSelfRevoke() async {
        let api = FakeMembersApi()
        let me = UUID()
        api.members = .success([row("Me", id: me, isAdmin: true)])
        let m = model(selfID: me, viewerIsAdmin: true, api: api)
        await m.load()

        await m.setAdmin(me, to: false)

        XCTAssertTrue(api.setAdminCalls.isEmpty, "the viewer can't revoke their own admin here")
    }

    // MARK: - Remove + rotate (the engine of revocation, §6.4/§9)

    /// The happy path: remove flips the membership FIRST, then rotates the group key SECOND, and only
    /// then drops the row. The rotation is handed the removed account (defence-in-depth wrap delete).
    func test_removeMember_flipsThenRotates_inOrder_thenDropsRow() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Me", id: UUID(), isAdmin: true), row("Them", id: target)])
        // The rotator appends "rotate" to the SHARED API op-log so the ordering is provable.
        let ordered = FakeRotator(onRotate: { api.opsAppendRotate() })
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api, rotator: ordered)
        await m.load()

        await m.removeMember(target)

        XCTAssertEqual(api.removed, [target], "the state flip ran")
        XCTAssertEqual(ordered.rotations.map(\.removedAccountID), [target],
                       "the rotation ran and was handed the removed account")
        XCTAssertEqual(api.ops, ["remove", "rotate"], "FLIP first, ROTATE second — never the reverse")
        XCTAssertNil(m.removeFailure)
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertFalse(members.contains { $0.accountID == target }, "the removed row is dropped only after both halves land")
    }

    /// A failed FLIP fails loud and rotates NOTHING — the member is untouched and stays in the list.
    func test_removeMember_flipFails_failsLoud_doesNotRotate_keepsRow() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target)])
        api.removeResult = .failure(URLError(.timedOut))
        let rotator = FakeRotator()
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api, rotator: rotator)
        await m.load()

        await m.removeMember(target)

        XCTAssertNotNil(m.removeFailure, "a failed flip fails loud")
        XCTAssertTrue(rotator.rotations.isEmpty, "no rotation when the flip itself failed")
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(members.contains { $0.accountID == target }, "the row stays — the removal didn't take")
    }

    /// The dangerous in-between: the flip SUCCEEDS but the ROTATION fails — the member is out of the
    /// roster but still holds the live key. We fail loud distinctly and KEEP the row (the removal
    /// didn't fully take; the server's needs-rotation stamp + a retry complete it).
    func test_removeMember_rotationFails_failsLoud_keepsRow() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target)])
        let rotator = FakeRotator()
        rotator.result = .failure(CryptoCore.NoCurrentGroupKeyError(clickID: UUID()))
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api, rotator: rotator)
        await m.load()

        await m.removeMember(target)

        XCTAssertEqual(api.removed, [target], "the flip did land")
        XCTAssertEqual(rotator.rotations.count, 1, "the rotation was attempted")
        XCTAssertNotNil(m.removeFailure, "an incomplete revocation fails loud")
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(members.contains { $0.accountID == target },
                      "the row stays — revocation is incomplete until the re-key lands")
    }

    /// A non-admin viewer has no remove affordance — `removeMember` is a no-op (neither seam is hit).
    func test_removeMember_nonAdminViewer_isNoOp() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target)])
        let rotator = FakeRotator()
        let m = model(selfID: UUID(), viewerIsAdmin: false, api: api, rotator: rotator)
        await m.load()

        await m.removeMember(target)

        XCTAssertTrue(api.removed.isEmpty, "a non-admin never calls remove_member")
        XCTAssertTrue(rotator.rotations.isEmpty, "a non-admin never rotates")
    }

    /// The viewer can never remove their OWN row from this surface (an accidental self-lockout).
    func test_removeMember_refusesSelfRemove() async {
        let api = FakeMembersApi()
        let me = UUID()
        api.members = .success([row("Me", id: me, isAdmin: true)])
        let rotator = FakeRotator()
        let m = model(selfID: me, viewerIsAdmin: true, api: api, rotator: rotator)
        await m.load()

        await m.removeMember(me)

        XCTAssertTrue(api.removed.isEmpty, "the viewer can't remove themselves here")
        XCTAssertTrue(rotator.rotations.isEmpty)
    }

    // MARK: - Revoke photographer (migration 0062)

    func test_revokeCapture_success_clearsFlagLocally() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target, canCapture: true)])
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api)
        await m.load()

        await m.revokeCapture(target)

        XCTAssertEqual(api.revokedRole, [target])
        XCTAssertNil(m.changeFailure)
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.first(where: { $0.accountID == target })?.canCapture, false,
                       "the photographer flag clears locally so the pill drops immediately")
        XCTAssertEqual(members.first(where: { $0.accountID == target })?.captureRequestState, CaptureRequestState.none)
    }

    func test_revokeCapture_failure_failsLoud_flagUnchanged() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target, canCapture: true)])
        api.revokeRoleResult = .failure(URLError(.timedOut))
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api)
        await m.load()

        await m.revokeCapture(target)

        XCTAssertNotNil(m.changeFailure, "a failed revoke fails loud")
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.first(where: { $0.accountID == target })?.canCapture, true,
                       "the flag is unchanged when the write fails")
    }

    func test_revokeCapture_nonAdminViewer_isNoOp() async {
        let api = FakeMembersApi()
        let target = UUID()
        api.members = .success([row("Them", id: target, canCapture: true)])
        let m = model(selfID: UUID(), viewerIsAdmin: false, api: api)
        await m.load()

        await m.revokeCapture(target)

        XCTAssertTrue(api.revokedRole.isEmpty, "a non-admin viewer never calls revoke_capture")
    }

    func test_revokeCapture_refusesSelfRevoke() async {
        let api = FakeMembersApi()
        let me = UUID()
        api.members = .success([row("Me", id: me, canCapture: true)])
        let m = model(selfID: me, viewerIsAdmin: true, api: api)
        await m.load()

        await m.revokeCapture(me)

        XCTAssertTrue(api.revokedRole.isEmpty, "the viewer can't revoke their own photographer role here")
    }
}
