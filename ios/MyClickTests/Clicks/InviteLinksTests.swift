import XCTest
@testable import MyClick

final class InviteLinksTests: XCTestCase {
    /// The app's own registered custom URL scheme, the same one `InviteLinks` builds + parses the
    /// custom-scheme link against. Resolved from the running (test-host) bundle so these tests pass
    /// under whichever flavour hosts them — `myclickdev` for the Debug/.dev host, `myclick` for a
    /// Release host. The https universal-link path is flavour-independent and keeps its literals.
    private let scheme = Bundle.appURLScheme

    func test_joinURL_roundTripsTheToken() {
        let token = "11111111-1111-1111-1111-111111111111"
        let url = InviteLinks.joinURL(token: token)
        XCTAssertEqual(url.scheme, scheme)
        XCTAssertEqual(url.host, "join")
        XCTAssertEqual(InviteLinks.token(from: url), token)
    }

    /// The generated custom-scheme invite link uses the app's REGISTERED scheme, not a hardcoded
    /// `myclick`. This is the flavour-isolation guarantee: a .dev build mints `myclickdev://join?…`,
    /// a prod build `myclick://join?…`, so a tester's invite re-opens the same flavour they shared from.
    func test_joinURL_usesRegisteredScheme() {
        let url = InviteLinks.joinURL(token: "tok")
        XCTAssertEqual(url.scheme, Bundle.appURLScheme)
        XCTAssertTrue(url.absoluteString.hasPrefix("\(Bundle.appURLScheme)://join"))
        // And the parser round-trips a link the app itself minted.
        XCTAssertEqual(InviteLinks.token(from: url), "tok")
    }

    func test_token_rejectsWrongHostAndScheme() {
        XCTAssertNil(InviteLinks.token(from: URL(string: "\(scheme)://login-callback?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "https://join?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "\(scheme)://join")!)) // no code
    }

    /// FIX 3 — the shared message now carries a single UNIVERSAL link (the OS routes it to the app when
    /// installed, to the website otherwise), not the custom-scheme link. The Click name is in the copy
    /// and embedded in the link; the link is an `https://myclick.camera/join` URL.
    func test_shareMessage_carriesTheUniversalLink() {
        let token = "22222222-2222-2222-2222-222222222222"
        let msg = InviteLinks.shareMessage(token: token, clickName: "Greenfield 3B")
        XCTAssertTrue(msg.contains("Greenfield 3B"))
        XCTAssertTrue(msg.contains("https://myclick.camera/join?code=\(token)"))
        XCTAssertFalse(msg.contains("myclick://"), "the shared link is the universal link, not the custom scheme")
    }

    // MARK: - Link-carried names (server-blind preview)

    /// Build -> parse round-trips the Click name and inviter name carried in the link.
    func test_context_roundTripsBothNames() {
        let url = InviteLinks.joinURL(token: "tok", clickName: "Greenfield 3B", inviterName: "Cat Hermida")
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "tok")
        XCTAssertEqual(ctx?.clickName, "Greenfield 3B")
        XCTAssertEqual(ctx?.inviterName, "Cat Hermida")
    }

    /// Names with spaces, punctuation, emoji, and non-Latin scripts survive the base64url round-trip
    /// (the reason we encode rather than rely on raw query values).
    func test_context_roundTripsSpacesAndUnicode() {
        let click = "Saturday football — under-9s & friends"
        let inviter = "Zoë Müller 中文 😀"
        let url = InviteLinks.joinURL(token: "t", clickName: click, inviterName: inviter)
        // The raw URL must not carry the cleartext name as a visible query value.
        XCTAssertFalse(url.absoluteString.contains("Zoë"))
        XCTAssertFalse(url.absoluteString.contains("中文"))
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.clickName, click)
        XCTAssertEqual(ctx?.inviterName, inviter)
    }

    /// An old token-only link still parses; the names come back nil (the fallback path).
    func test_context_missingNameParams_fallsBackToNil() {
        let url = URL(string: "\(scheme)://join?code=abc")!
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "abc")
        XCTAssertNil(ctx?.clickName)
        XCTAssertNil(ctx?.inviterName)
    }

    /// A link may carry the Click name but not the inviter (inviter chose not to name themselves).
    func test_context_clickNameOnly() {
        let url = InviteLinks.joinURL(token: "t", clickName: "Greenfield 3B", inviterName: nil)
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.clickName, "Greenfield 3B")
        XCTAssertNil(ctx?.inviterName)
    }

    /// A malformed (non-base64url) name param decodes to nil rather than surfacing garbage — fail-soft,
    /// the preview then shows its name-free copy. The token still parses.
    func test_context_malformedNameParam_decodesToNil() {
        let url = URL(string: "\(scheme)://join?code=abc&c=%%%not-base64%%%")!
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "abc")
        XCTAssertNil(ctx?.clickName)
    }

    /// `context(from:)` rejects non-join URLs exactly as `token(from:)` does — including a
    /// FOREIGN scheme (`https` that isn't the universal-link host/path) and a foreign custom scheme
    /// (the OTHER flavour's), since each flavour parses only custom-scheme links carrying its own
    /// registered scheme.
    func test_context_rejectsWrongHostAndScheme() {
        XCTAssertNil(InviteLinks.context(from: URL(string: "\(scheme)://login-callback?code=abc")!))
        XCTAssertNil(InviteLinks.context(from: URL(string: "https://join?code=abc")!))
        XCTAssertNil(InviteLinks.context(from: URL(string: "\(scheme)://join")!))
        // The opposite flavour's custom scheme is rejected (a prod-host bundle rejects a dev link and vice-versa).
        let otherScheme = scheme == "myclick" ? "myclickdev" : "myclick"
        XCTAssertNil(InviteLinks.context(from: URL(string: "\(otherScheme)://join?code=abc")!))
    }

    /// The shared message embeds the Click name + inviter name in the UNIVERSAL link, and the link
    /// parses back to both — the full inviter-side build path the share sheet uses (FIX 3).
    func test_shareMessage_linkCarriesBothNames() {
        let token = "33333333-3333-3333-3333-333333333333"
        let msg = InviteLinks.shareMessage(token: token, clickName: "Greenfield 3B", inviterName: "Cat")
        // Pull the universal join URL back out of the message and re-parse it.
        let webURL = InviteLinks.webJoinURL(token: token, clickName: "Greenfield 3B", inviterName: "Cat")
        XCTAssertTrue(msg.contains(webURL.absoluteString))
        let ctx = InviteLinks.context(from: webURL)
        XCTAssertEqual(ctx?.clickName, "Greenfield 3B")
        XCTAssertEqual(ctx?.inviterName, "Cat")
    }

    // MARK: - FIX 3 — universal-link (https) parse + generate

    /// THE FIX 3 SEAM. A universal link opened from Safari (`https://myclick.camera/join?…`) parses to
    /// the SAME context as the native deep-link — token + the link-carried Click + inviter names — so the
    /// `.onContinueUserActivity` handler can populate `JoinViewModel.linkClickName` and stash it for the
    /// pending "Waiting to join" row. Before the fix, `context(from:)` rejected the https scheme, so the
    /// universal-link path carried no name and the row fell back to the id-stub.
    func test_context_acceptsUniversalLink_andCarriesNames() {
        let url = InviteLinks.webJoinURL(token: "tok", clickName: "Greenfield 3B", inviterName: "Cat")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "myclick.camera")
        XCTAssertEqual(url.path, "/join")
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "tok")
        XCTAssertEqual(ctx?.clickName, "Greenfield 3B", "the universal-link path names the Click, exactly as the native path")
        XCTAssertEqual(ctx?.inviterName, "Cat")
    }

    /// The universal-link parse is byte-identical to the scheme parse — a hand-built https link (the shape
    /// the web `/join` page hands the app) round-trips the token + base64url name params the same way.
    func test_context_universalLink_handBuilt_parses() {
        let enc = InviteLinks.base64urlEncode("Saturday football")!
        let url = URL(string: "https://myclick.camera/join?code=abc&c=\(enc)")!
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "abc")
        XCTAssertEqual(ctx?.clickName, "Saturday football")
        XCTAssertNil(ctx?.inviterName)
    }

    /// The universal-link generator does not leak cleartext names into the visible URL (same base64url
    /// guarantee as the scheme builder).
    func test_webJoinURL_doesNotLeakCleartextNames() {
        let url = InviteLinks.webJoinURL(token: "t", clickName: "Zoë 中文", inviterName: "Müller")
        XCTAssertFalse(url.absoluteString.contains("Zoë"))
        XCTAssertFalse(url.absoluteString.contains("中文"))
        XCTAssertFalse(url.absoluteString.contains("Müller"))
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.clickName, "Zoë 中文")
        XCTAssertEqual(ctx?.inviterName, "Müller")
    }

    /// A wrong https host/path is NOT a join link (fail-closed — only `myclick.camera/join` is ours).
    func test_context_rejectsWrongHttpsHostOrPath() {
        XCTAssertNil(InviteLinks.context(from: URL(string: "https://evil.example.com/join?code=abc")!))
        XCTAssertNil(InviteLinks.context(from: URL(string: "https://myclick.camera/elsewhere?code=abc")!))
    }

    // MARK: - base64url primitive

    func test_base64url_roundTrip() {
        for s in ["", "a", "Greenfield 3B", "Zoë 中文 😀 ~!@#$%^&*()_+"] {
            let enc = InviteLinks.base64urlEncode(s)
            XCTAssertNotNil(enc)
            XCTAssertFalse(enc!.contains("+"))
            XCTAssertFalse(enc!.contains("/"))
            XCTAssertFalse(enc!.contains("="))
            XCTAssertEqual(InviteLinks.base64urlDecode(enc!), s)
        }
    }

    func test_base64urlDecode_rejectsGarbage() {
        XCTAssertNil(InviteLinks.base64urlDecode("%%%"))
    }
}
