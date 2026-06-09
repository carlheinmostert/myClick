import XCTest
import CoreGraphics
@testable import MyClick

final class EncryptedPocketStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-store-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    func test_putUndecided_thenLoadAll_returnsRenderAndState() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(16, 50), render: solid(16, 200), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.map(\.id), [id])
        XCTAssertEqual(items.first?.state, .undecided)
        XCTAssertEqual(items.first?.render.width, 16)
    }

    func test_undecided_survivesAcrossStoreInstances() throws {
        // Share ONE key provider so the second instance can decrypt the first's journal
        // (the InMemory provider mints a fresh key per instance, so reuse the instance).
        let key = InMemoryStoreKeyProvider()
        let a = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try a.putUndecided(original: solid(8, 10), render: solid(8, 20), faces: [])
        let b = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertEqual(try b.loadAll().map(\.id), [id])   // persisted across instances
    }

    func test_stamp_thenLoadAll_showsStamped_andUnstampReverts() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.stamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .stamped)
        try store.unstamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    func test_shred_removesItem_andOriginalIsUnrecoverable() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.shred(id)
        XCTAssertEqual(try store.loadAll().count, 0)
        XCTAssertThrowsError(try store.decryptOriginal(id))   // key gone
    }

    func test_decryptOriginal_returnsTheStoredOriginal() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(20, 90), render: solid(20, 200), faces: [])
        let original = try store.decryptOriginal(id)
        XCTAssertEqual(original.width, 20)
        XCTAssertEqual(original.height, 20)
    }
}
