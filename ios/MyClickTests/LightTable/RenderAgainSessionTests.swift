import XCTest
import CoreGraphics
@testable import MyClick

/// A-T91 — "RENDER AGAIN" as the SESSION sees it: the toolbar's permanent repair action that puts a finished
/// clip through the developer once more, from its SEALED ORIGINAL, with the verdicts it already has.
///
/// WHY THIS EXISTS. The A87 verdict fix (evidence-local clearance) changes pixels only for renders that happen
/// AFTER it landed, and nothing re-enqueues an already-finished render — so a clip rendered under the old rule
/// keeps the old rule in its pixels forever, and Carl cannot re-shoot the crossing clip that proved the defect.
/// `showAnywayTrack` / `obscureTrack` already own the re-render mechanism (persist a timeline, re-enqueue, the
/// worker skips Pass 1 via `timelineOverride` and re-renders Pass 2 from the sealed original), but both MUTATE
/// a verdict on the way. `renderAgain` is that mechanism with the mutation removed: re-enqueue, timeline
/// untouched, current rules re-applied.
///
/// The laws pinned here:
///   1. It enqueues exactly the asked-for clip, through the same late-bound `requestReRender` seam.
///   2. It mutates NOTHING — the sealed timeline is byte-identical before and after the ask.
///   3. A second ask while a render of the clip is outstanding is a NO-OP (single enqueue, no queue
///      corruption) — the worker's `enqueue` de-duplicates its waiting queue but not the render in flight,
///      so the session must refuse before the seam.
///   4. It is HIDDEN (not disabled) where the path does not exist: a still, a clip on its first render,
///      a developed legacy clip with no sealed timeline, an item whose sealed original is gone.
///   5. The A-T91 shape: on a sealed timeline whose `clearanceStats` say the current rule changes pixels,
///      the re-render's blur boxes differ from the old render's on exactly the demoted frames.
///   6. Its failure modes are LOUD: a failed re-render is recorded against the developed frame (the old
///      `.rendering` guard silently dropped it), the photographer can put the notice down and keep the
///      version they have, and a background expiry parks the ask for the next foreground instead of
///      silently discarding it.
@MainActor
final class RenderAgainSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    private let personA = UUID()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rats-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 16) -> CGImage {
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    private func loadedSession() throws -> (LightTableSession, EncryptedPocketStore) {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: RenderAgainPassthroughObscurer())
        return (session, store)
    }

    /// A DEVELOPED clip — sealed original plus a produced render, exactly the state every finished video item
    /// on the table is in and the only state "Render again" is for.
    private func renderedClip(in s: EncryptedPocketStore,
                              timeline: VideoTrackTimeline? = nil) throws -> UUID {
        let id = try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                         placeholderThumbnail: img())
        try s.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32), posterRender: img(),
                             faces: [], videoTracks: timeline)
        return id
    }

    private func rect(_ i: Int) -> CGRect { CGRect(x: 10 + i, y: 10, width: 20, height: 20) }

    private func obs(_ frame: Int, sim: Double, match: Bool = false) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect(frame), isMatch: match,
                              similarity: sim, personID: match ? personA : nil,
                              personName: match ? "Carl" : nil, associationAmbiguous: false,
                              corroboration: nil)
    }

    /// The A-T91 fixture: a KEPT track whose head frames carry genuine matches and whose tail sits cleanly
    /// under the corroboration floor — the handoff-defect shape the crossing clip proved on device. The old
    /// whole-track rule shipped every one of these frames clear; the current rule demotes the tail.
    private func handoffTimeline() -> VideoTrackTimeline {
        let track = VideoTrack(id: UUID(),
                               observations: [obs(0, sim: 0.5, match: true), obs(1, sim: 0.5, match: true),
                                              obs(2, sim: 0.07), obs(3, sim: 0.07), obs(4, sim: 0.07)],
                               personID: personA, personName: "Carl", verdict: .keep)
        return VideoTrackTimeline(tracks: [track])
    }

    /// Deterministic bytes for a sealed timeline, for the mutates-nothing law. Sorted keys so two encodes of
    /// an EQUAL value cannot differ by dictionary order.
    private func bytes(of timeline: VideoTrackTimeline) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(timeline)
    }

    // MARK: - Law 1: the ask reaches the worker seam, for the asked-for clip

    func test_renderAgain_enqueuesTheAskedForClip() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        XCTAssertTrue(session.renderAgain(id: id))

        XCTAssertEqual(reRendered, [id],
                       "the ask must reach the worker through the same seam every other re-render uses")
    }

    // MARK: - Law 2: it mutates nothing

    /// UNLIKE Show-anyway / re-blur, which persist an edited timeline before re-enqueueing, "Render again"
    /// re-enqueues and touches nothing — re-applying the CURRENT rules to the SEALED record is the worker's
    /// job (`timelineOverride`), and a mutation here would change the record the repair exists to re-read.
    func test_renderAgain_leavesTheSealedTimelineByteIdentical() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        session.requestReRender = { _ in }
        let sealedBefore = try bytes(of: XCTUnwrap(try store.videoTracks(for: id)))
        let inMemoryBefore = session.frames.first { $0.id == id }?.videoTracks

        XCTAssertTrue(session.renderAgain(id: id))

        XCTAssertEqual(try bytes(of: XCTUnwrap(try store.videoTracks(for: id))), sealedBefore,
                       "the sealed timeline is the record the re-render re-reads — the ask must not edit it")
        XCTAssertEqual(session.frames.first { $0.id == id }?.videoTracks, inMemoryBefore,
                       "and the in-memory frame must not drift from the sealed record either")
    }

    // MARK: - Law 3: a second ask while a render is outstanding is a single enqueue

    /// The worker's `enqueue` de-duplicates its WAITING queue but deliberately not the render in flight (a
    /// Resume must be able to re-enqueue the clip the worker is still unwinding from a cancel) — so the
    /// session must refuse the second ask itself, at the worker-queue truth, or the tap queues a second
    /// identical pass behind the first.
    func test_renderAgain_whileARenderIsOutstanding_staysASingleEnqueue() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        var outstanding = false
        session.requestReRender = { reRendered.append($0); outstanding = true }
        session.isRenderOutstanding = { _ in outstanding }

        XCTAssertTrue(session.renderAgain(id: id))
        XCTAssertFalse(session.renderAgain(id: id), "the second tap must refuse, not enqueue")

        XCTAssertEqual(reRendered, [id], "one tap, one enqueue — a doubled tap must not double the work")
    }

    /// The published in-flight mirror refuses too — it is the truth that drives the repaint, and in headless
    /// use (no worker closure bound) it is the only busy signal there is.
    func test_renderAgain_whileTheClipIsThePublishedInFlightRender_refuses() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }
        session.renderInFlightID = id

        XCTAssertFalse(session.renderAgain(id: id))
        XCTAssertTrue(reRendered.isEmpty)
    }

    /// A clip the photographer PAUSED is theirs to resume — the A72 rule. "Render again" restarting it would
    /// silently undo their pause through an unrelated control.
    func test_renderAgain_onAClipThePhotographerPaused_refuses() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }
        session.cancelRender = { _ in }
        session.pauseRender(id: id)

        XCTAssertFalse(session.renderAgain(id: id))
        XCTAssertTrue(reRendered.isEmpty, "their pause must survive this control too")
    }

    // MARK: - Law 4: hidden where the path does not exist

    /// A STILL has no worker pass and no Pass-1/Pass-2 verdict machinery — it is corrected in place through
    /// the CGImage pipeline. The action is HIDDEN for it (founder call: a disabled control whose limit never
    /// resolves is a mystery, unlike the stills-only tools' disable-with-reason which the medium explains).
    func test_renderAgain_isNotOfferedForAStill() throws {
        let (session, store) = try loadedSession()
        let id = try store.putUndecided(original: img(), render: img(), faces: [])
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        XCTAssertFalse(session.canRenderAgain(id))
        XCTAssertFalse(session.renderAgain(id: id), "the seam must refuse even if a surface forgets the gate")
        XCTAssertTrue(reRendered.isEmpty)
    }

    /// A clip on its FIRST render has nothing to render AGAIN — the render it would ask for is the one
    /// already running (or owed to the launch drain).
    func test_renderAgain_isNotOfferedWhileTheFirstRenderIsStillOwed() throws {
        let (session, store) = try loadedSession()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: img())
        try session.load()

        XCTAssertFalse(session.canRenderAgain(id))
        XCTAssertFalse(session.renderAgain(id: id))
    }

    /// No sealed original, no offer. This cannot happen to a healthy pre-publish item (reconcile requires the
    /// original for a video to be intact, and only the whole-item shred deletes it) — so a missing blob means
    /// a torn pocket, and the honest response is absence, not a decrypt failure blaming the clip.
    func test_renderAgain_isNotOfferedWhenTheSealedOriginalIsGone() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).origvid.enc"))
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        XCTAssertFalse(session.canRenderAgain(id))
        XCTAssertFalse(session.renderAgain(id: id))
        XCTAssertTrue(reRendered.isEmpty)
    }

    func test_renderAgain_isOfferedForAHealthyDevelopedClip() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()

        XCTAssertTrue(session.canRenderAgain(id))
        XCTAssertFalse(session.isRenderAgainBusy(id), "nothing is outstanding in a headless session")
    }

    /// A developed LEGACY clip (pre-#665) has no sealed timeline, and the worker's re-render contract now
    /// refuses to run without one (`sealedTimelineMissing` — re-running Pass 1 would re-derive sealed
    /// verdicts). Offering a button that can only fail is worse than absence, so the action is HIDDEN for
    /// it — the same founder call as the still's.
    func test_renderAgain_isNotOfferedForALegacyClipWithNoSealedTimeline() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)   // timeline: nil — the legacy shape
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        XCTAssertFalse(session.canRenderAgain(id))
        XCTAssertFalse(session.renderAgain(id: id))
        XCTAssertTrue(reRendered.isEmpty)
    }

    // MARK: - Law 6: the failure modes are loud

    /// A failed re-render lands on a DEVELOPED (`.undecided`) frame. `markRenderFailed` used to guard on
    /// `.rendering` and silently return — the worker had persisted the failure, but the session recorded
    /// nothing, no surface changed, and the tile simply re-enabled: a button that visibly did nothing.
    func test_aFailedReRender_isRecordedAgainstTheDevelopedFrame() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()

        session.markRenderFailed(id: id, reason: "sealed timeline missing", terminal: false)

        XCTAssertEqual(session.renderFailures[id], "sealed timeline missing",
                       "the old `.rendering` guard dropped exactly this — the silent nothing the brief forbids")
        XCTAssertFalse(session.terminalRenderFailures.contains(id))
    }

    /// "Keep this version" — the way out the FIRST-render failure tile deliberately lacks. It puts the notice
    /// down, keeps the developed render, and clears the persisted record so the answered notice does not
    /// resurrect from the load-time seed on the next launch.
    func test_dismissReRenderFailure_keepsTheCurrentVersion_andDoesNotResurrectOnReload() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        session.markRenderFailed(id: id, reason: "boom", terminal: true)

        session.dismissReRenderFailure(id: id)

        XCTAssertNil(session.renderFailures[id], "the notice is down")
        XCTAssertFalse(session.terminalRenderFailures.contains(id))
        // The persisted record went with it: a fresh session's seed must not re-raise an answered notice.
        let (reopened, _) = try loadedSession()
        try reopened.load()
        XCTAssertNil(reopened.renderFailures[id])
        XCTAssertFalse(reopened.terminalRenderFailures.contains(id))
    }

    /// A9x — "KEEP THIS VERSION" SETTLES THE RULE ASK, NOT JUST THE NOTICE.
    ///
    /// The defect: dismissing cleared the failure — the ONLY clause making the reconciler skip the clip — while
    /// leaving the rule stamp stale. The next open re-marked the clip as owing the develop the photographer had
    /// just declined, and the next launch re-ran it, forever, at a Pass-2 re-encode each time. Pinned HERE as
    /// well as at the store so the session and store halves cannot drift: the session must call the waiver, not
    /// the plain failure-clear that reads almost identically at the call site.
    func test_dismissReRenderFailure_waivesTheRuleAsk_soTheNextOpenDoesNotReOfferIt() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try store.forceRuleEpochForTesting(id: id, epoch: "older-rule")
        try session.load()          // the open reconciles: this clip's pixels change under today's rule
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed,
                      "precondition: the catch-up is owed, which is what the photographer is declining")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        session.markRenderFailed(id: id, reason: "boom", terminal: true)

        session.dismissReRenderFailure(id: id)

        XCTAssertNil(session.renderFailures[id], "the notice is down")
        XCTAssertTrue(try store.reconcileRuleEpoch().enqueued.isEmpty,
                      "a declined ask must not be re-offered on the next open — that was the forever-loop")
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).reRenderOwed,
                       "and the clip is not left marked as owing the develop they declined")
    }

    /// The dismissal is the RE-render shape's alone: a `.rendering` frame's failure has no version to keep,
    /// and putting its notice down would leave the frame with no state at all (A13's ways out stay Retry or
    /// the swipe-up cut).
    func test_dismissReRenderFailure_refusesForAFirstRenderFailure() throws {
        let (session, store) = try loadedSession()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: img())
        try session.load()
        session.markRenderFailed(id: id, reason: "boom")

        session.dismissReRenderFailure(id: id)

        XCTAssertEqual(session.renderFailures[id], "boom",
                       "a first render's failure must keep saying so — there is no version to keep instead")
    }

    /// A fresh ask puts the previous attempt's failure notice down, exactly as `retryRender` does — work is
    /// genuinely under way again, so the overlay must not keep reporting the attempt this replaces.
    func test_renderAgain_withdrawsAStaleFailureNotice() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        session.requestReRender = { _ in }
        session.markRenderFailed(id: id, reason: "boom")

        XCTAssertTrue(session.renderAgain(id: id))

        XCTAssertNil(session.renderFailures[id])
    }

    /// A72 on a re-render: iOS taking the background time back must PARK the ask, not discard it. The old
    /// `.rendering` guard dropped the developed frame, so the id never entered the paused sets, the next
    /// foreground resumed nothing, and the ask evaporated with no state and no message.
    func test_backgroundExpiry_parksAReRender_andTheForegroundResumesIt() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        session.markRenderPausedForBackground(id: id)

        XCTAssertTrue(session.pausedRenders.contains(id), "parked, visibly — not evaporated")
        XCTAssertTrue(session.backgroundPausedRenders.contains(id))
        XCTAssertTrue(session.isRenderAgainBusy(id),
                      "a parked re-render is still owed — the tile must not invite a second ask")

        session.resumeRendersPausedForBackground()

        XCTAssertEqual(reRendered, [id], "the foreground picks the ask back up, exactly as a first render")
        XCTAssertFalse(session.pausedRenders.contains(id))
        XCTAssertFalse(session.backgroundPausedRenders.contains(id))
    }

    // MARK: - Law 5: the A-T91 shape — the re-render's pixels differ where the rule says they must

    /// THE POINT OF THE BUTTON. The sealed timeline is handed back to Pass 2 as a `timelineOverride`, and the
    /// corroboration floor is enforced at verdict-APPLICATION time — so the re-render reads `blurBoxes` off
    /// this exact sealed record under the CURRENT rule. On the handoff fixture the old whole-track rule drew
    /// NO boxes anywhere (verdict `.keep` cleared every observed frame — the device-proven defect); the
    /// current rule demotes the uncorroborated tail. `clearanceStats` sizes that difference, and the demoted
    /// frames' boxes are exactly where the new render's pixels diverge from the old render's.
    func test_renderAgain_reappliesTheCurrentRule_blurBoxesDifferOnDemotedFramesOnly() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store, timeline: handoffTimeline())
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        XCTAssertTrue(session.renderAgain(id: id))
        XCTAssertEqual(reRendered, [id])

        let sealed = try XCTUnwrap(try store.videoTracks(for: id),
                                   "the sealed timeline is what the worker re-reads — it must still be there")
        XCTAssertEqual(sealed.tracks.first?.verdict, .keep,
                       "the OLD rule cleared on this whole-track verdict alone — that render's frames carried "
                       + "no boxes, which is the before half of the A-T91 comparison")
        let stats = sealed.clearanceStats()
        XCTAssertEqual(stats.floorDemotedObservations, 3,
                       "the rule says these pixels change — a re-render of a clip with zero demotions would "
                       + "prove nothing")
        for frame in 0...1 {
            XCTAssertTrue(sealed.blurBoxes(onFrame: frame).isEmpty,
                          "frame \(frame) carries its own evidence and must render exactly as the old pass did")
        }
        for frame in 2...4 {
            XCTAssertEqual(sealed.blurBoxes(onFrame: frame), [rect(frame)],
                           "frame \(frame) is demoted — the re-render must now cover what the old render "
                           + "shipped clear")
        }
    }
}

/// The session needs an obscurer to construct; nothing here exercises obscuring. Its own copy rather than
/// sharing another suite's file-private stub, for the same reason `RenderControlSessionTests` keeps one.
private struct RenderAgainPassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
