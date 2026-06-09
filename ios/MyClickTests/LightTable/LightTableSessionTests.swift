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

    func test_keep_thenUnkeep_togglesStateAndCount() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        try session.keep(id)
        XCTAssertEqual(session.keeperCount, 1)
        XCTAssertTrue(session.visibleFrames.first { $0.id == id }?.isKept ?? false)

        try session.unkeep(id)
        XCTAssertEqual(session.keeperCount, 0)
    }

    func test_keep_persistsToStore() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load(); try session.keep(id)
        // a fresh session over the same store sees the stamp
        let again = LightTableSession(store: s); try again.load()
        XCTAssertEqual(again.keeperCount, 1)
    }

    func test_requestShred_hidesFrame_butStoreStillHasIt() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        session.requestShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)          // hidden from the strip
        XCTAssertEqual(try s.loadAll().count, 1)                // not yet shredded
    }

    func test_cancelShred_restoresFrame() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id); session.cancelShred(id)
        XCTAssertEqual(session.visibleFrames.count, 1)
    }

    func test_confirmShred_isPermanent() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id)
        try session.confirmShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)
        XCTAssertEqual(try s.loadAll().count, 0)               // crypto-shredded
        XCTAssertThrowsError(try s.decryptOriginal(id))        // unrecoverable
    }
}
