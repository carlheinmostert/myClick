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

    // MARK: - Link-carried names (server-blind preview)

    /// The link-carried Click + inviter names are exposed for the preview copy and are NOT taken from
    /// the server (peek still only returns the id-stub placeholder).
    func test_linkNames_areCarriedFromInit() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", clickName: "Greenfield 3B", inviterName: "Cat",
                              api: api, isSignedIn: { true })
        XCTAssertEqual(m.linkClickName, "Greenfield 3B")
        XCTAssertEqual(m.linkInviterName, "Cat")
        await m.load()
        guard case .preview(let row) = m.state else { return XCTFail("expected preview") }
        XCTAssertEqual(row.clickNamePlaceholder, "Click 0001", "the server still returns only the placeholder")
    }

    /// With a link Click name, the joined confirmation names the real Click (not the id-stub).
    func test_joined_prefersLinkClickName() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", clickName: "Greenfield 3B", api: api, isSignedIn: { true })
        await m.load(); await m.join()
        guard case .joined(let name) = m.state else { return XCTFail("expected joined") }
        XCTAssertEqual(name, "Greenfield 3B", "joined prefers the link-carried name over the placeholder")
    }

    /// An old token-only link leaves the names nil and the joined confirmation falls back to the
    /// server's id-stub placeholder.
    func test_joined_withoutLinkName_fallsBackToPlaceholder() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        XCTAssertNil(m.linkClickName)
        await m.load(); await m.join()
        guard case .joined(let name) = m.state else { return XCTFail("expected joined") }
        XCTAssertEqual(name, "Click 0001")
    }

    // MARK: - ITEM 1 — stash the link-carried Click name for the pending row

    /// On a successful join via a NAMED link, the link-carried Click name is stashed locally, keyed by the
    /// JOINED Click id (`api.join`'s return), so the "Awaiting approval" row in the Clicks list can show
    /// the real name. Server-blind — the name came from the link, never the server.
    func test_join_stashesLinkClickName_keyedByJoinedClickID() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let joinedID = UUID()
        api.join = .success(joinedID)
        var stashed: [(name: String, clickID: UUID)] = []
        let m = JoinViewModel(token: "t", clickName: "Greenfield 3B", api: api, isSignedIn: { true },
                              stashPendingClickName: { name, clickID in stashed.append((name, clickID)) })
        await m.load(); await m.join()
        XCTAssertEqual(stashed.count, 1, "the link name is stashed once on a successful join")
        XCTAssertEqual(stashed.first?.name, "Greenfield 3B")
        XCTAssertEqual(stashed.first?.clickID, joinedID, "stashed under the joined Click id, not the token")
    }

    /// An old token-only link (no link Click name) stashes NOTHING — the pending row keeps the id-stub.
    func test_join_withoutLinkName_stashesNothing() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        var stashed: [(name: String, clickID: UUID)] = []
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true },
                              stashPendingClickName: { name, clickID in stashed.append((name, clickID)) })
        await m.load(); await m.join()
        XCTAssertTrue(stashed.isEmpty, "no link name → nothing stashed (the row falls back to the id-stub)")
    }

    /// A FAILED join stashes nothing (there is no pending membership to name).
    func test_join_failure_stashesNothing() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        api.join = .failure(URLError(.notConnectedToInternet))
        var stashed: [(name: String, clickID: UUID)] = []
        let m = JoinViewModel(token: "t", clickName: "Greenfield 3B", api: api, isSignedIn: { true },
                              stashPendingClickName: { name, clickID in stashed.append((name, clickID)) })
        await m.load(); await m.join()
        XCTAssertTrue(stashed.isEmpty, "a failed join leaves no membership to name")
    }
}

@MainActor
final class JoinViewPreviewTitleTests: XCTestCase {
    /// Both names present -> "join <Click>, invited by <inviter>".
    func test_previewTitle_bothNames() {
        let t = JoinView.previewTitle(clickName: "Greenfield 3B", inviterName: "Cat", category: .school)
        XCTAssertEqual(t, "You've been invited to join Greenfield 3B, invited by Cat.")
    }

    /// Click name only -> names the Click, no inviter clause.
    func test_previewTitle_clickNameOnly() {
        let t = JoinView.previewTitle(clickName: "Greenfield 3B", inviterName: nil, category: .school)
        XCTAssertEqual(t, "You've been invited to join Greenfield 3B.")
    }

    /// No link name -> falls back to the honest, name-free, kind-framed copy.
    func test_previewTitle_noName_fallsBackToKind() {
        let t = JoinView.previewTitle(clickName: nil, inviterName: nil, category: .peer)
        XCTAssertEqual(t, "You've been invited to a peer Click. You'll see its name once you're in.")
    }

    /// The category -> user-facing phrase mapping, pinned DIRECTLY, every case. `previewTitle`'s name-free fallback
    /// is `kindPhrase`'s only caller, and it reached just ONE case (`.school`) incidentally — through a test whose
    /// real subject was the blank-input guard — so AF29's rename landed as a confusing failure over there while
    /// `.family` went uncovered entirely. The terminology is a deliberate rule, so it gets a test that says so:
    /// `.school` reads "organization", never "school" (a school is only one kind of organization running a Click).
    func test_kindPhrase_mapsEachCategoryToItsUserFacingPhrase() {
        XCTAssertEqual(JoinView.kindPhrase(.family), "a family Click")
        XCTAssertEqual(JoinView.kindPhrase(.school), "an organization Click",
                       "user copy frames the institutional category as an organization, never a school (AF29)")
        XCTAssertEqual(JoinView.kindPhrase(.peer), "a peer Click")
    }

    /// A blank/whitespace link value fails closed to the name-free form — never "join ." or "by .".
    /// Reads the kind phrase back off `kindPhrase` instead of restating it: the subject here is the blank-input
    /// GUARD, not the wording, so re-spelling the copy only re-arms the trap AF29 sprang — a terminology change
    /// belongs to `test_kindPhrase_mapsEachCategoryToItsUserFacingPhrase` above, which exists to catch it.
    func test_previewTitle_blankNamesFailClosed() {
        let t = JoinView.previewTitle(clickName: "   ", inviterName: "  ", category: .school)
        XCTAssertEqual(t, "You've been invited to \(JoinView.kindPhrase(.school)). You'll see its name once you're in.")
    }

    /// A real Click name with a blank inviter drops only the inviter clause.
    func test_previewTitle_blankInviterDropsClause() {
        let t = JoinView.previewTitle(clickName: "Greenfield 3B", inviterName: "   ", category: .school)
        XCTAssertEqual(t, "You've been invited to join Greenfield 3B.")
    }
}
