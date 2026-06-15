import XCTest
import CoreGraphics
@testable import MyClick

/// THE DRYING-LINE-SACRED invariant, structurally. The SHRED TABLE tool's only input is
/// `session.negativeFrames` (undecided-only by construction); a kept (stamped) print can never be reached
/// through it. These tests pin that split and simulate the bulk-shred enumeration the tool performs.
@MainActor
final class ShredScopeTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shred-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_negativesAndKept_areDisjointByConstruction() throws {
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let kept = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        try session.keep(kept)

        let negativeIDs = Set(session.negativeFrames.map(\.id))
        let keptIDs = Set(session.keptFrames.map(\.id))
        XCTAssertEqual(negativeIDs, [a, b])
        XCTAssertEqual(keptIDs, [kept])
        XCTAssertTrue(negativeIDs.isDisjoint(with: keptIDs))   // the tool's input never contains a kept print
    }

    func test_bulkShredEnumeration_destroysNegatives_keepsDryingLineIntact() throws {
        // Simulate exactly what `shredTable()` does: enumerate `negativeFrames` (undecided-only), arm each
        // shred, then confirm each. A kept print must be UNTOUCHED afterward.
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let kept1 = try s.putUndecided(original: img(), render: img(), faces: [])
        let kept2 = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        try session.keep(kept1)
        try session.keep(kept2)

        let keptBefore = Set(session.keptFrames.map(\.id))
        XCTAssertEqual(keptBefore, [kept1, kept2])

        // The tool's enumeration — negatives ONLY.
        let ids = session.negativeFrames.map(\.id)
        XCTAssertEqual(Set(ids), [a, b])
        for id in ids { session.requestShred(id) }
        for id in ids { try session.confirmShred(id) }

        // Every undecided negative is gone; every kept print still hangs on the drying line, untouched.
        XCTAssertEqual(session.negativeFrames.count, 0)
        XCTAssertEqual(Set(session.keptFrames.map(\.id)), keptBefore)
    }

    func test_bulkShred_withNoNegatives_isANoOp_onAFullDryingLine() throws {
        // All prints kept: `negativeFrames` is empty, so the tool enumerates nothing and the line is intact.
        let s = try store()
        let k1 = try s.putUndecided(original: img(), render: img(), faces: [])
        let k2 = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        try session.keep(k1)
        try session.keep(k2)

        let ids = session.negativeFrames.map(\.id)
        XCTAssertTrue(ids.isEmpty)
        for id in ids { session.requestShred(id) }   // nothing to arm
        XCTAssertEqual(Set(session.keptFrames.map(\.id)), [k1, k2])
    }
}
