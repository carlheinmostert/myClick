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
}
