import XCTest
@testable import MyClick

private final class FakeInvitesApi: InvitesApi, @unchecked Sendable {
    var peek: Result<PeekInviteRow?, Error> = .success(nil)
    var join: Result<UUID, Error> = .success(UUID())
    private(set) var joinCalled = false
    /// Records a server-blind pending-name write (migration 0027) so tests can assert it was attempted.
    private(set) var pendingNameWrites: [(token: String, ciphertextBase64: String)] = []
    func peekInvite(token: String) async throws -> PeekInviteRow? { try peek.get() }
    func joinClick(inviteToken: String) async throws -> UUID { joinCalled = true; return try join.get() }
    func setPendingName(inviteToken: String, nameCiphertextBase64: String) async throws {
        pendingNameWrites.append((inviteToken, nameCiphertextBase64))
    }
}

@MainActor
final class JoinViewModelTests: XCTestCase {
    /// The previewer is NOT a member and not entitled to the name (migration 0024), so the read returns
    /// ONLY the DERIVED non-PII id-stub placeholder — never a real name, never ciphertext. The model
    /// carries the PLACEHOLDER in `.preview` / `.joined`.
    private func preview() -> PeekInviteRow {
        PeekInviteRow(clickID: UUID(), clickNamePlaceholder: "Click 0001",
                      clickCategory: .school, memberCount: 12)
    }

    func test_load_signedOut_asksForSignIn_doesNotPeek() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { false })
        await m.load()
        guard case .needsSignIn = m.state else { return XCTFail("expected needsSignIn, got \(m.state)") }
    }

    func test_load_signedIn_validInvite_showsPreview() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        guard case .preview(let row) = m.state else { return XCTFail("expected preview") }
        XCTAssertEqual(row.clickNamePlaceholder, "Click 0001", "the previewer sees the non-PII placeholder, not the real name")
    }

    func test_load_invalidInvite_showsInvalid() async {
        let api = FakeInvitesApi(); api.peek = .success(nil) // peek returns nil = invalid
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        guard case .invalid = m.state else { return XCTFail("expected invalid") }
    }

    func test_join_success_confirms() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        await m.join()
        XCTAssertTrue(api.joinCalled)
        guard case .joined(let name) = m.state else { return XCTFail("expected joined") }
        XCTAssertEqual(name, "Click 0001", "joined carries the placeholder (the previewer can't decrypt the real name yet)")
    }

    func test_join_failure_failsLoud() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        api.join = .failure(URLError(.notConnectedToInternet))
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load(); await m.join()
        guard case .error = m.state else { return XCTFail("expected error") }
    }
}
