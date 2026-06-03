import XCTest
@testable import RecognitionKit

final class SmokeTests: XCTestCase {
    func test_packageVersion() {
        XCTAssertEqual(RecognitionKit.version, 1)
    }
}
