import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// #668 course-correct — film-strip front-and-centre dwell (≥1s) auto-acks attention
/// without tapping the badge label. Brief glances must not clear.
@MainActor
final class AttentionDwellAckTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    private var savedDwell: UInt64 = 0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dwell-\(UUID().uuidString)")
        savedDwell = AttentionDwellAck.dwellNanoseconds
        // Fast dwell for unit tests (still exercises cancel-before-fire).
        AttentionDwellAck.dwellNanoseconds = 50_000_000 // 50ms
    }

    override func tearDownWithError() throws {
        AttentionDwellAck.dwellNanoseconds = savedDwell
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

    func test_shouldSchedule_requiresSurfaceAndNeedsAttention() throws {
        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })

        XCTAssertFalse(AttentionDwellAck.shouldSchedule(surfaceActive: false, centred: frame))
        XCTAssertTrue(AttentionDwellAck.shouldSchedule(surfaceActive: true, centred: frame))
        XCTAssertFalse(AttentionDwellAck.shouldSchedule(surfaceActive: true, centred: nil))

        try session.acknowledgeAttention(id)
        let acked = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertFalse(AttentionDwellAck.shouldSchedule(surfaceActive: true, centred: acked))
    }

    func test_dwell_frontAndCentre_clearsBadgeWithoutTap() async throws {
        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertTrue(try XCTUnwrap(session.frames.first { $0.id == id }).needsAttention)

        // Film-strip open with this frame already centred (currentIndex 0).
        session.setSurfaceActive(true)
        XCTAssertEqual(session.centredNegativeFrame?.id, id)

        // Wait past the (shortened) dwell.
        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds + 30_000_000)

        let item = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertFalse(item.needsAttention, "≥1s front-and-centre must clear the badge without a label tap")
        XCTAssertNotNil(item.attentionAcknowledgedAt)
        XCTAssertEqual(try s.attentionCount(), 0)
    }

    func test_briefGlance_doesNotClear() async throws {
        let s = try store()
        let a = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                   rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let b = try s.putUndecided(original: solid(50), render: solid(90), faces: [],
                                   rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()
        session.setSurfaceActive(true)
        XCTAssertEqual(session.centredNegativeFrame?.id, a)

        // Page away before dwell completes (streaming-style brief glance).
        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds / 5)
        session.currentIndex = 1
        XCTAssertEqual(session.centredNegativeFrame?.id, b)

        // Allow the cancelled timer's original deadline to pass.
        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds + 40_000_000)

        XCTAssertTrue(try XCTUnwrap(session.frames.first { $0.id == a }).needsAttention,
                      "a brief glance (<1s) must NOT clear attention")
        // B has been centred long enough — its badge should clear.
        XCTAssertFalse(try XCTUnwrap(session.frames.first { $0.id == b }).needsAttention,
                       "the new front-and-centre frame still dwell-acks after ≥1s")
    }

    func test_surfaceOff_cancelsDwell() async throws {
        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let session = LightTableSession(store: s)
        try session.load()
        session.setSurfaceActive(true)
        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds / 5)
        session.setSurfaceActive(false)

        try await Task.sleep(nanoseconds: AttentionDwellAck.dwellNanoseconds + 40_000_000)
        XCTAssertTrue(try XCTUnwrap(session.frames.first { $0.id == id }).needsAttention,
                      "closing the table mid-dwell must not acknowledge")
    }

    func test_defaultDwell_isOneSecond() {
        XCTAssertEqual(AttentionDwellAck.defaultDwellNanoseconds, 1_000_000_000)
    }
}
