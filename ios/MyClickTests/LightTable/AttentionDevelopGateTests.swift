import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// #668 — pocket attention badge + develop gate round-trips.
final class AttentionDevelopGateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("attn-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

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

    private final class SpySaver: PhotoSaving {
        var saved = 0
        func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved += 1 }
    }

    func test_putUndecided_seedsAwaitingReview() throws {
        let s = try store()
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: RosterVersionStamp.make(roster: [], clickRefs: nil))
        let item = try XCTUnwrap(try s.loadAll().first { $0.id == id })
        XCTAssertTrue(item.needsAttention)
        XCTAssertEqual(item.attentionReasons, [.awaitingReview])
        XCTAssertNil(item.attentionAcknowledgedAt)
        XCTAssertEqual(try s.attentionCount(), 1)
    }

    func test_acknowledge_clearsAttention_andUnlocksDevelop() async throws {
        let s = try store()
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: stamp)
        try s.stamp(id)

        // Develop blocked before OK.
        let blocked = SpySaver()
        await XCTAssertThrowsErrorAsync(
            try await s.saveOneToPhotos(id, using: blocked, liveRoster: [], rosterKnown: true))
        XCTAssertEqual(blocked.saved, 0)

        try s.acknowledgeAttention(id)
        XCTAssertEqual(try s.attentionCount(), 0)

        let ok = SpySaver()
        try await s.saveOneToPhotos(id, using: ok, liveRoster: [], rosterKnown: true)
        XCTAssertEqual(ok.saved, 1)
    }

    func test_develop_failClosed_whenRosterUncertain() async throws {
        let s = try store()
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: stamp)
        try s.acknowledgeAttention(id)
        try s.stamp(id)

        let saver = SpySaver()
        do {
            try await s.commit(using: saver, liveRoster: nil, rosterKnown: false)
            XCTFail("expected developBlocked")
        } catch StoreError.developBlocked(_, let reason) {
            XCTAssertEqual(reason, .rosterUncertain)
        }
        XCTAssertEqual(saver.saved, 0)
        XCTAssertEqual(try s.loadAll().count, 1)   // not shredded
    }

    func test_consentEvaluation_clearsAckWhenRosterMoves() throws {
        let s = try store()
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let id = try s.putUndecided(original: solid(), render: solid(80), faces: [],
                                    rosterVersionStamp: old)
        try s.acknowledgeAttention(id)
        XCTAssertFalse(try XCTUnwrap(try s.loadAll().first { $0.id == id }).needsAttention)

        let live = RosterVersionStamp.make(
            roster: [EnrolledPerson(name: "New", captures: [])], clickRefs: nil)
        let reasons = try s.evaluateConsent(id, liveRosterStamp: live, rosterKnown: true)
        XCTAssertTrue(reasons.contains(.consentChanged))
        let item = try XCTUnwrap(try s.loadAll().first { $0.id == id })
        XCTAssertNil(item.attentionAcknowledgedAt)
        XCTAssertTrue(item.needsAttention)
    }
}
