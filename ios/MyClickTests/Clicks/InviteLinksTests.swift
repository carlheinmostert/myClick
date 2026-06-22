import XCTest
@testable import MyClick

final class InviteLinksTests: XCTestCase {
    func test_joinURL_roundTripsTheToken() {
        let token = "11111111-1111-1111-1111-111111111111"
        let url = InviteLinks.joinURL(token: token)
        XCTAssertEqual(url.scheme, "myclick")
        XCTAssertEqual(url.host, "join")
        XCTAssertEqual(InviteLinks.token(from: url), token)
    }

    func test_token_rejectsWrongHostAndScheme() {
        XCTAssertNil(InviteLinks.token(from: URL(string: "myclick://login-callback?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "https://join?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "myclick://join")!)) // no code
    }

    func test_shareMessage_containsBothLinks() {
        let token = "22222222-2222-2222-2222-222222222222"
        let msg = InviteLinks.shareMessage(token: token, clickName: "Greenfield 3B")
        XCTAssertTrue(msg.contains("Greenfield 3B"))
        XCTAssertTrue(msg.contains("myclick://join?code=\(token)"))
        XCTAssertTrue(msg.contains(InviteLinks.installURL.absoluteString))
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
        let url = URL(string: "myclick://join?code=abc")!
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
        let url = URL(string: "myclick://join?code=abc&c=%%%not-base64%%%")!
        let ctx = InviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, "abc")
        XCTAssertNil(ctx?.clickName)
    }

    /// `context(from:)` rejects non-join URLs exactly as `token(from:)` does.
    func test_context_rejectsWrongHostAndScheme() {
        XCTAssertNil(InviteLinks.context(from: URL(string: "myclick://login-callback?code=abc")!))
        XCTAssertNil(InviteLinks.context(from: URL(string: "https://join?code=abc")!))
        XCTAssertNil(InviteLinks.context(from: URL(string: "myclick://join")!))
    }

    /// The shared message embeds the Click name + inviter name in the link, and the link parses back
    /// to both — the full inviter-side build path the share sheet uses.
    func test_shareMessage_linkCarriesBothNames() {
        let token = "33333333-3333-3333-3333-333333333333"
        let msg = InviteLinks.shareMessage(token: token, clickName: "Greenfield 3B", inviterName: "Cat")
        // Pull the join URL back out of the message and re-parse it.
        let joinURL = InviteLinks.joinURL(token: token, clickName: "Greenfield 3B", inviterName: "Cat")
        XCTAssertTrue(msg.contains(joinURL.absoluteString))
        let ctx = InviteLinks.context(from: joinURL)
        XCTAssertEqual(ctx?.clickName, "Greenfield 3B")
        XCTAssertEqual(ctx?.inviterName, "Cat")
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
