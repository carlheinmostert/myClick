import XCTest
@testable import MyClick

final class ApprovalDeepLinkTests: XCTestCase {
    func test_parseCaptureRequestURL() throws {
        let clickID = UUID()
        let requestID = UUID()
        let url = URL(string: "myclick://approvals/capture-request?click_id=\(clickID.uuidString)&request_id=\(requestID.uuidString)")!

        let route = ApprovalDeepLink.parse(url)

        XCTAssertEqual(route?.kind, .captureRequest)
        XCTAssertEqual(route?.clickID, clickID)
        XCTAssertEqual(route?.requestID, requestID)
    }

    func test_parseMemberRequestUserInfoDeepLink() throws {
        let clickID = UUID()
        let userInfo: [AnyHashable: Any] = [
            "deep_link": "myclick://approvals/member-request?click_id=\(clickID.uuidString)"
        ]

        let route = ApprovalDeepLink.parse(userInfo: userInfo)

        XCTAssertEqual(route?.kind, .memberRequest)
        XCTAssertEqual(route?.clickID, clickID)
        XCTAssertNil(route?.requestID)
        XCTAssertFalse(route?.isRequesterOutcome ?? true)
    }

    func test_parseCaptureRequestApprovedOutcomeURL() throws {
        let clickID = UUID()
        let requestID = UUID()
        let url = URL(string: "myclick://approvals/capture-request-approved?click_id=\(clickID.uuidString)&request_id=\(requestID.uuidString)")!

        let route = ApprovalDeepLink.parse(url)

        XCTAssertEqual(route?.kind, .captureRequestApproved)
        XCTAssertEqual(route?.clickID, clickID)
        XCTAssertEqual(route?.requestID, requestID)
        XCTAssertTrue(route?.isRequesterOutcome ?? false)
    }

    func test_parseMemberRequestRejectedUserInfo() throws {
        let clickID = UUID()
        let userInfo: [AnyHashable: Any] = [
            "kind": "member-request-rejected",
            "click_id": clickID.uuidString,
            "deep_link": "myclick://approvals/member-request-rejected?click_id=\(clickID.uuidString)"
        ]

        let route = ApprovalDeepLink.parse(userInfo: userInfo)

        XCTAssertEqual(route?.kind, .memberRequestRejected)
        XCTAssertEqual(route?.clickID, clickID)
        XCTAssertTrue(route?.isRequesterOutcome ?? false)
    }

    func test_parseUserInfoRejectsPayloadWithoutClickID() {
        let route = ApprovalDeepLink.parse(userInfo: ["kind": "capture-request"])

        XCTAssertNil(route)
    }

    func test_parseURLRejectsJoinAndLoginLinks() {
        XCTAssertNil(ApprovalDeepLink.parse(URL(string: "myclick://join?code=abc")!))
        XCTAssertNil(ApprovalDeepLink.parse(URL(string: "myclick://login-callback?code=abc")!))
    }
}
