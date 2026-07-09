import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// #668 rollup sync — per-item dwell/OK ack must drop the LT peanut-handle / app-icon
/// attention count immediately (Carl ORTU 1542: badges cleared in LT, bean count stayed stale).
@MainActor
final class AttentionRollupSyncTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollup-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func solid(_ g: UInt8 = 40) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(g) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx.makeImage()!
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    func test_acknowledgeAttention_decrementsSessionAndStoreRollup() throws {
        let s = try store()
        let a = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                   rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let b = try s.putUndecided(original: solid(50), render: solid(90), faces: [],
                                   rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()

        XCTAssertEqual(session.attentionCount, 2)
        XCTAssertEqual(try s.attentionCount(), 2)
        // On-table total is independent — ack must not shred/develop.
        XCTAssertEqual(session.onTableCount, 2)

        try session.acknowledgeAttention(a)

        XCTAssertEqual(session.attentionCount, 1, "session rollup must drop on ack")
        XCTAssertEqual(try s.attentionCount(), 1, "store rollup must drop on ack")
        XCTAssertEqual(session.onTableCount, 2, "on-table count stays until shred/develop")
        XCTAssertFalse(try XCTUnwrap(session.frames.first { $0.id == a }).needsAttention)
        XCTAssertTrue(try XCTUnwrap(session.frames.first { $0.id == b }).needsAttention)
    }

    func test_dwellAck_decrementsRollupUsedByPeanutHandle() async throws {
        let saved = AttentionDwellAck.dwellNanoseconds
        AttentionDwellAck.dwellNanoseconds = 50_000_000
        defer { AttentionDwellAck.dwellNanoseconds = saved }

        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.attentionCount, 1)

        // Same projection RingNavShell / ViewfinderModel.attentionCount read for the LT bean.
        session.setSurfaceActive(true)
        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds + 30_000_000)

        XCTAssertEqual(session.attentionCount, 0,
                       "dwell auto-ack must clear the peanut-handle rollup, not only the per-item badge")
        XCTAssertEqual(try s.attentionCount(), 0)
        XCTAssertEqual(session.onTableCount, 1, "frame remains on the table after dwell-ack")
        XCTAssertFalse(try XCTUnwrap(session.frames.first { $0.id == id }).needsAttention)
    }

    func test_viewfinderAttentionCount_mirrorsSessionAfterAck() throws {
        // ViewfinderModel.attentionCount is what RingNavShell.lightTableReviewCount reads.
        // Exercise the same formula without constructing a full camera model.
        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()

        func peanutHandleCount(_ table: LightTableSession?) -> Int { table?.attentionCount ?? 0 }

        XCTAssertEqual(peanutHandleCount(session), 1)
        try session.acknowledgeAttention(id)
        XCTAssertEqual(peanutHandleCount(session), 0,
                       "returning to camera must see the updated attention rollup")
    }
}
