import XCTest
@testable import MyClick

final class StreamDeepLinkTests: XCTestCase {

    func testParseUserInfoFromStreamPoke() {
        let clickID = UUID()
        let route = StreamDeepLink.parse(userInfo: [
            "click_id": clickID.uuidString,
            "blob_id": UUID().uuidString,
            "gkv_id": UUID().uuidString,
            "count": 2,
        ])
        XCTAssertEqual(route?.clickID, clickID)
    }

    func testParseURL() {
        let clickID = UUID()
        let url = URL(string: "myclick://stream?click_id=\(clickID.uuidString)")!
        XCTAssertEqual(StreamDeepLink.parse(url)?.clickID, clickID)
    }

    func testApprovalPayloadDoesNotParseAsStream() {
        let clickID = UUID()
        let route = StreamDeepLink.parse(userInfo: [
            "kind": "member-request",
            "click_id": clickID.uuidString,
            "deep_link": "myclick://approvals/member-request?click_id=\(clickID.uuidString)",
        ])
        XCTAssertNil(route)
    }
}
