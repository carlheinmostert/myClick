import XCTest
@testable import MyClick

/// A fake `ClickMembersApi` recording setAdmin / removeMember calls so the tests can assert the
/// list → decrypt → admin-toggle behaviour and that a failure leaves the flag unchanged.
private final class FakeMembersApi: ClickMembersApi, @unchecked Sendable {
    var members: Result<[ClickMemberRow], Error> = .success([])
    var setAdminResult: Result<Void, Error> = .success(())
    var removeResult: Result<Void, Error> = .success(())
    var setScopeResult: Result<Void, Error> = .success(())
    var requestRoleResult: Result<Void, Error> = .success(())
    var approveRoleResult: Result<Void, Error> = .success(())
    var declineRoleResult: Result<Void, Error> = .success(())
    var relinquishResult: Result<Void, Error> = .success(())
    var cancelRequestResult: Result<Void, Error> = .success(())
    var selfGrantResult: Result<Void, Error> = .success(())
    var captureRequests: Result<[CaptureRequestRow], Error> = .success([])
    private(set) var setAdminCalls: [(accountID: UUID, isAdmin: Bool)] = []
    private(set) var removed: [UUID] = []
    private(set) var setScopeCalls: [ReceiveScope] = []
    private(set) var requestedRole: [UUID] = []
    private(set) var approvedRole: [UUID] = []
    private(set) var declinedRole: [UUID] = []
    private(set) var relinquished: [UUID] = []
    private(set) var cancelledRequests: [UUID] = []
    private(set) var selfGranted: [UUID] = []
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
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws {}
    func requestCapture(clickID: UUID) async throws {
        requestedRole.append(clickID); try requestRoleResult.get()
    }
    func approveCapture(clickID: UUID, accountID: UUID) async throws {
        approvedRole.append(accountID); try approveRoleResult.get()
    }
    func declineCapture(clickID: UUID, accountID: UUID) async throws {
        declinedRole.append(accountID); try declineRoleResult.get()
    }
    func revokeCapture(clickID: UUID, accountID: UUID) async throws {}
    func relinquishCapture(clickID: UUID) async throws {
        relinquished.append(clickID); try relinquishResult.get()
    }
    func cancelCaptureRequest(clickID: UUID) async throws {
        cancelledRequests.append(clickID); try cancelRequestResult.get()
    }
    func selfGrantCapture(clickID: UUID) async throws {
        selfGranted.append(clickID); try selfGrantResult.get()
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

/// A fake `GroupKeyDistributing` recording the re-key call (#495). Shares the API fake's op log so a
/// test can prove a re-key distributes WITHOUT rotating — the invariant that separates this from
/// remove-and-re-invite.
private final class FakeDistributor: GroupKeyDistributing, @unchecked Sendable {
    var result: Result<Void, Error> = .success(())
    private(set) var distributions: [(memberID: UUID, clickID: UUID)] = []
    let opLog: () -> Void
    init(onDistribute: @escaping () -> Void = {}) { self.opLog = onDistribute }

    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        opLog()
        distributions.append((newMemberID, clickID))
        try result.get()
    }
}

@MainActor
final class ClickMembersModelTests: XCTestCase {
    /// remove/rotate + photographer approve/revoke are gated by
    /// `ClicksHubFreshnessGate.requireFreshForAdmin` (added with the offline-resilience slices), which
    /// reads `ClicksHubSyncCoordinator.shared`. These tests exercise the remove-then-rotate ordering and
    /// fail-loud behaviour, not the freshness gate, so we arrange the "recent sync" precondition — a
    /// fresh hub bundle — via the DEBUG test seam. Reset in tearDown for isolation.
    override func setUp() {
        super.setUp()
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = true
    }

    override func tearDown() {
        ClicksHubSyncCoordinator.testForcedAdminActionsAllowed = nil
        super.tearDown()
    }

    /// A member row whose name is E2EE at rest (migration 0027): the read carries the name as
    /// ciphertext, never plaintext. The test base64-encodes the name into the ciphertext field and
    /// injects a `decryptName` closure that decodes it back — so the model resolves the seeded name
    /// without crypto, mirroring `PendingApprovalsModelTests`.
    private func row(_ name: String?, id: UUID = UUID(), isAdmin: Bool = false, canCapture: Bool = false) -> ClickMemberRow {
        ClickMemberRow(accountID: id, isAdmin: isAdmin, canCapture: canCapture,
                       memberNameCiphertextBase64: name.map { Data($0.utf8).base64EncodedString() },
                       memberNameVersion: name == nil ? nil : 1)
    }

    /// A member row with an OUTSTANDING photographer request. `canCapture` is a parameter because the
    /// grant and the request are orthogonal: `request_capture` does not require `can_capture == false`,
    /// so `(canCapture: true, .requested)` is reachable in real data (a grandfathered photographer who
    /// tapped the request affordance) and is exactly the case cancelling must not damage.
    private func requestedRow(id: UUID, canCapture: Bool = false) -> ClickMemberRow {
        ClickMemberRow(accountID: id, isAdmin: false, canCapture: canCapture,
                       memberNameCiphertextBase64: Data("Carl".utf8).base64EncodedString(),
                       memberNameVersion: 1,
                       captureRequestState: .requested)
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded.
    private func model(selfID: UUID? = nil, viewerIsAdmin: Bool = false, api: ClickMembersApi,
                       rotator: GroupKeyRotating = FakeRotator(),
                       distributor: GroupKeyDistributing = FakeDistributor()) -> ClickMembersModel {
        ClickMembersModel(clickID: UUID(), selfAccountID: selfID, viewerIsAdmin: viewerIsAdmin,
                          api: api, rotator: rotator, distributor: distributor, decryptName: { r in
            r.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    // MARK: - Restore access (#495) — re-key one member without rotating

    /// THE test. An admin re-keys a member: exactly one distribution to that member, and — the part
    /// that matters — **no rotation**. Rotation is what remove-and-re-invite does, and it re-keys the
    /// whole Click for everybody. If this ever starts rotating, a routine "they got a new phone" fix
    /// becomes a disruptive event for every other member.
    func test_reKeyMember_distributesToThatMember_andNeverRotates() async {
        let api = FakeMembersApi()
        let rotator = FakeRotator()
        let distributor = FakeDistributor()
        let target = UUID()
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api, rotator: rotator, distributor: distributor)

        await m.reKeyMember(target)

        XCTAssertEqual(distributor.distributions.count, 1, "exactly one wrap distributed")
        XCTAssertEqual(distributor.distributions.first?.memberID, target, "and to the member the admin picked")
        XCTAssertTrue(rotator.rotations.isEmpty, "#495: a re-key is an ADD, never a rotation")
        XCTAssertNotNil(m.reKeyDone, "the admin is told it worked — nothing else on their screen changes")
        XCTAssertNil(m.reKeyFailure)
    }

    /// A failed re-key fails loud and does NOT claim success. The commonest real cause is the member
    /// not having published an identity key yet from their fresh install, which the copy names.
    func test_reKeyMember_failureIsLoud_andDoesNotReportSuccess() async {
        let api = FakeMembersApi()
        let distributor = FakeDistributor()
        distributor.result = .failure(NSError(domain: "test", code: 1))
        let m = model(selfID: UUID(), viewerIsAdmin: true, api: api, distributor: distributor)

        await m.reKeyMember(UUID())

        XCTAssertNotNil(m.reKeyFailure, "a failed re-key says so")
        XCTAssertNil(m.reKeyDone, "and must never also claim it worked")
    }

    /// Governance gate: a non-admin viewer cannot re-key anyone, and the attempt never reaches crypto.
    func test_reKeyMember_nonAdminViewer_isANoOp() async {
        let api = FakeMembersApi()
        let distributor = FakeDistributor()
        let m = model(selfID: UUID(), viewerIsAdmin: false, api: api, distributor: distributor)

        await m.reKeyMember(UUID())

        XCTAssertTrue(distributor.distributions.isEmpty, "non-admins have no governance affordance")
        XCTAssertNil(m.reKeyDone)
    }

    /// Never offered for your own row. Your own device heals from the vault (ADR-0019 Option B), and if
    /// it cannot you hold no current key to distribute — so the call would throw a cryptic error rather
    /// than do anything useful.
    func test_reKeyMember_selfRow_isANoOp() async {
        let api = FakeMembersApi()
        let distributor = FakeDistributor()
        let me = UUID()
        let m = model(selfID: me, viewerIsAdmin: true, api: api, distributor: distributor)

        await m.reKeyMember(me)

        XCTAssertTrue(distributor.distributions.isEmpty, "re-keying yourself is never the answer")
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

    func test_load_sortsAdminsThenPhotographersThenId() async {
        let api = FakeMembersApi()
        let plain = row("Plain", id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)
        let photographer = row("Cap", id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, canCapture: true)
        let admin = row("Admin", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, isAdmin: true)
        api.members = .success([plain, photographer, admin])
        let m = model(api: api)

        await m.load()

        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(members.map(\.name), ["Admin", "Cap", "Plain"], "admins first, then photographers, then the rest")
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

    // MARK: - Photography state derivation (ADR-0025 §6 / migration 0083)

    /// The happy triple: a grant reads `on`, an outstanding request reads `awaiting`, and a plain
    /// non-photographer reads `off`.
    func test_photographyState_mapsTheThreeOrdinaryCases() {
        XCTAssertEqual(ClickMembersModel.photographyState(canCapture: true, requestState: .approved), .on)
        XCTAssertEqual(ClickMembersModel.photographyState(canCapture: false, requestState: .requested), .awaiting)
        XCTAssertEqual(ClickMembersModel.photographyState(canCapture: false, requestState: .none), .off)
        XCTAssertEqual(ClickMembersModel.photographyState(canCapture: false, requestState: .declined), .off)
    }

    /// THE REJOINED-MEMBER CASE — the reason the derivation is a fall-through and not an enumeration of
    /// `{none, declined}`. `remove_member` (migration 0064) clears `can_capture` WITHOUT resetting
    /// `capture_request_state`, so a member who was removed and later rejoined genuinely carries
    /// `approved` with no grant. Enumerating would leave this row unmapped and the section would render
    /// NOTHING — a member who cannot find the control, with no error explaining why.
    func test_photographyState_approvedWithNoGrant_readsOff_notUnmapped() {
        XCTAssertEqual(
            ClickMembersModel.photographyState(canCapture: false, requestState: .approved), .off,
            "a removed-then-rejoined member carries 'approved' with no grant; they must still get an off toggle")
    }

    /// A self-grant that was later revoked lands in exactly the same shape, for the same reason.
    func test_photographyState_selfGrantedWithNoGrant_readsOff() {
        XCTAssertEqual(ClickMembersModel.photographyState(canCapture: false, requestState: .selfGranted), .off)
    }

    /// Awaiting renders the toggle OFF, never on. Rendering it on would claim a grant that does not
    /// exist — the surface shows what you may DO, not what you have ASKED to do.
    func test_photographyState_awaitingIsNotOn() {
        XCTAssertNotEqual(ClickMembersModel.photographyState(canCapture: false, requestState: .requested), .on)
    }

    /// An unrecognised wire value decodes to `.none` rather than throwing, so a device running against a
    /// server one migration AHEAD of it keeps rendering the members list. `self_granted` itself must
    /// decode properly, not fall into that bucket.
    func test_captureRequestState_decodesLeniently_butKnowsSelfGranted() throws {
        let decode: (String) throws -> CaptureRequestState = { raw in
            try JSONDecoder().decode(CaptureRequestState.self, from: Data("\"\(raw)\"".utf8))
        }
        XCTAssertEqual(try decode("self_granted"), .selfGranted)
        XCTAssertEqual(try decode("approved"), .approved)
        XCTAssertEqual(try decode("a_state_from_a_later_migration"), .none,
                       "an unknown state must not throw — that would blank the whole members list")
    }

    // MARK: - Relinquish (the member withdraws their OWN role)

    /// The self-scoped withdrawal: `can_capture` off and the request state back to `.none` (NOT
    /// `.declined` — they weren't turned down, and `.none` is what lets them ask again).
    func test_relinquish_flipsSelfOffAndResetsToNone() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: true)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.relinquish()

        XCTAssertEqual(api.relinquished.count, 1, "the self-scoped RPC was called exactly once")
        XCTAssertEqual(m.viewerMember?.canCapture, false)
        // Spelled with the EXPLICIT type: against an `Optional<CaptureRequestState>` a bare `.none`
        // resolves to `Optional.none` (i.e. nil), not to the enum case, so the assertion would compare
        // the wrong thing and fail on a correct implementation.
        XCTAssertEqual(m.viewerMember?.captureRequestState, CaptureRequestState.none,
                       "reset to none, not declined — nobody turned them down")
        XCTAssertNil(m.requestFailure)
    }

    /// A member needs NO admin rights to give up their own role — that is the whole point of the act.
    func test_relinquish_worksForANonAdminViewer() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: true)])
        let m = model(selfID: selfID, viewerIsAdmin: false, api: api)
        await m.load()

        await m.relinquish()

        XCTAssertEqual(api.relinquished.count, 1, "no admin gate stands between a member and the exit")
        XCTAssertEqual(m.viewerMember?.canCapture, false)
    }

    /// FAIL LOUD: a failed write reverts BOTH fields and says so. Leaving the row reading "not a
    /// photographer" would tell the viewer they had given up a biometric-processing capability they in
    /// fact still hold.
    func test_relinquish_failure_revertsBothFieldsAndSurfaces() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([ClickMemberRow(accountID: selfID, isAdmin: false, canCapture: true,
                                               memberNameCiphertextBase64: Data("Carl".utf8).base64EncodedString(),
                                               memberNameVersion: 1,
                                               captureRequestState: .approved)])
        api.relinquishResult = .failure(URLError(.notConnectedToInternet))
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.relinquish()

        XCTAssertEqual(m.viewerMember?.canCapture, true, "still a photographer — the write didn't land")
        XCTAssertEqual(m.viewerMember?.captureRequestState, .approved, "the prior state stamp is restored")
        XCTAssertNotNil(m.requestFailure, "no silent fallback")
    }

    /// Idempotent: a member who isn't a photographer has nothing to give up, and we don't call out.
    func test_relinquish_whenNotAPhotographer_doesNotCallApi() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: false)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.relinquish()

        XCTAssertTrue(api.relinquished.isEmpty)
    }

    // MARK: - Cancel a waiting request (the member takes their own asking back)

    /// A member with an outstanding request takes it back: the state returns to `none`, NOT `declined`
    /// — nobody turned them down, and `none` is what lets them ask again (ADR-0025 §6.5).
    func test_cancelCaptureRequest_clearsTheWaitingStateToNone() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([requestedRow(id: selfID)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.cancelCaptureRequest()

        XCTAssertEqual(api.cancelledRequests.count, 1, "the self-scoped RPC was called exactly once")
        // Spelled with the EXPLICIT type: against an `Optional<CaptureRequestState>` a bare `.none`
        // resolves to `Optional.none` (i.e. nil), not to the enum case.
        XCTAssertEqual(m.viewerMember?.captureRequestState, CaptureRequestState.none,
                       "back to none, not declined — nobody turned them down")
        XCTAssertNil(m.requestFailure)
    }

    /// THE REASON THIS IS A SEPARATE RPC FROM `relinquish`. A membership can hold a genuine grant AND a
    /// later outstanding request at once — `request_capture` gates only on the request state and does NOT
    /// require `can_capture == false`, so a grandfathered photographer who taps the request affordance
    /// lands exactly here. Cancelling must clear the REQUEST and leave the GRANT alone; clearing both
    /// would silently strip a capability the member still holds and still consents to.
    func test_cancelCaptureRequest_doesNotTouchAnExistingGrant() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([requestedRow(id: selfID, canCapture: true)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.cancelCaptureRequest()

        XCTAssertEqual(m.viewerMember?.canCapture, true,
                       "the grant they already hold survives — giving THAT up is relinquish, not cancel")
        XCTAssertEqual(m.viewerMember?.captureRequestState, CaptureRequestState.none,
                       "only the request is withdrawn")
    }

    /// FAIL LOUD: a failed write reverts the state and says so. Leaving the row reading "not waiting"
    /// would tell the viewer their request was gone when an admin can still see and approve it.
    func test_cancelCaptureRequest_failure_revertsAndSurfaces() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([requestedRow(id: selfID)])
        api.cancelRequestResult = .failure(URLError(.notConnectedToInternet))
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.cancelCaptureRequest()

        XCTAssertEqual(m.viewerMember?.captureRequestState, .requested,
                       "still waiting — the write didn't land")
        XCTAssertNotNil(m.requestFailure, "no silent fallback")
    }

    /// Idempotent: nothing outstanding means nothing to withdraw, and we don't call out.
    func test_cancelCaptureRequest_withNoOutstandingRequest_doesNotCallApi() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: false)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        await m.cancelCaptureRequest()

        XCTAssertTrue(api.cancelledRequests.isEmpty)
    }

    /// A member needs NO admin rights to take back their own asking — same rule as relinquishing.
    func test_cancelCaptureRequest_worksForANonAdminViewer() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([requestedRow(id: selfID)])
        let m = model(selfID: selfID, viewerIsAdmin: false, api: api)
        await m.load()

        await m.cancelCaptureRequest()

        XCTAssertEqual(api.cancelledRequests.count, 1, "no admin gate stands between a member and the exit")
    }

    /// THE APPROVE SCREEN MUST NOT CLAIM A GRANT THE SERVER DIDN'T MAKE. `approve_capture` grants only on
    /// an OUTSTANDING request, so against one the member has since cancelled it matches zero rows, grants
    /// nothing — and returns void WITHOUT erroring. The old unconditional optimistic flip therefore marked
    /// the member a granted Photographer on the admin's screen, misreporting a biometric-processing
    /// capability until the next load. Approving now re-reads the authoritative rows.
    func test_approveRequest_againstACancelledRequest_doesNotClaimAGrant() async {
        let api = FakeMembersApi()
        let adminID = UUID()
        let requesterID = UUID()
        // The server's truth AFTER the member cancelled: no grant, no outstanding request.
        api.members = .success([row("Admin", id: adminID, isAdmin: true),
                                row("Mo", id: requesterID, canCapture: false)])
        let m = model(selfID: adminID, viewerIsAdmin: true, api: api)
        await m.load()

        await m.approveRequest(requesterID)

        XCTAssertEqual(api.approvedRole, [requesterID], "we still call approve — we just don't trust it blind")
        guard case .loaded(let members) = m.state else { return XCTFail("expected loaded") }
        let requester = members.first { $0.accountID == requesterID }
        XCTAssertEqual(requester?.canCapture, false,
                       "the server granted nothing, so the screen must not show a Photographer")
        XCTAssertEqual(requester?.captureRequestState, CaptureRequestState.none,
                       "and it must not stamp `approved` over the member's own cancellation")
    }

    // MARK: - Self-grant (an admin grants the role to themselves, in one act)

    /// One atomic call — NOT request-then-approve — and it stamps `.selfGranted`, never `.approved`,
    /// so the audit trail can tell a self-grant from a member's request that an admin approved.
    func test_selfGrantCapture_adminFlipsOnAndStampsSelfGranted() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, isAdmin: true, canCapture: false)])
        let m = model(selfID: selfID, viewerIsAdmin: true, api: api)
        await m.load()

        await m.selfGrantCapture()

        XCTAssertEqual(api.selfGranted.count, 1, "one atomic call")
        XCTAssertTrue(api.requestedRole.isEmpty, "an admin never files a request with themselves")
        XCTAssertTrue(api.approvedRole.isEmpty, "and never approves themselves as a second step")
        XCTAssertEqual(m.viewerMember?.canCapture, true, "no waiting state for an admin")
        XCTAssertEqual(m.viewerMember?.captureRequestState, .selfGranted,
                       "distinct from .approved on purpose — the audit trail must tell them apart")
    }

    /// An admin who ASKED and was then promoted self-grants straight out of `.requested`, which is what
    /// clears them from their own approval queue.
    func test_selfGrantCapture_fromRequested_clearsTheOwnQueueState() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([ClickMemberRow(accountID: selfID, isAdmin: true, canCapture: false,
                                               memberNameCiphertextBase64: nil, memberNameVersion: nil,
                                               captureRequestState: .requested)])
        let m = model(selfID: selfID, viewerIsAdmin: true, api: api)
        await m.load()

        await m.selfGrantCapture()

        XCTAssertEqual(m.viewerMember?.captureRequestState, .selfGranted,
                       "a since-promoted admin stops seeing themselves in their own queue")
    }

    /// A non-admin never reaches the RPC from the model — the server raises for them, and the UI must
    /// not offer the edge in the first place.
    func test_selfGrantCapture_nonAdmin_doesNotCallApi() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: false)])
        let m = model(selfID: selfID, viewerIsAdmin: false, api: api)
        await m.load()

        await m.selfGrantCapture()

        XCTAssertTrue(api.selfGranted.isEmpty)
    }

    /// FAIL LOUD: a failed self-grant reverts to the prior state and surfaces.
    func test_selfGrantCapture_failure_revertsAndSurfaces() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([ClickMemberRow(accountID: selfID, isAdmin: true, canCapture: false,
                                               memberNameCiphertextBase64: nil, memberNameVersion: nil,
                                               captureRequestState: .declined)])
        api.selfGrantResult = .failure(URLError(.timedOut))
        let m = model(selfID: selfID, viewerIsAdmin: true, api: api)
        await m.load()

        await m.selfGrantCapture()

        XCTAssertEqual(m.viewerMember?.canCapture, false, "not a photographer — the write didn't land")
        XCTAssertEqual(m.viewerMember?.captureRequestState, .declined, "the prior state stamp is restored")
        XCTAssertNotNil(m.requestFailure, "no silent fallback")
    }

    // MARK: - Last-photographer warning

    /// The sole photographer is warned before switching off — nobody would be able to shoot under the
    /// Click. A warning, never a block.
    func test_viewerIsOnlyPhotographer_trueWhenSole() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: true),
                                row("Lauren", canCapture: false)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        XCTAssertTrue(m.viewerIsOnlyPhotographer)
    }

    /// With a second photographer in the Click there is nothing to warn about.
    func test_viewerIsOnlyPhotographer_falseWhenAnotherPhotographerExists() async {
        let api = FakeMembersApi()
        let selfID = UUID()
        api.members = .success([row("Carl", id: selfID, canCapture: true),
                                row("Lauren", canCapture: true)])
        let m = model(selfID: selfID, api: api)
        await m.load()

        XCTAssertFalse(m.viewerIsOnlyPhotographer)
    }

    /// Before the list loads we don't know, and we don't warn on a guess.
    func test_viewerIsOnlyPhotographer_falseBeforeLoad() {
        let m = model(selfID: UUID(), api: FakeMembersApi())
        XCTAssertFalse(m.viewerIsOnlyPhotographer)
    }
}
