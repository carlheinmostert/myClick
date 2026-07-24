import XCTest
@testable import MyClick

private final class FakeMembershipSeam: ABMembershipSeam, @unchecked Sendable {
    var pending: [PendingMemberRow]
    var members: [ClickMemberRow]
    private(set) var admitted: [UUID] = []
    private(set) var approvedCapture: [UUID] = []
    init(pending: [PendingMemberRow], members: [ClickMemberRow]) {
        self.pending = pending; self.members = members
    }
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] { pending }
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        admitted.append(accountID); pending.removeAll { $0.accountID == accountID }
    }
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] { members }
    func approveCapture(clickID: UUID, accountID: UUID) async throws { approvedCapture.append(accountID) }
}

private final class FakeDistributor: GroupKeyDistributing, @unchecked Sendable {
    private(set) var distributed: [UUID] = []
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        distributed.append(newMemberID)
    }
}

final class ABAdminReconcileTests: XCTestCase {
    func test_admitsPendingKeyFirst_thenApprovesRequestedCapture() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [PendingMemberRow(accountID: b, joinedAt: Date())],
            // memberwise init: the two name fields (`let ...?`, no default) are explicit `nil`, exactly as
            // every other ClickMemberRow test-fixture in the repo constructs a row (captureRequestState is
            // the defaulted field the reconcile keys on).
            members: [ClickMemberRow(accountID: b, isAdmin: false, canCapture: false,
                                     memberNameCiphertextBase64: nil, memberNameVersion: nil,
                                     captureRequestState: .requested)])
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, seam: seam, distributor: dist)
        XCTAssertEqual(dist.distributed, [b], "group key must be distributed before admit")
        XCTAssertEqual(seam.admitted, [b])
        XCTAssertEqual(seam.approvedCapture, [b])
    }

    func test_settledWorld_isANoOp() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [ClickMemberRow(accountID: b, isAdmin: false, canCapture: true,
                                     memberNameCiphertextBase64: nil, memberNameVersion: nil,
                                     captureRequestState: .approved)])
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, seam: seam, distributor: dist)
        XCTAssertTrue(dist.distributed.isEmpty)
        XCTAssertTrue(seam.admitted.isEmpty)
        XCTAssertTrue(seam.approvedCapture.isEmpty)
    }
}
