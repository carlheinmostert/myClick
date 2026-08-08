import XCTest
import UIKit
@testable import MyClick

final class ABFixtureImporterTests: XCTestCase {
    func test_decodeFixture_returnsImageForValidJPEG() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        let img = UIGraphicsImageRenderer(size: .init(width: 8, height: 8)).image { _ in }
        try img.jpegData(compressionQuality: 1)!.write(to: url)
        XCTAssertNotNil(ABFixtureImporter.decodeFixture(at: url))
    }

    func test_decodeFixture_nilForMissingFile() {
        XCTAssertNil(ABFixtureImporter.decodeFixture(
            at: FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID()).jpg")))
    }
}
