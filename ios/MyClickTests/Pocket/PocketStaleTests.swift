import XCTest
import CoreGraphics
@testable import MyClick

final class PocketStaleTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid() -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8)); return ctx.makeImage()!
    }

    func test_staleItems_returnsOnlyOlderThanCutoff() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        _ = try s.putUndecided(original: solid(), render: solid(), faces: [])  // created "now"
        // Nothing is 30 days old yet.
        XCTAssertEqual(try s.staleItems(olderThan: 30 * 24 * 3600).count, 0)
        // Everything is older than 0 seconds.
        XCTAssertEqual(try s.staleItems(olderThan: 0).count, 1)
    }
}
