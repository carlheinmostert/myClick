import XCTest
import CoreGraphics
import CryptoKit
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

    /// A FIXED store key for the test instance (XCTest builds a fresh instance per test method, and `dir` is
    /// fresh with it), so the suite can open the same sealed sidecars the store writes. `ruleEpochWaived` has
    /// no store accessor — deliberately, it is not a thing the app reads back — and inventing one just to
    /// observe it would be test machinery in production. The sidecar IS the record; this reads it.
    private let storeKey = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rule-epoch-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider(key: storeKey))
    }

    /// The store's own sidecar journal, opened under the same key.
    private func journal() -> PocketJournal { PocketJournal(directory: dir, storeKey: storeKey) }

    /// One item's persisted record, straight off disk.
    private func record(_ id: UUID) throws -> PocketRecord {
        try XCTUnwrap(try journal().loadOne(id), "the sidecar must still be there")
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

    // MARK: - A9x: THE LEAK BOUNDARY — a clip owing a rule catch-up cannot be sent out

    /// A clip in the one state the boundary is for, reached the only way the app ever reaches it: the
    /// reconciler proved today's rule changes this clip's pixels and journaled the ask. Until that
    /// re-development lands, the render on disk is the OLD, looser-rule one — whole, and wrong.
    @discardableResult
    private func clipOwingACatchUp(_ store: EncryptedPocketStore) throws -> UUID {
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        XCTAssertEqual(try store.reconcileRuleEpoch().enqueued, [id], "precondition: the catch-up is owed")
        XCTAssertEqual(try record(id).reRenderOwed, true)
        return id
    }

    /// APPLE PHOTOS IS ONE OF THE TWO ONE-WAY DOORS: a save can sync to iCloud and cannot be taken back. The
    /// gesture gate stops the flick, but the store refuses independently so no future UI route can go around it.
    func test_saveOneToPhotos_refusesAClipOwingARuleCatchUp() async throws {
        let store = try makeStore()
        let id = try clipOwingACatchUp(store)
        let videoSaver = LeakGateVideoSaver()
        let photoSaver = LeakGatePhotoSaver()

        do {
            try await store.saveOneToPhotos(id, using: photoSaver, videoSaver: videoSaver)
            XCTFail("the superseded render must not reach Apple Photos while its replacement is owed")
        } catch let error as StoreError {
            XCTAssertEqual(error, .renderCatchUpInFlight(id), "and it must say WHY, not fail vaguely")
        }

        XCTAssertTrue(videoSaver.savedBytes.isEmpty, "nothing was handed to the saver on the way to the throw")
        XCTAssertTrue(photoSaver.saved.isEmpty)
        XCTAssertFalse(try record(id).savedToPhotos, "and the item is not marked as saved")
    }

    /// THE OTHER ONE-WAY DOOR: a Stream publish has reached other people's devices. `sealableReviewedCopy` is
    /// the seam every Click publish decrypts through, so the refusal belongs there rather than in the caller.
    func test_sealableReviewedCopy_refusesAClipOwingARuleCatchUp() throws {
        let store = try makeStore()
        let id = try clipOwingACatchUp(store)

        XCTAssertThrowsError(try store.sealableReviewedCopy(for: id)) { error in
            XCTAssertEqual(error as? StoreError, .renderCatchUpInFlight(id))
        }
    }

    /// AND THE GATE LIFTS THE MOMENT THE REPLACEMENT LANDS — it is a hold, not a quarantine. The bytes that go
    /// out afterwards are the NEW render's, which is the whole point of holding them back.
    func test_saveOneToPhotos_succeedsWithTheNewRender_onceTheCatchUpLands() async throws {
        let store = try makeStore()
        let id = try clipOwingACatchUp(store)
        let freshRender = Data([9, 9, 9, 9])
        try store.setVideoRender(id: id, renderMovie: freshRender, posterRender: solid(16, 90), faces: [],
                                 videoTracks: timelineTheRuleCannotTouch())
        let videoSaver = LeakGateVideoSaver()

        try await store.saveOneToPhotos(id, using: LeakGatePhotoSaver(), videoSaver: videoSaver)

        XCTAssertEqual(videoSaver.savedBytes, [freshRender],
                       "the catch-up render is what goes to My Photos — never the superseded one")
    }

    /// The Stream half of the same lift.
    func test_sealableReviewedCopy_succeedsWithTheNewRender_onceTheCatchUpLands() throws {
        let store = try makeStore()
        let id = try clipOwingACatchUp(store)
        let freshRender = Data([9, 9, 9, 9])
        try store.setVideoRender(id: id, renderMovie: freshRender, posterRender: solid(16, 90), faces: [],
                                 videoTracks: timelineTheRuleCannotTouch())

        guard case .video(let movie, _, _) = try store.sealableReviewedCopy(for: id) else {
            return XCTFail("a developed video seals as a video copy")
        }
        XCTAssertEqual(movie, freshRender)
    }

    /// THE GATE IS KEYED ON THE ASK, NOT ON THE STAMP. A legacy clip carries no stamp at all and can never
    /// carry one (no sealed timeline to judge it by), so an epoch-keyed gate would lock it out of both
    /// outbound paths forever — a silent, permanent quarantine of the photographer's own photos.
    func test_theLeakBoundary_doesNotHoldAStaleStampedClipThatOwesNothing() async throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleCannotTouch())
        try store.forceRuleEpochForTesting(id: id, epoch: nil)      // the legacy shape: unknown, not current
        let videoSaver = LeakGateVideoSaver()

        try await store.saveOneToPhotos(id, using: LeakGatePhotoSaver(), videoSaver: videoSaver)
        XCTAssertEqual(videoSaver.savedBytes, [Data([4, 5, 6])])
        XCTAssertNoThrow(try store.sealableReviewedCopy(for: id))
    }

    // MARK: - A9x: "Keep this version" — the waiver settles ONE rule, not the clip

    /// THE LOOP THIS ENDS. Dismissing a failed catch-up used to clear only the failure — the one clause making
    /// the reconciler skip the clip — leaving the rule stamp stale. The next open re-marked it owed and the
    /// next launch re-ran the very develop the photographer had just declined, forever, at minutes a clip.
    func test_reconcile_leavesAWaivedClipAlone() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")

        store.waiveRuleEpoch(id: id)

        XCTAssertEqual(try record(id).ruleEpochWaived, VideoVerdictRuleEpoch.current)
        XCTAssertNil(try record(id).renderFailure, "the notice goes down with the ask")

        let result = try store.reconcileRuleEpoch()

        XCTAssertTrue(result.enqueued.isEmpty, "the offer was made and declined — it must not be re-offered")
        XCTAssertNil(try record(id).reRenderOwed)
        XCTAssertEqual(try store.renderRuleEpoch(for: id), "older-rule",
                       "declining is NOT the same as being current — these pixels were not made under this rule")
    }

    /// A WAIVER SETTLES ONE RULE, NOT THE CLIP. A later tightening mints a different epoch, and the clip that
    /// declined the previous one is asked again. Driven here by parking an older value in the record, because
    /// `VideoVerdictRuleEpoch.current` is derived from the shipped dials and cannot be moved from a test.
    func test_reconcile_reOffersAWaivedClipUnderANewerRule() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        store.waiveRuleEpoch(id: id)
        XCTAssertTrue(try store.reconcileRuleEpoch().enqueued.isEmpty, "precondition: settled under this rule")

        var stale = try record(id)
        stale.ruleEpochWaived = "the-rule-they-declined"            // i.e. today's rule is a LATER one
        try journal().upsert(stale)

        XCTAssertEqual(try store.reconcileRuleEpoch().enqueued, [id],
                       "a new rule is a new ask — the old refusal does not answer it")
        XCTAssertEqual(try record(id).reRenderOwed, true)
    }

    /// A render that actually LANDS spends the waiver with it: these pixels are made under the current rule
    /// now, so the record of a declined offer has nothing left to suppress. Left behind, it would silently
    /// suppress the NEXT rule's ask on a clip that had answered this one.
    func test_setVideoRender_spendsTheWaiver() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        store.waiveRuleEpoch(id: id)
        XCTAssertEqual(try record(id).ruleEpochWaived, VideoVerdictRuleEpoch.current, "precondition: waived")

        try store.setVideoRender(id: id, renderMovie: Data([7, 7]), posterRender: solid(16, 90), faces: [],
                                 videoTracks: timelineTheRuleCannotTouch())

        XCTAssertNil(try record(id).ruleEpochWaived)
        XCTAssertEqual(try store.renderRuleEpoch(for: id), VideoVerdictRuleEpoch.current)
    }

    /// THE PRECONDITION GUARD. `dismissReRenderFailure` gates only on "video, not first-rendering", so without
    /// this a stray call would write a durable waiver where today it writes nothing at all — silently
    /// suppressing a catch-up nobody was ever shown.
    func test_waiveRuleEpoch_writesNothingWithoutARecordedFailure() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")

        store.waiveRuleEpoch(id: id)

        XCTAssertNil(try record(id).ruleEpochWaived, "no notice was answered, so nothing is settled")
        XCTAssertEqual(try store.reconcileRuleEpoch().enqueued, [id], "and the ask still stands")
    }

    /// THE CORRECTION CASE. Dismissal is reachable for all four re-development shapes, and only a RULE
    /// obligation can be waived: a clip already stamped current owes no rule catch-up, so declining its
    /// correction re-render must not mint a waiver that would suppress the NEXT rule's ask.
    func test_waiveRuleEpoch_doesNotWaiveACurrentStampedClip() throws {
        let store = try makeStore()
        let id = try putDevelopedVideo(store, timeline: timelineTheRuleTouches())   // stamped CURRENT by the render
        XCTAssertEqual(try store.renderRuleEpoch(for: id), VideoVerdictRuleEpoch.current)
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")

        store.waiveRuleEpoch(id: id)

        XCTAssertNil(try record(id).ruleEpochWaived,
                     "no rule ask was ever made on this clip — declining a correction must not answer one")
        XCTAssertNil(try record(id).renderFailure, "the notice still goes down, exactly as before")
    }
}

// MARK: - Test doubles

/// Its own copies rather than sharing another suite's file-private spies, for the same reason
/// `RenderAgainSessionTests` keeps its own obscurer.
private final class LeakGateVideoSaver: VideoSaving {
    private(set) var savedBytes: [Data] = []
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        savedBytes.append(try Data(contentsOf: url))
    }
}

private final class LeakGatePhotoSaver: PhotoSaving {
    private(set) var saved: [CGImage] = []
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved.append(image) }
}
