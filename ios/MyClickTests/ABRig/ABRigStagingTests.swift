import XCTest
@testable import MyClick

final class ABRigStagingTests: XCTestCase {
    func test_handoffRoundTrips() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("abrig-\(UUID().uuidString)")
        let staging = ABRigStaging(baseDirectory: base)
        let id = UUID()
        try staging.writeHandoff(.init(inviteToken: "tok-42", clickID: id))
        let back = staging.readHandoff()
        XCTAssertEqual(back?.inviteToken, "tok-42")
        XCTAssertEqual(back?.clickID, id)
    }

    func test_readHandoffNilWhenAbsent() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("abrig-\(UUID().uuidString)")
        XCTAssertNil(ABRigStaging(baseDirectory: base).readHandoff())
    }

    func test_fixtureAndEnrolURLsUnderBase() {
        let base = URL(fileURLWithPath: "/tmp/abrig-fixed")
        let s = ABRigStaging(baseDirectory: base)
        XCTAssertEqual(s.fixtureURL("a.jpg").path, "/tmp/abrig-fixed/fixtures/a.jpg")
        XCTAssertEqual(s.enrolImageURL(personName: "lauren").path, "/tmp/abrig-fixed/enrol/lauren.jpg")
    }
}
