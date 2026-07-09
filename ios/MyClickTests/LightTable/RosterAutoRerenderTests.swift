import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// PROTOCOL §8.16 / #668 — auto pixel re-render when the live roster moves.
@MainActor
final class RosterAutoRerenderTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roster-rerender-\(UUID().uuidString)")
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

    private final class SpyRecognizer: StillRecognizing {
        var calls = 0
        var lastRosterCount = -1
        func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem? {
            calls += 1
            lastRosterCount = roster.count
            // One stranger face covering the frame — always obscure.
            let face = ReviewFace(rect: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                  isMatch: false, isHidden: true)
            return ReviewItem(id: UUID(), original: image, faces: [face])
        }
    }

    private final class SpyObscurer: ImageObscuring {
        var calls = 0
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            calls += 1
            return image
        }
    }

    func test_plan_emptyWhenStampMatches() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let id = try store.putUndecided(original: solid(), render: solid(80), faces: [],
                                        rosterVersionStamp: stamp)
        let session = LightTableSession(store: store, liveRoster: { ([], true) })
        try session.load()
        XCTAssertTrue(session.itemsNeedingRosterRerender().isEmpty)
        XCTAssertEqual(id, id) // silence unused if load drops — id is on disk
    }

    func test_plan_listsStillWhenRosterMoves() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let id = try store.putUndecided(original: solid(), render: solid(80), faces: [],
                                        rosterVersionStamp: old)
        let person = EnrolledPerson(name: "New", captures: [])
        let session = LightTableSession(store: store, liveRoster: { ([person], true) })
        try session.load()
        let plan = session.itemsNeedingRosterRerender()
        XCTAssertEqual(plan.stillIDs, [id])
        XCTAssertTrue(plan.videoIDs.isEmpty)
    }

    func test_plan_emptyWhenRosterUncertain() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        _ = try store.putUndecided(original: solid(), render: solid(80), faces: [],
                                   rosterVersionStamp: "stale")
        let session = LightTableSession(store: store, liveRoster: { ([], false) })
        try session.load()
        XCTAssertTrue(session.itemsNeedingRosterRerender().isEmpty)
    }

    func test_rerenderStill_rewritesPixelsAndRaisesConsentChanged() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let face = FaceRecord(rect: CGRect(x: 1, y: 1, width: 2, height: 2),
                              isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let id = try store.putUndecided(original: solid(), render: solid(80), faces: [face],
                                        rosterVersionStamp: old)
        try store.acknowledgeAttention(id)
        XCTAssertFalse(try XCTUnwrap(try store.loadAll().first { $0.id == id }).needsAttention)

        let person = EnrolledPerson(name: "New", captures: [])
        let liveStamp = RosterVersionStamp.make(roster: [person], clickRefs: nil)
        let recognizer = SpyRecognizer()
        let obscurer = SpyObscurer()
        let session = LightTableSession(
            store: store,
            obscurer: obscurer,
            liveRoster: { ([person], true) },
            stillRecognizer: recognizer)
        try session.load()

        XCTAssertTrue(session.rerenderStillForRosterChange(id))
        XCTAssertEqual(recognizer.calls, 1)
        XCTAssertEqual(recognizer.lastRosterCount, 1)
        XCTAssertEqual(obscurer.calls, 1)

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.rosterVersionStamp, liveStamp)
        XCTAssertNil(item.attentionAcknowledgedAt)
        XCTAssertTrue(item.needsAttention)
        XCTAssertTrue(item.attentionReasons?.contains(.consentChanged) == true)
        XCTAssertTrue(item.attentionReasons?.contains(.awaitingReview) == true)

        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertEqual(frame.rosterVersionStamp, liveStamp)
        XCTAssertTrue(frame.needsAttention)
        XCTAssertTrue(frame.attentionReasons.contains(.consentChanged))
    }

    func test_rerenderStill_preservesManualMasks() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let manual = FaceRecord(rect: CGRect(x: 2, y: 2, width: 3, height: 3),
                                isMatch: false, isHidden: true, source: "manual", shape: "ellipse")
        let id = try store.putUndecided(original: solid(), render: solid(80), faces: [manual],
                                        rosterVersionStamp: old)
        let person = EnrolledPerson(name: "New", captures: [])
        let session = LightTableSession(
            store: store,
            obscurer: SpyObscurer(),
            liveRoster: { ([person], true) },
            stillRecognizer: SpyRecognizer())
        try session.load()
        XCTAssertTrue(session.rerenderStillForRosterChange(id))
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertTrue(item.faces.contains { $0.source == "manual" })
    }

    func test_markVideoNeedsRerender_resetsToRendering() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let placeholder = solid(20)
        let id = try store.putRenderingVideo(originalMovie: Data([0x00, 0x01, 0x02]),
                                             placeholderThumbnail: placeholder)
        // Simulate a finished render.
        try store.setVideoRender(id: id, renderMovie: Data([0xAA]), posterRender: solid(90),
                                 faces: [], rosterVersionStamp: "old-stamp")
        try store.acknowledgeAttention(id)

        try store.markVideoNeedsRerender(id)
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .rendering)
        XCTAssertTrue(item.isVideo)
        XCTAssertNil(item.rosterVersionStamp)
        XCTAssertNil(item.attentionAcknowledgedAt)
        XCTAssertTrue(item.attentionReasons?.contains(.consentChanged) == true)
        XCTAssertThrowsError(try store.decryptRenderVideo(id))
    }

    func test_session_resetVideo_updatesInMemoryFrame() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putRenderingVideo(originalMovie: Data([0x00]),
                                             placeholderThumbnail: solid())
        try store.setVideoRender(id: id, renderMovie: Data([0xBB]), posterRender: solid(70),
                                 faces: [], rosterVersionStamp: "old")
        let person = EnrolledPerson(name: "X", captures: [])
        let session = LightTableSession(store: store, liveRoster: { ([person], true) })
        try session.load()
        XCTAssertEqual(session.frames.first?.state, .undecided)

        let reset = session.resetVideoForRosterRerender(id)
        XCTAssertEqual(reset, id)
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertEqual(frame.state, .rendering)
        XCTAssertTrue(frame.attentionReasons.contains(.consentChanged))
        XCTAssertNil(frame.attentionAcknowledgedAt)
    }

    func test_rerenderForRosterChange_returnsVideoIdsToEnqueue() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let stillOld = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let stillID = try store.putUndecided(original: solid(), render: solid(80), faces: [],
                                             rosterVersionStamp: stillOld)
        let videoID = try store.putRenderingVideo(originalMovie: Data([0x01]),
                                                  placeholderThumbnail: solid())
        try store.setVideoRender(id: videoID, renderMovie: Data([0xCC]), posterRender: solid(60),
                                 faces: [], rosterVersionStamp: "stale-video")

        let person = EnrolledPerson(name: "New", captures: [])
        let session = LightTableSession(
            store: store,
            obscurer: SpyObscurer(),
            liveRoster: { ([person], true) },
            stillRecognizer: SpyRecognizer())
        try session.load()

        let videoEnqueue = session.rerenderForRosterChange()
        XCTAssertEqual(videoEnqueue, [videoID])
        XCTAssertEqual(try XCTUnwrap(try store.loadAll().first { $0.id == stillID }).rosterVersionStamp,
                       RosterVersionStamp.make(roster: [person], clickRefs: nil))
        XCTAssertEqual(try XCTUnwrap(try store.loadAll().first { $0.id == videoID }).state, .rendering)
    }

    func test_consentChanged_survivesMatchingStampUntilAck() {
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let result = AttentionGate.reasonsAfterConsentEvaluation(
            previous: [.awaitingReview, .consentChanged],
            cachedRosterStamp: stamp,
            liveRosterStamp: stamp,
            rosterKnown: true,
            hasUnresolvedTracks: false,
            wasAcknowledged: false)
        XCTAssertTrue(result.reasons.contains(.consentChanged),
                      "post-rerender sheet must still say consent changed until OK")
        let afterAck = AttentionGate.reasonsAfterConsentEvaluation(
            previous: [.awaitingReview, .consentChanged],
            cachedRosterStamp: stamp,
            liveRosterStamp: stamp,
            rosterKnown: true,
            hasUnresolvedTracks: false,
            wasAcknowledged: true)
        XCTAssertFalse(afterAck.reasons.contains(.consentChanged))
    }
}
