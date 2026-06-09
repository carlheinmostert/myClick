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

    func test_keep_movesFrameFromNegativesToDryingLine() throws {
        // Two undecided negatives; keeping one hangs it on the drying line and removes it from the strip,
        // while the whole-table count (`visibleFrames`, the viewfinder pill) is unchanged.
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.negativeFrames.count, 2)
        XCTAssertEqual(session.keptFrames.count, 0)

        try session.keep(keep)
        XCTAssertEqual(session.negativeFrames.count, 1)        // left the strip
        XCTAssertEqual(session.keptFrames.count, 1)            // hung on the line
        XCTAssertEqual(session.visibleFrames.count, 2)         // whole table unchanged
    }

    func test_keep_thenUnkeep_returnsFrameToNegatives() throws {
        // The take-back path at the model level: a hung print dragged up off the line returns to the
        // negatives strip as undecided (and leaves the drying line).
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        try session.keep(id)
        XCTAssertEqual(session.negativeFrames.count, 0)
        XCTAssertEqual(session.keptFrames.count, 1)

        try session.unkeep(id)
        XCTAssertEqual(session.negativeFrames.count, 1)        // back on the strip
        XCTAssertEqual(session.keptFrames.count, 0)            // off the line
        XCTAssertEqual(session.negativeFrames.first?.id, id)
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

    private final class SpySaver: PhotoSaving {
        var saved = 0
        func save(_ image: CGImage) async throws { saved += 1 }
    }

    func test_develop_printsKeepers_keepsUndecided() async throws {
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])   // undecided
        let session = LightTableSession(store: s); try session.load()
        try session.keep(keep)

        let saver = SpySaver()
        try await session.develop(using: saver)

        XCTAssertEqual(saver.saved, 1)                       // one keeper printed
        XCTAssertEqual(session.visibleFrames.count, 1)       // undecided remains
        XCTAssertEqual(session.keeperCount, 0)               // developed frame left the table
    }

    func test_applyFaceFix_persistsAndReloads() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        let fixed = ReviewFace(rect: CGRect(x: 0, y: 0, width: 5, height: 5),
                               isMatch: false, isHidden: true, source: .manual, shape: .ellipse)
        try session.applyFaceFix(id: id, render: img(12), faces: [fixed])
        XCTAssertEqual(session.visibleFrames.first { $0.id == id }?.faces.count, 1)
    }

    func test_decryptOriginal_forFaceFix() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(16), render: img(8), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(try session.original(of: id).width, 16)
    }
}
