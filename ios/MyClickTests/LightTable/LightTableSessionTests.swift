import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTableSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lts-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_load_populatesVisibleFrames() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.visibleFrames.count, 2)
        XCTAssertEqual(session.keeperCount, 0)
    }
}
