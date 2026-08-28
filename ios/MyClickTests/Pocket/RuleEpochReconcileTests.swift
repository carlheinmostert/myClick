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
    /// nor bridges anything, the backfill carries nothing (every frame stands alone), so no dial inside the
    /// epoch can move one frame of this clip.
    private func timelineTheRuleCannotTouch() -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: [observation(0, corroboration: 0.90), observation(1, corroboration: 0.90)],
                       personID: UUID(), personName: "Ana", verdict: .keep)
        ])
    }

    /// G12 — a kept track the rule reaches ONLY through the backfill: two anchors, one evidence-less
    /// observation between them, one clean segment. Nothing is demoted (the frame clears) and nothing is
    /// bridged (the backfill counts it first), so the old two-field selector would have called this clip
    /// unchanged — while a render made under the pre-G12 rule still blurs that frame.
    private func timelineOnlyTheBackfillTouches() -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: [observation(0, corroboration: 0.90),
                                      observation(1, corroboration: 0.10),
                                      observation(2, corroboration: 0.90)],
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

    /// The epoch tracks the RENDER-time dials and nothing else — BOTH directions pinned. A re-development
    /// replays the sealed Pass-1 timeline, so a change to the promotion floor or the identification floor
    /// cannot alter its output — folding those in would re-render every clip to produce identical bytes.
    /// The G12 backfill dials are the other direction: the continuity index is computed at
    /// verdict-application time, so a changed dial DOES change a re-render's pixels, and every one of the
    /// seven MUST be in the epoch — that is the mechanism that re-develops every already-developed clip
    /// (5ca5d508 included) under the rule. This deliberately inverts the G11 pin's spirit for exactly
    /// these constants: analysis dials out, render dials in.
    func test_epochInputs_areTheRenderTimeDialsOnly() {
        let joined = VideoVerdictRuleEpoch.inputs.joined(separator: " ")
        XCTAssertTrue(joined.contains("corroborationFloor="))
        XCTAssertTrue(joined.contains("maxHeldMisses="))
        // G12 — the render-time backfill dials, all present:
        XCTAssertTrue(joined.contains("backfillMaxJumpFaceWidths=\(ContinuityBackfill.maxJumpFaceWidths)"))
        XCTAssertTrue(joined.contains("backfillMaxGapFrames=\(ContinuityBackfill.maxGapFrames)"))
        XCTAssertTrue(joined.contains("backfillRivalRadiusWidths=\(ContinuityBackfill.rivalRadiusWidths)"))
        XCTAssertTrue(joined.contains("backfillRivalWindowFrames=\(ContinuityBackfill.rivalWindowFrames)"))
        XCTAssertTrue(joined.contains("backfillRivalMinObservations=\(ContinuityBackfill.rivalMinObservations)"))
        XCTAssertTrue(joined.contains("backfillEdgeRunCapFrames=\(ContinuityBackfill.edgeRunCapFrames)"))
        XCTAssertTrue(joined.contains("backfillMinAnchors=\(ContinuityBackfill.minAnchors)"))
        // ...and the analysis dials stay excluded:
        XCTAssertFalse(joined.contains("minPromotionMatches"))
        XCTAssertFalse(joined.contains("identificationFloor"))
        XCTAssertEqual(VideoVerdictRuleEpoch.inputs.count, 9)
    }

    /// A changed BACKFILL dial mints a new epoch with nobody to remember a bump — the derived-epoch
    /// property, extended over the G12 inputs.
    func test_epoch_changesWhenABackfillDialChanges() {
        let base = ["corroborationFloor=0.32", "maxHeldMisses=2", "backfillMaxGapFrames=20"]
        let moved = ["corroborationFloor=0.32", "maxHeldMisses=2", "backfillMaxGapFrames=25"]
        XCTAssertNotEqual(VideoVerdictRuleEpoch.digest(of: base), VideoVerdictRuleEpoch.digest(of: moved))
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

    /// The selector itself, stated directly against the timeline: touched means the floor demotes,
    /// bridges, or BACKFILLS something; untouched means it reaches nothing.
    func test_clearanceStats_isTheSelectorTheReconcileReadsOn() {
        let touched = timelineTheRuleTouches().clearanceStats()
        XCTAssertTrue(touched.floorDemotedObservations > 0 || touched.bridgeHeldObservations > 0
                      || touched.backfilledObservations > 0)

        let untouched = timelineTheRuleCannotTouch().clearanceStats()
        XCTAssertEqual(untouched.floorDemotedObservations, 0)
        XCTAssertEqual(untouched.bridgeHeldObservations, 0)
        XCTAssertEqual(untouched.backfilledObservations, 0)
    }

    /// **G12 — A BACKFILL-ONLY CHANGE MUST SELECT FOR RE-RENDER** (the untested failure the gate flagged).
    /// The clip's sealed record shows zero demotions and zero bridges under today's rule — everything the
    /// old selector read — and ONE backfilled observation, which is exactly a frame whose pixels differ
    /// between a pre-G12 render (blurred) and a current one (clear). The selector must read the new field
    /// explicitly and enqueue; before the accounting fix this clip ALSO happened to select, but only
    /// because `clearanceStats` miscounted the backfilled frame as bridged — working by accident.
    func test_reconcile_enqueuesAClipOnlyTheBackfillChanges() throws {
        let stats = timelineOnlyTheBackfillTouches().clearanceStats()
        XCTAssertEqual(stats.backfilledObservations, 1, "the fixture must be backfill-only, or this pins nothing")
        XCTAssertEqual(stats.floorDemotedObservations, 0)
        XCTAssertEqual(stats.bridgeHeldObservations, 0,
                       "the backfilled frame must NOT read as bridged — the accounting lie the gate found")

        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineOnlyTheBackfillTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")

        let result = try store.reconcileRuleEpoch()

        XCTAssertEqual(result.enqueued, [id],
                       "a clip the backfill would newly clear must re-develop, not be re-stamped as unchanged")
        XCTAssertTrue(result.confirmedUnchanged.isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed)
    }
}
