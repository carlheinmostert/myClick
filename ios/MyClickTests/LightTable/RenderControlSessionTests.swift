import XCTest
import CoreGraphics
@testable import MyClick

/// Pause, resume and discard as the SESSION sees them, plus the live frame the rendering tile shows.
///
/// WHY THESE EXIST. Carl was trapped on device by a 3758-frame clip: it held the render worker, every clip he
/// recorded afterwards queued behind it and would not render at all, and there was no pause, no cancel and no
/// way to discard it. Force-quitting was the worst option available, because nothing is checkpointed and the
/// launch drain re-enqueues unfinished clips. These pin the session half of the way out.
@MainActor
final class RenderControlSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rcst-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 16) -> CGImage {
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    /// A clip that is STILL RENDERING — `putRenderingVideo` with no `setVideoRender` after it, which is exactly
    /// the state Carl was stuck in.
    private func renderingClip(in s: EncryptedPocketStore) throws -> UUID {
        try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32), placeholderThumbnail: img())
    }

    private func loadedSession() throws -> (LightTableSession, EncryptedPocketStore) {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: RenderControlPassthroughObscurer())
        return (session, store)
    }

    // MARK: - Pause

    /// A pause must actually reach the worker. The whole point is getting the worker BACK — a pause that only
    /// flipped a flag in the UI would leave the queue exactly as jammed as before, which is the trap not the fix.
    func test_pause_asksTheWorkerToStop_andMarksTheClipPaused() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var cancelled: [UUID] = []
        session.cancelRender = { cancelled.append($0) }

        session.pauseRender(id: id)

        XCTAssertEqual(cancelled, [id], "a pause that never reaches the worker leaves the queue jammed")
        XCTAssertTrue(session.pausedRenders.contains(id))
    }

    /// A paused clip must be distinguishable from one merely waiting its turn. Under the no-silent-fallbacks
    /// rule a clip set aside indefinitely cannot look identical to one that is queued, or to one that is broken.
    func test_aPausedClip_isDistinguishableFromAnotherRenderingClip() throws {
        let (session, store) = try loadedSession()
        let paused = try renderingClip(in: store)
        let other = try renderingClip(in: store)
        try session.load()
        session.cancelRender = { _ in }

        session.pauseRender(id: paused)

        XCTAssertTrue(session.pausedRenders.contains(paused))
        XCTAssertFalse(session.pausedRenders.contains(other))
    }

    // MARK: - Resume

    func test_resume_putsTheClipBackInTheQueue_andClearsThePausedMark() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.cancelRender = { _ in }
        session.requestReRender = { reRendered.append($0) }

        session.pauseRender(id: id)
        session.resumeRender(id: id)

        XCTAssertEqual(reRendered, [id])
        XCTAssertFalse(session.pausedRenders.contains(id))
    }

    /// Resuming something never paused must do nothing, rather than quietly enqueueing a SECOND render of a clip
    /// that is already turning over.
    func test_resume_onAClipThatWasNotPaused_doesNothing() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        session.resumeRender(id: id)

        XCTAssertTrue(reRendered.isEmpty)
    }

    // MARK: - Cutting a clip that is still rendering

    /// A56 — these two used to test `discardRender`, the tile's x button. They are kept and renamed rather than
    /// deleted, because what they assert is still required: cutting a rendering clip must free the worker at
    /// once. What CHANGED is that stopping the work is now ALL this function does. `discardRender` also called
    /// `requestShred` and stopped there, which only ARMED a shred nothing ever committed (A54) — so the original
    /// was never destroyed, came back on the next launch, and re-rendered. Destruction now runs through the
    /// ordinary swipe-up cut, which owns the real crypto-shred, the undo window and the background safety net.
    ///
    /// Freeing the worker IMMEDIATELY rather than at the end of the 4-second undo window is Carl's call, on the
    /// grounds that somebody destroying a clip wants the worker back now.
    func test_cut_stopsTheWorkAtOnce_notAfterTheUndoWindow() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var cancelled: [UUID] = []
        session.cancelRender = { cancelled.append($0) }

        session.stopRenderForCut(id: id)

        XCTAssertEqual(cancelled, [id],
                       "waiting for the undo window keeps the worker busy for the four seconds the user is "
                       + "trying to get it back")
    }

    /// Cutting a paused clip must clear the paused mark too, or it lingers as a ghost of an item that no
    /// longer exists.
    func test_cut_onAPausedClip_clearsThePausedMark() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        session.cancelRender = { _ in }

        session.pauseRender(id: id)
        session.stopRenderForCut(id: id)

        XCTAssertFalse(session.pausedRenders.contains(id))
    }

    // MARK: - A69/A13: a failure that repeats stops being retried

    /// RETRY RUNS THE SAME CODE OVER THE SAME BYTES, so a deterministic failure will never succeed no matter how
    /// many times it is pressed. A69's throw (a Pass-2 obscure failure now ends the render rather than writing
    /// the frame in the clear) is exactly that kind of failure. Once it has come back the same way, the offer is
    /// withdrawn — a button that cannot work is the app pretending it has an answer.
    func test_a69_aTerminalFailure_refusesToRetry() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        session.markRenderFailed(id: id, reason: "obscureFailed(frameIndex: 0, boxCount: 2)", terminal: true)
        session.retryRender(id: id)

        XCTAssertTrue(reRendered.isEmpty,
                      "retrying a clip that has already failed the same way twice burns a full recognition "
                      + "sweep to arrive in the same place")
        XCTAssertTrue(session.terminalRenderFailures.contains(id))
        XCTAssertNotNil(session.renderFailures[id], "and the tile must keep saying so, not go quiet")
    }

    /// A FIRST FAILURE STILL HAS A WAY BACK. One is bad luck — a writer stall, a device under load — and the
    /// photographer's own Retry is the right answer to it. Only the AUTOMATIC re-run stops at the first failure.
    func test_a69_aFirstFailure_stillRetries() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        session.markRenderFailed(id: id, reason: "writerFailed(stalled)", terminal: false)
        session.retryRender(id: id)

        XCTAssertEqual(reRendered, [id])
    }

    /// THE LAUNCH DRAIN LEAVES A FAILED CLIP ALONE. It re-enqueued every `.rendering` item on every cold start,
    /// and a failure changed nothing on disk — so a clip that failed deterministically was re-analysed from
    /// scratch on every single launch, in the background, forever. This is the automatic loop, closed.
    func test_a69_theLaunchDrain_skipsAClipThatAlreadyFailed() throws {
        let (session, store) = try loadedSession()
        let failed = try renderingClip(in: store)
        let healthy = try renderingClip(in: store)
        try session.load()

        session.markRenderFailed(id: failed, reason: "obscureFailed(frameIndex: 0, boxCount: 2)")

        XCTAssertEqual(session.rendersOwedOnLaunch, [healthy],
                       "the drain must pick up clips that have never failed and nothing else")
        XCTAssertEqual(session.renderingVideoFrames.count, 2,
                       "both are still `.rendering` — the drain's restraint is the change, not the state")
    }

    /// AND THE FAILURE SURVIVES THE PROCESS. Held only in memory, it is forgotten on the next launch and the
    /// drain re-runs the same doomed clip — which is the whole defect. Loading a pocket whose sidecar carries a
    /// recorded failure must restore both the message and the terminal verdict.
    func test_a69_aRecordedFailure_survivesAReload() throws {
        let (first, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try first.load()
        _ = try store.recordRenderFailure(id: id, reason: "obscureFailed(frameIndex: 0, boxCount: 2)",
                                          signature: "VideoRenderError.obscureFailed")
        _ = try store.recordRenderFailure(id: id, reason: "obscureFailed(frameIndex: 0, boxCount: 2)",
                                          signature: "VideoRenderError.obscureFailed")

        let reopened = LightTableSession(store: store, obscurer: RenderControlPassthroughObscurer())
        try reopened.load()

        XCTAssertEqual(reopened.renderFailures[id], "obscureFailed(frameIndex: 0, boxCount: 2)",
                       "a failure the app forgets is a failure the launch drain runs again")
        XCTAssertTrue(reopened.terminalRenderFailures.contains(id),
                      "the terminal verdict must survive too, or the offer to Retry comes back on every launch")
        XCTAssertTrue(reopened.rendersOwedOnLaunch.isEmpty)
    }

    /// THE CUT IS THE WAY OUT, AND IT MUST STILL WORK ON A CLIP NOTHING ELSE CAN FIX. This is the sentence the
    /// terminal tile prints, so it has to be true: the swipe-up cut reaches the worker and destroys the item.
    func test_a69_aTerminallyFailedClip_isStillDestroyedByTheCut() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var cancelled: [UUID] = []
        session.cancelRender = { cancelled.append($0) }
        session.markRenderFailed(id: id, reason: "obscureFailed(frameIndex: 0, boxCount: 2)", terminal: true)

        // The cut, exactly as the swipe-up performs it: stop the work, arm the shred, commit it.
        session.stopRenderForCut(id: id)
        session.requestShred(id)
        try session.confirmShred(id)

        XCTAssertEqual(cancelled, [id], "the cut must free the worker, terminal failure or not")
        XCTAssertFalse(session.frames.contains { $0.id == id }, "the clip must actually leave the table")
        XCTAssertTrue(try store.loadAll().allSatisfy { $0.id != id }, "and actually leave the pocket")
        XCTAssertNil(session.renderFailures[id], "its failure state goes with it")
        XCTAssertFalse(session.terminalRenderFailures.contains(id))
    }

    // MARK: - A72 (repaired): the clip iOS parked while the app was away

    /// iOS TAKING THE BACKGROUND TIME BACK IS NOT A FAILURE, AND THIS IS THE STATE THAT SAYS SO.
    ///
    /// A72's first cut sent an expiry to `markRenderFailed`, which raises "Couldn't finish this video / Nothing
    /// was saved to Photos" with a Retry — at a photographer whose only act was putting the phone in a pocket.
    /// Before A72 that act simply froze the render (iOS suspends the process) and it finished when they came
    /// back. The clip is set aside instead, in the same state a deliberate Pause uses, and the live frame goes
    /// with it because a frozen picture of stopped work is the same lie either way.
    func test_a72_backgroundPause_parksTheClipRatherThanFailingIt() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        session.updateLatestRenderedFrame(id: id, image: img())

        session.markRenderPausedForBackground(id: id)

        XCTAssertTrue(session.pausedRenders.contains(id), "it must read as set aside, not as broken")
        XCTAssertTrue(session.backgroundPausedRenders.contains(id),
                      "without this the app cannot tell iOS's decision from the photographer's, so it cannot "
                      + "know which clips to pick back up")
        XCTAssertNil(session.renderFailures[id],
                     "an expiry must not raise the failure tile — nothing failed and there is nothing to retry")
        XCTAssertNil(session.latestRenderedFrame[id],
                     "a frozen picture of work that has stopped claims the render is still running")
    }

    /// THE APP COMES BACK, THE CLIP PICKS UP. This is the pre-A72 behaviour restored: background the phone,
    /// return, and the render carries on without anybody pressing anything.
    ///
    /// Automatic on purpose, and it is not Carl's manual-Retry rule in disguise: that rule exists because a
    /// FAILURE repeats, so re-running it loops against whatever broke. This interruption has just stopped being
    /// true, and the launch drain already re-enqueues every `.rendering` clip on a cold start with nobody
    /// pressing anything.
    func test_a72_returningToTheForeground_picksUpTheClipItParked() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.requestReRender = { reRendered.append($0) }

        session.markRenderPausedForBackground(id: id)
        session.resumeRendersPausedForBackground()

        XCTAssertEqual(reRendered, [id], "a clip iOS parked must start again on the next foreground")
        XCTAssertFalse(session.pausedRenders.contains(id))
        XCTAssertTrue(session.backgroundPausedRenders.isEmpty,
                      "a clip already resumed must not be owed a second automatic restart")
    }

    /// A CLIP THE PHOTOGRAPHER PAUSED IS NOT PICKED UP. They set it aside deliberately, and an app that quietly
    /// restarted it on the next foreground would be overruling them — and taking back the worker they were
    /// trying to free, which is the whole reason Pause exists.
    func test_a72_returningToTheForeground_leavesADeliberatelyPausedClipAlone() throws {
        let (session, store) = try loadedSession()
        let byUser = try renderingClip(in: store)
        let byTheSystem = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.cancelRender = { _ in }
        session.requestReRender = { reRendered.append($0) }

        session.pauseRender(id: byUser)
        session.markRenderPausedForBackground(id: byTheSystem)
        session.resumeRendersPausedForBackground()

        XCTAssertEqual(reRendered, [byTheSystem],
                       "the foreground restart must reach exactly the clips iOS parked and no others")
        XCTAssertTrue(session.pausedRenders.contains(byUser), "their own Pause must survive a foreground return")
    }

    /// PAUSING A CLIP iOS ALREADY PARKED HANDS THE DECISION BACK TO THE PHOTOGRAPHER. From that moment it is
    /// their pause, and the next foreground must not undo it behind them.
    func test_a72_aDeliberatePauseTakesOver_fromTheOneIOSMade() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.cancelRender = { _ in }
        session.requestReRender = { reRendered.append($0) }

        session.markRenderPausedForBackground(id: id)
        session.pauseRender(id: id)
        session.resumeRendersPausedForBackground()

        XCTAssertTrue(reRendered.isEmpty,
                      "the app restarted a clip the photographer had just paused, which silently undoes them")
        XCTAssertTrue(session.pausedRenders.contains(id))
    }

    /// A CUT CLIP IS NEVER PICKED UP. Left owed a restart, the next foreground would enqueue a render for a
    /// capture the photographer has just destroyed.
    func test_a72_cuttingAClipIOSParked_stopsItBeingPickedUp() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        var reRendered: [UUID] = []
        session.cancelRender = { _ in }
        session.requestReRender = { reRendered.append($0) }

        session.markRenderPausedForBackground(id: id)
        session.stopRenderForCut(id: id)
        session.resumeRendersPausedForBackground()

        XCTAssertTrue(reRendered.isEmpty, "a clip being destroyed must not be re-rendered on the next foreground")
        XCTAssertTrue(session.backgroundPausedRenders.isEmpty)
    }

    // MARK: - The live frame

    func test_theLatestRenderedFrame_isHeldForTheClip() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()

        session.updateLatestRenderedFrame(id: id, image: img())

        XCTAssertNotNil(session.latestRenderedFrame[id])
    }

    /// A frame for a clip the table does not hold must be ignored rather than accumulating — a render finishing
    /// just as its item is removed would otherwise leave an image nothing will ever clear.
    func test_aFrameForAnUnknownClip_isIgnored() throws {
        let (session, _) = try loadedSession()
        try session.load()

        session.updateLatestRenderedFrame(id: UUID(), image: img())

        XCTAssertTrue(session.latestRenderedFrame.isEmpty)
    }

    /// The frame must not outlive the work it was showing: a stale image on a finished tile claims a render is
    /// still running when it is not.
    func test_clearing_dropsTheFrame() throws {
        let (session, store) = try loadedSession()
        let id = try renderingClip(in: store)
        try session.load()
        session.updateLatestRenderedFrame(id: id, image: img())

        session.clearLatestRenderedFrame(id: id)

        XCTAssertNil(session.latestRenderedFrame[id])
    }
}

/// The session needs an obscurer to construct; nothing here exercises obscuring, so it hands the frame straight
/// back. Its own copy rather than sharing another suite's, because that one is file-private and reaching across
/// test files for a stub couples two suites that have nothing to do with each other.
private struct RenderControlPassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
