import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// A89 — the verdict-rule epoch and the launch reconciler that re-develops ONLY the clips a rule change
/// would actually change.
///
/// The defect these pin, proven on device: the A87 corroboration floor shipped and every already-developed
/// clip kept pixels decided by the rule before it, because nothing recorded which rule a render was made
/// under and nothing re-examined a finished render.
final class RuleEpochReconcileTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rule-epoch-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func observation(_ frame: Int, corroboration: Double) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                              isMatch: false, similarity: 0.0, personID: nil, personName: nil,
                              associationAmbiguous: false, corroboration: corroboration)
    }

    /// A kept track whose one observation sits BELOW the corroboration floor and has no flankers to bridge
    /// it: the floor demotes it, so today's rule reaches this clip's pixels.
    private func timelineTheRuleTouches() -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(), observations: [observation(0, corroboration: 0.10)],
                       personID: UUID(), personName: "Ana", verdict: .keep)
        ])
    }

    /// A kept track where every observation clears the floor on its own evidence. The floor neither demotes
    /// nor bridges anything, so no dial inside the epoch can move one frame of this clip.
    private func timelineTheRuleCannotTouch() -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: [observation(0, corroboration: 0.90), observation(1, corroboration: 0.90)],
                       personID: UUID(), personName: "Ana", verdict: .keep)
        ])
    }

    @discardableResult
    private func putDevelopedVideo(_ store: EncryptedPocketStore,
                                   timeline: VideoTrackTimeline?) throws -> UUID {
        let id = try store.putRenderingVideo(originalMovie: Data([1, 2, 3]),
                                             placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: nil)
        try store.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: solid(16, 200),
                                 faces: [], videoTracks: timeline)
        return id
    }

    // MARK: - The epoch itself

    /// THE HASHER TRAP. Swift's standard hashing is seeded per process, so an epoch built on `hashValue`
    /// would differ on every launch and re-develop the whole Light Table forever at minutes per clip. This
    /// asserts the derivation is a stable digest instead.
    func test_epoch_isStableAcrossCalls() {
        XCTAssertEqual(VideoVerdictRuleEpoch.current, VideoVerdictRuleEpoch.current)
        XCTAssertEqual(VideoVerdictRuleEpoch.digest(of: ["a=1", "b=2"]),
                       VideoVerdictRuleEpoch.digest(of: ["a=1", "b=2"]))
        XCTAssertFalse(VideoVerdictRuleEpoch.current.isEmpty)
    }

    /// The whole point of deriving rather than typing: moving a dial moves the epoch, with nobody to
    /// remember a bump.
    func test_epoch_changesWhenADialChanges() {
        XCTAssertNotEqual(VideoVerdictRuleEpoch.digest(of: ["corroborationFloor=0.32", "maxHeldMisses=2"]),
                          VideoVerdictRuleEpoch.digest(of: ["corroborationFloor=0.35", "maxHeldMisses=2"]))
        XCTAssertNotEqual(VideoVerdictRuleEpoch.digest(of: ["corroborationFloor=0.32", "maxHeldMisses=2"]),
                          VideoVerdictRuleEpoch.digest(of: ["corroborationFloor=0.32", "maxHeldMisses=3"]))
    }

    /// The epoch tracks the RENDER-time dials and nothing else. A re-development replays the sealed Pass-1
    /// timeline, so a change to the promotion floor cannot alter its output — folding that in would re-render
    /// every clip to produce identical bytes.
    func test_epochInputs_areTheRenderTimeDialsOnly() {
        let joined = VideoVerdictRuleEpoch.inputs.joined(separator: " ")
        XCTAssertTrue(joined.contains("corroborationFloor="))
        XCTAssertTrue(joined.contains("maxHeldMisses="))
        XCTAssertFalse(joined.contains("minPromotionMatches"))
        XCTAssertEqual(VideoVerdictRuleEpoch.inputs.count, 2)
    }

    /// The stamp lands in the same write as the render it describes.
    func test_setVideoRender_stampsTheCurrentEpoch() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleCannotTouch())
        XCTAssertEqual(try store.renderRuleEpoch(for: id), VideoVerdictRuleEpoch.current)
    }

    // MARK: - The reconcile

    /// A clip the current rule would render differently is journaled as owed, so A91's existing drain picks
    /// it up. Its stamp deliberately stays stale until the re-render actually lands.
    func test_reconcile_enqueuesAClipTheRuleWouldChange() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")

        let result = try store.reconcileRuleEpoch()

        XCTAssertEqual(result.enqueued, [id])
        XCTAssertTrue(result.confirmedUnchanged.isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed)
        XCTAssertEqual(try store.renderRuleEpoch(for: id), "older-rule",
                       "the stamp must not advance until the re-render lands, or a kill in between loses it")
    }

    /// The expensive half of the design: a stale clip the rule provably cannot change is re-stamped and NOT
    /// re-rendered. On Carl's strip this is the majority.
    func test_reconcile_confirmsAClipTheRuleCannotChangeWithoutRendering() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleCannotTouch())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")

        let result = try store.reconcileRuleEpoch()

        XCTAssertEqual(result.confirmedUnchanged, [id])
        XCTAssertTrue(result.enqueued.isEmpty)
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed)
        XCTAssertEqual(try store.renderRuleEpoch(for: id), VideoVerdictRuleEpoch.current)
    }

    /// This runs on every Light Table open, not only at launch, so a second pass must find nothing to do.
    func test_reconcile_isIdempotent() throws {
        let store = try makeStore()
        let touched = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        let untouched = try putDevelopedVideo(store, timeline: timelineTheRuleCannotTouch())
        try store.forceRuleEpochForTesting(id: touched, epoch: "older-rule")
        try store.forceRuleEpochForTesting(id: untouched, epoch: "older-rule")

        let first = try store.reconcileRuleEpoch()
        XCTAssertEqual(first.enqueued, [touched])
        XCTAssertEqual(first.confirmedUnchanged, [untouched])

        let second = try store.reconcileRuleEpoch()
        XCTAssertTrue(second.confirmedUnchanged.isEmpty, "an already-stamped clip must not be re-examined")
        XCTAssertEqual(second.enqueued, [touched],
                       "a still-owed clip is still reported, but it is not rewritten")
    }

    /// A legacy render sealed before the field existed carries no stamp. Unknown is not current: it gets
    /// examined exactly like a stale one.
    func test_reconcile_examinesALegacyRecordWithNoStamp() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: nil)

        XCTAssertEqual(try store.reconcileRuleEpoch().enqueued, [id])
    }

    /// A69/A13 — an automatic re-run of something that already failed is the exact loop that rule exists to
    /// stop. The way back is the photographer's Retry.
    func test_reconcile_leavesAClipWithARecordedFailureAlone() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")

        let result = try store.reconcileRuleEpoch()

        XCTAssertTrue(result.enqueued.isEmpty)
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed)
    }

    /// A clip still awaiting its FIRST render has no render to be stale, and the first-render drain owns it.
    func test_reconcile_skipsAClipStillRendering() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1]), placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: nil)
        let result = try store.reconcileRuleEpoch()

        XCTAssertTrue(result.enqueued.isEmpty)
        XCTAssertTrue(result.confirmedUnchanged.isEmpty)
        XCTAssertFalse(result.unevaluable.contains(id))
    }

    /// A developed clip with no sealed timeline cannot be judged and cannot be replayed by a re-render
    /// either. It is counted, never silently dropped, and deliberately left unstamped so a later build that
    /// can read it still gets its chance.
    func test_reconcile_reportsADevelopedClipWithNoTimelineAsUnevaluable() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: nil)
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")

        let result = try store.reconcileRuleEpoch()

        XCTAssertEqual(result.unevaluable, [id])
        XCTAssertTrue(result.enqueued.isEmpty)
        XCTAssertEqual(try store.renderRuleEpoch(for: id), "older-rule")
    }

    /// The selector itself, stated directly against the timeline: touched means the floor demotes or bridges
    /// something; untouched means it reaches nothing.
    func test_clearanceStats_isTheSelectorTheReconcileReadsOn() {
        let touched = timelineTheRuleTouches().clearanceStats()
        XCTAssertTrue(touched.floorDemotedObservations > 0 || touched.bridgeHeldObservations > 0)

        let untouched = timelineTheRuleCannotTouch().clearanceStats()
        XCTAssertEqual(untouched.floorDemotedObservations, 0)
        XCTAssertEqual(untouched.bridgeHeldObservations, 0)
    }
}
