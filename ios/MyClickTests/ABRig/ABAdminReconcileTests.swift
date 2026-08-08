import XCTest
@testable import MyClick

/// One fake for BOTH convergence passes. `members` is a `var` because the member pass RE-READS after its
/// write — that re-read is the pass's verdict, and a fake that could not change between the two reads
/// could not model the two things the re-read exists to catch: a stale first read, and a write that did
/// not land.
private final class FakeMembershipSeam: ABMembershipSeam, @unchecked Sendable {
    var pending: [PendingMemberRow]
    var members: [ClickMemberRow]
    /// What `listClickMembers` returns from its SECOND call onwards, when set. The member pass reads,
    /// writes, then reads again; this is how a test says "the server looked like THIS afterwards".
    var membersAfterWrite: [ClickMemberRow]?
    /// Set to make `requestCapture` throw — modelling the server-side raise that `request_capture` now
    /// issues on a stamp that already asserts a grant.
    var requestCaptureError: Error?
    private(set) var listCalls = 0
    private(set) var admitted: [UUID] = []
    private(set) var approvedCapture: [UUID] = []
    private(set) var requestedCapture: [UUID] = []
    private(set) var selfGranted: [UUID] = []
    init(pending: [PendingMemberRow], members: [ClickMemberRow]) {
        self.pending = pending; self.members = members
    }
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] { pending }
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        admitted.append(accountID); pending.removeAll { $0.accountID == accountID }
    }
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] {
        listCalls += 1
        if listCalls > 1, let after = membersAfterWrite { return after }
        return members
    }
    func approveCapture(clickID: UUID, accountID: UUID) async throws { approvedCapture.append(accountID) }
    func requestCapture(clickID: UUID) async throws {
        requestedCapture.append(clickID)
        if let requestCaptureError { throw requestCaptureError }
    }
    func selfGrantCapture(clickID: UUID) async throws { selfGranted.append(clickID) }
}

private final class FakeDistributor: GroupKeyDistributing, @unchecked Sendable {
    private(set) var distributed: [UUID] = []
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        distributed.append(newMemberID)
    }
}

/// A membership row at an exact `(canCapture, captureRequestState)` pair. The memberwise init's two name
/// fields (`let ...?`, no default) are explicit `nil`, exactly as every other `ClickMemberRow`
/// test-fixture in the repo constructs a row.
private func memberRow(_ id: UUID, canCapture: Bool, stamp: CaptureRequestState,
                       isAdmin: Bool = false) -> ClickMemberRow {
    ClickMemberRow(accountID: id, isAdmin: isAdmin, canCapture: canCapture,
                   memberNameCiphertextBase64: nil, memberNameVersion: nil,
                   captureRequestState: stamp)
}

final class ABAdminReconcileTests: XCTestCase {

    // MARK: - The admin pass

    func test_admitsPendingKeyFirst_thenApprovesRequestedCapture() async throws {
        let click = UUID(), admin = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [PendingMemberRow(accountID: b, joinedAt: Date())],
            members: [memberRow(admin, canCapture: true, stamp: .approved, isAdmin: true),
                      memberRow(b, canCapture: false, stamp: .requested)])
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, accountID: admin, seam: seam, distributor: dist)
        XCTAssertEqual(dist.distributed, [b], "group key must be distributed before admit")
        XCTAssertEqual(seam.admitted, [b])
        XCTAssertEqual(seam.approvedCapture, [b])
        XCTAssertTrue(seam.selfGranted.isEmpty, "the admin's own row is settled — no self-heal")
    }

    func test_settledWorld_isANoOp() async throws {
        let click = UUID(), admin = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [memberRow(admin, canCapture: true, stamp: .approved, isAdmin: true),
                      memberRow(b, canCapture: true, stamp: .approved)])
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, accountID: admin, seam: seam, distributor: dist)
        XCTAssertTrue(dist.distributed.isEmpty)
        XCTAssertTrue(seam.admitted.isEmpty)
        XCTAssertTrue(seam.approvedCapture.isEmpty)
        XCTAssertTrue(seam.selfGranted.isEmpty)
    }

    /// THE DROPPED `!canCapture` PRE-FILTER. `(can_capture = true, 'requested')` is legitimately
    /// reachable — `request_capture` does not require `can_capture = false`, and
    /// `cancel_capture_request`'s own comment says so. The old filter excluded exactly that shape, which
    /// then stayed stamped 'requested' forever: the admin's pending-request queue never emptied on a
    /// world the rig was calling settled. `approve_capture` is state-stamped on 'requested' server-side,
    /// so the client filter could only ever be wrong.
    func test_admin_approvesAGrantedButStillRequestedMember() async throws {
        let click = UUID(), admin = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [memberRow(admin, canCapture: true, stamp: .approved, isAdmin: true),
                      memberRow(b, canCapture: true, stamp: .requested)])
        try await ABMembershipReconcile.admin(clickID: click, accountID: admin,
                                              seam: seam, distributor: FakeDistributor())
        XCTAssertEqual(seam.approvedCapture, [b], "the outstanding stamp must be settled, grant or no grant")
    }

    /// THE ASYMMETRIC ESCAPE. `self_grant_capture` is the only RPC that moves a membership out of
    /// `(can_capture = false, approved/self_granted)` — it is gated on `can_capture = false` and ignores
    /// the stamp entirely — and it is admin-gated AND self-scoped, so it reaches this row and no other.
    /// The admin can therefore clear its OWN dead end in the same pass that finds it, with no operator.
    func test_admin_selfHealsItsOwnWedgedGrant() async throws {
        let click = UUID(), admin = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [memberRow(admin, canCapture: false, stamp: .selfGranted, isAdmin: true)])
        try await ABMembershipReconcile.admin(clickID: click, accountID: admin,
                                              seam: seam, distributor: FakeDistributor())
        XCTAssertEqual(seam.selfGranted, [click])
    }

    /// A PEER in the same dead end is UNREACHABLE — no RPC either side holds clears it — so it is a stop,
    /// not a retry. But the recoverable work still lands FIRST: the throw is last on purpose, so the pass
    /// that reports the bad world has still admitted and approved everyone it could.
    func test_admin_wedgedPeer_approvesTheOthersThenThrows() async throws {
        let click = UUID(), admin = UUID(), ok = UUID(), stuck = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [memberRow(admin, canCapture: true, stamp: .approved, isAdmin: true),
                      memberRow(ok, canCapture: false, stamp: .requested),
                      memberRow(stuck, canCapture: false, stamp: .approved)])
        do {
            try await ABMembershipReconcile.admin(clickID: click, accountID: admin,
                                                  seam: seam, distributor: FakeDistributor())
            XCTFail("a wedged peer must fail loud, never loop")
        } catch let error as ABMembershipReconcile.ConvergenceError {
            guard case .peerCaptureGrantWedged(_, let ids) = error else {
                return XCTFail("expected peerCaptureGrantWedged, got \(error)")
            }
            XCTAssertEqual(ids, [stuck])
            XCTAssertTrue(error.description.contains("LEAVE and re-join"),
                          "the message must name the operator remedy, not just the shape")
        }
        XCTAssertEqual(seam.approvedCapture, [ok],
                       "the recoverable work lands on the same pass that reports the bad world")
    }

    // MARK: - The member pass

    /// THE CONVERGENCE BUG. The old gate was `!me.canCapture, me.captureRequestState == .none` — NARROWER
    /// than the RPC it guarded, because `request_capture` moves out of BOTH 'none' and 'declined'. A
    /// declined member therefore never re-asked, the admin reconcile had nothing to approve, and the
    /// five-pass loop spun forever at `can_capture = false`.
    func test_member_requestsFromDeclined() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(pending: [], members: [memberRow(b, canCapture: false, stamp: .declined)])
        seam.membersAfterWrite = [memberRow(b, canCapture: false, stamp: .requested)]
        try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
        XCTAssertEqual(seam.requestedCapture, [click])
    }

    /// THE SNAPSHOT HALF of the same bug: the row was read at the top of the pass and the admin sim may
    /// already have moved it. Gating an idempotent, server-stamped write on a stale advisory read can only
    /// ever be wrong — there was never anything to protect.
    func test_member_stampPreFilterIsGone_soAStaleReadCannotSuppressTheWrite() async throws {
        let click = UUID(), b = UUID()
        // The first read is STALE (it still shows a granted stamp with no grant); the server has since
        // been repaired, and the write lands.
        let seam = FakeMembershipSeam(pending: [], members: [memberRow(b, canCapture: false, stamp: .approved)])
        seam.membersAfterWrite = [memberRow(b, canCapture: false, stamp: .requested)]
        try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
        XCTAssertEqual(seam.requestedCapture, [click], "the database decides, not the cached stamp")
    }

    /// An OUTSTANDING request is a no-op server-side, and that is a verdict rather than a failure: the
    /// admin reconcile approves it next pass.
    func test_member_outstandingRequest_isANoOpVerdict() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(pending: [], members: [memberRow(b, canCapture: false, stamp: .requested)])
        seam.membersAfterWrite = [memberRow(b, canCapture: false, stamp: .requested)]
        try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
        XCTAssertEqual(seam.requestedCapture, [click], "the server no-ops; the client does not pre-judge it")
    }

    /// TERMINAL is `can_capture = true` and nothing else — the stamp beside it is advisory.
    func test_member_settled_isANoOp() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(pending: [], members: [memberRow(b, canCapture: true, stamp: .approved)])
        try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
        XCTAssertTrue(seam.requestedCapture.isEmpty)
        XCTAssertEqual(seam.listCalls, 1, "a settled member needs no verification read")
    }

    /// NOT ADMITTED YET is a legitimate "not yet", not an error: `list_click_members` is
    /// `state = 'active'`-filtered and `is_member`-gated, so a PENDING membership reads zero rows.
    func test_member_notAdmittedYet_waitsQuietly() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(pending: [], members: [])
        try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
        XCTAssertTrue(seam.requestedCapture.isEmpty)
    }

    /// THE DEAD END, on the member's own row. Every member-callable RPC no-ops here and every
    /// admin-callable one does too, so this must STOP rather than loop.
    func test_member_wedged_throwsWithTheRemedy() async throws {
        let click = UUID(), b = UUID()
        let wedged = memberRow(b, canCapture: false, stamp: .approved)
        let seam = FakeMembershipSeam(pending: [], members: [wedged])
        seam.membersAfterWrite = [wedged]
        do {
            try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
            XCTFail("a wedged grant must fail loud, never loop")
        } catch let error as ABMembershipReconcile.ConvergenceError {
            guard case .captureGrantWedged(_, _, let stamp) = error else {
                return XCTFail("expected captureGrantWedged, got \(error)")
            }
            XCTAssertEqual(stamp, .approved)
            XCTAssertTrue(error.description.contains("LEAVE and re-join"))
        }
    }

    /// THE RAISE FROM `request_capture` MUST NOT REPLACE THE DIAGNOSIS. The RPC now raises on a stamp that
    /// already asserts a grant, so a wedged member's write throws — and letting that propagate would swap
    /// this pass's named error, with its operator remedy, for a stringly PostgREST message. The re-read is
    /// the verdict; the throw is only evidence.
    func test_member_wedged_stillReportsTheWedge_evenWhenTheRpcRaises() async throws {
        let click = UUID(), b = UUID()
        let wedged = memberRow(b, canCapture: false, stamp: .selfGranted)
        let seam = FakeMembershipSeam(pending: [], members: [wedged])
        seam.membersAfterWrite = [wedged]
        seam.requestCaptureError = URLError(.badServerResponse)
        do {
            try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
            XCTFail("expected the wedge to be reported")
        } catch let error as ABMembershipReconcile.ConvergenceError {
            guard case .captureGrantWedged(_, _, let stamp) = error else {
                return XCTFail("expected captureGrantWedged, got \(error)")
            }
            XCTAssertEqual(stamp, .selfGranted)
        }
    }

    /// A write that did NOT land, reported as such — and the swallowed error carried through verbatim, so
    /// nothing is lost. 'none' is unreachable after a successful `request_capture` on an ACTIVE member,
    /// which is exactly what makes this diagnosis safe to state.
    func test_member_writeNeverLanded_throwsAndKeepsTheUnderlyingError() async throws {
        let click = UUID(), b = UUID()
        let untouched = memberRow(b, canCapture: false, stamp: .none)
        let seam = FakeMembershipSeam(pending: [], members: [untouched])
        seam.membersAfterWrite = [untouched]
        seam.requestCaptureError = URLError(.notConnectedToInternet)
        do {
            try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
            XCTFail("a request that never landed must fail loud")
        } catch let error as ABMembershipReconcile.ConvergenceError {
            guard case .captureRequestDidNotLand(_, _, let underlying) = error else {
                return XCTFail("expected captureRequestDidNotLand, got \(error)")
            }
            XCTAssertNotNil(underlying, "the swallowed error is evidence and must survive")
            XCTAssertTrue(error.description.contains("Underlying error"))
        }
    }

    /// Removed mid-pass. The world is not settled and must not be reported as such.
    func test_member_rowVanishedMidPass_throws() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(pending: [], members: [memberRow(b, canCapture: false, stamp: .none)])
        seam.membersAfterWrite = []
        do {
            try await ABMembershipReconcile.member(clickID: click, accountID: b, seam: seam)
            XCTFail("a vanished membership must fail loud")
        } catch let error as ABMembershipReconcile.ConvergenceError {
            guard case .memberRowVanished = error else {
                return XCTFail("expected memberRowVanished, got \(error)")
            }
        }
    }
}
