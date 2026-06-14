import XCTest
import CoreGraphics
@testable import MyClick

final class PocketUpdateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)); return ctx.makeImage()!
    }
    private func face() -> FaceRecord {
        FaceRecord(rect: CGRect(x: 1, y: 2, width: 3, height: 4), isMatch: false, isHidden: true,
                   source: "manual", shape: "ellipse")
    }

    func test_update_persistsNewFacesAndRender() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: solid(16), render: solid(16), faces: [])
        try store.update(id, render: solid(24), faces: [face()])
        let item = try store.loadAll().first { $0.id == id }
        XCTAssertEqual(item?.faces.count, 1)
        XCTAssertEqual(item?.faces.first?.source, "manual")
        // The new render's thumbnail loads (these test images are < the 512 thumbnail cap, so the thumbnail is
        // the image unchanged — its width tracks the updated render).
        XCTAssertEqual(item?.thumbnail.width, 24)
        // And the FULL-RES render decrypts to the updated render on demand (wave-lazy-render hydration path).
        XCTAssertEqual(try store.decryptRender(id).width, 24)
    }

    func test_update_missingItem_throws() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertThrowsError(try store.update(UUID(), render: solid(8), faces: []))
    }
}
