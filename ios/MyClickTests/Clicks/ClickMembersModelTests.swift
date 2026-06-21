import XCTest
@testable import MyClick

/// A fake `ClickMembersApi` recording setAdmin / removeMember calls so the tests can assert the
/// list → decrypt → admin-toggle behaviour and that a failure leaves the flag unchanged.
private final class FakeMembersApi: ClickMembersApi, @unchecked Sendable {
    var members: Result<[ClickMemberRow], Error> = .success([])
    var setAdminResult: Result<Void, Error> = .success(())
    private(set) var setAdminCalls: [(accountID: UUID, isAdmin: Bool)] = []
    private(set) var removed: [UUID] = []

    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] { try members.get() }
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws {
        setAdminCalls.append((accountID, isAdmin)); try setAdminResult.get()
    }
    func removeMember(clickID: UUID, accountID: UUID) async throws { removed.append(accountID) }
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
    private func model(selfID: UUID? = nil, viewerIsAdmin: Bool = false, api: ClickMembersApi) -> ClickMembersModel {
        ClickMembersModel(clickID: UUID(), selfAccountID: selfID, viewerIsAdmin: viewerIsAdmin, api: api, decryptName: { r in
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
}
