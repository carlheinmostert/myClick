import XCTest
@testable import MyClick

final class OrganisationInviteLinksTests: XCTestCase {
    func testWebURLRoundTrip() {
        let token = "11111111-1111-4111-8111-111111111111"
        let url = OrganisationInviteLinks.webURL(token: token)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "myclick.camera")
        XCTAssertEqual(url.path, "/org-invite")
        let ctx = OrganisationInviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, token)
    }

    func testAppURLRoundTrip() {
        let token = "22222222-2222-4222-8222-222222222222"
        let url = OrganisationInviteLinks.appURL(token: token)
        XCTAssertEqual(url.host, "org-invite")
        let ctx = OrganisationInviteLinks.context(from: url)
        XCTAssertEqual(ctx?.token, token)
    }

    func testClickJoinURLIsRejected() {
        let url = URL(string: "https://myclick.camera/join?code=abc")!
        XCTAssertNil(OrganisationInviteLinks.context(from: url))
    }

    func testMissingInviteParamIsRejected() {
        let url = URL(string: "https://myclick.camera/org-invite")!
        XCTAssertNil(OrganisationInviteLinks.context(from: url))
    }
}
