import XCTest
import CoreGraphics
@testable import MyClick

/// A91 — A RE-RENDER OF A DEVELOPED CLIP IS VISIBLE WHILE IT RUNS, AND ITS ASK IS NOT VOLATILE.
///
/// THE DEFECT THESE PIN (device build 2410, board test A-T93 Fail). Carl tapped Render again on his crossing
/// clip; the render ran about three minutes and completed while every surface showed nothing — the only
/// feedback in the app was the cascade entry reading "Rendering", inside a menu he had closed. He reasonably
/// read a working feature as a dead button. Traced to four sites: the tile's developing chrome mounted only
/// for `.rendering` frames, `updateRenderProgress` dropped every tick for a developed frame, the worker's
/// live picture was stored for any frame but drawn only inside the `.rendering` arm, and the ask itself
/// lived only in memory, so a process death forgot it.
///
/// The laws pinned here:
///   1. TICKS: a developed frame whose re-development is owed (`reDevelopingIDs`) stores progress ticks —
///      the A46/A47 bar, frame caption, and phase all fill exactly as a first render's do. A developed
///      frame NOT re-developing still drops ticks (the stale-callback protection is intact).
///   2. PREDICATE: `showsDevelopingChrome` — the single predicate both surfaces mount the developing
///      treatment on — answers yes for a `.rendering` frame AND for a re-developing developed frame.
///   3. FAIL-LOUD: `renderAgain` / `resumeRender` / `retryRender` with no `requestReRender` bound REFUSE
///      (false) instead of reporting success after a no-op — and mutate nothing on the way out.
///   4. LIFECYCLE: the id enters on accept (and on the Retry of a failed re-development), survives a pause
///      and a background park, and leaves on `applyVideoRender`, `markRenderFailed`, and `stopRenderForCut`
///      — no leaks; a stuck id would freeze developing chrome onto a finished clip forever.
///   5. DURABILITY: the accepted ask is journaled in the pocket (`reRenderOwed`), so a fresh session re-seeds
///      it (`reDevelopingIDs` + `reRendersOwedOnLaunch`, the launch drain's second set); the journal entry is
///      cleared by the landed render (`setVideoRender`) and by a recorded failure (`recordRenderFailure`).
///   6. RELOAD IS NOT A PROCESS DEATH (the repair round): `applyLoadedFrames` runs on EVERY table open, and
///      the Retry / #669 memberships are deliberately unjournaled — so a reload must PRESERVE a live
///      in-flight membership and must NOT resurrect the sidecar's stale failure record over running work.
///   7. THE #669 CORRECTION IS A RE-DEVELOPMENT TOO: `showAnywayTrack` / `obscureTrack` with a worker bound
///      wear the treatment from the accept; headless (no worker) they mount nothing, and across a simulated
///      kill only the persisted timeline edit survives — the documented honest limit.
@MainActor
final class ReDevelopChromeSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    private let personA = UUID()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rdct-\(UUID().uuidString)")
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
        let session = LightTableSession(store: store, obscurer: ReDevelopPassthroughObscurer())
        return (session, store)
    }

    /// A DEVELOPED clip — sealed original, sealed timeline, produced render — the only state "Render again"
    /// serves and therefore the only state a re-development can be owed on. `trackID` is accepted so the
    /// #669 correction tests can address the sealed track; every other caller keeps the default.
    private func renderedClip(in s: EncryptedPocketStore, trackID: UUID = UUID()) throws -> UUID {
        let track = VideoTrack(id: trackID,
                               observations: [VideoTrackObservation(frameIndex: 0,
                                                                    rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                                                                    isMatch: true, similarity: 0.5,
                                                                    personID: personA, personName: "Carl",
                                                                    associationAmbiguous: false,
                                                                    corroboration: nil)],
                               personID: personA, personName: "Carl", verdict: .keep)
        let id = try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                         placeholderThumbnail: img())
        try s.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32), posterRender: img(),
                             faces: [], videoTracks: VideoTrackTimeline(tracks: [track]))
        return id
    }

    // MARK: - Law 1: ticks land on a re-developing developed frame

    /// FAILED BEFORE A91 at `updateRenderProgress`'s `.rendering`-only guard: every tick of a re-render was
    /// discarded, so the bar, the frame caption, and the phase had nothing to draw for the whole render.
    func test_updateRenderProgress_storesTicksForAReDevelopingDevelopedFrame() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.updateRenderProgress(id: id, phase: .obscuring, fraction: 0.4,
                                     currentFrame: 4, totalFrames: 10)

        XCTAssertEqual(session.renderProgress[id], 0.4,
                       "a re-developing frame's ticks must fill the same bar a first render's do")
        XCTAssertEqual(session.renderPhases[id], .obscuring,
                       "and the phase caption with it — the A46/A47 chrome works unchanged")
        XCTAssertEqual(session.renderFrameCounts[id]?.current, 4)
        XCTAssertEqual(session.renderFrameCounts[id]?.total, 10)
    }

    /// The stale-callback protection is INTACT: a developed frame with NO re-development owed still drops a
    /// late worker tick, so a callback outliving its render cannot resurrect a bar on a finished clip.
    func test_updateRenderProgress_stillDropsTicksForADevelopedFrameAtRest() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()

        session.updateRenderProgress(id: id, phase: .obscuring, fraction: 0.4,
                                     currentFrame: 4, totalFrames: 10)

        XCTAssertNil(session.renderProgress[id], "a frame at rest must not grow a progress bar")
        XCTAssertNil(session.renderPhases[id])
        XCTAssertNil(session.renderFrameCounts[id])
    }

    // MARK: - Law 2: the chrome predicate

    /// FAILED BEFORE A91 at the tile's `.rendering`-only chrome arm: a re-developing developed frame drew no
    /// treatment at all. The predicate is the session's, shared by the strip and the loupe, so pinning it here
    /// pins both surfaces' keying.
    func test_showsDevelopingChrome_mountsForAReDevelopingDevelopedFrame() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })

        XCTAssertFalse(session.showsDevelopingChrome(frame),
                       "a developed clip at rest wears no developing treatment")

        XCTAssertTrue(session.renderAgain(id: id))

        XCTAssertTrue(session.showsDevelopingChrome(frame),
                      "from the instant the ask is accepted — queue wait included — the treatment mounts")
    }

    func test_showsDevelopingChrome_mountsForAFirstRenderThroughItsOwnState() throws {
        let (session, store) = try loadedSession()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: img())
        try session.load()
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })

        XCTAssertTrue(session.showsDevelopingChrome(frame),
                      "a first render's truth is its `.rendering` state — no set entry needed")
        XCTAssertTrue(session.reDevelopingIDs.isEmpty)
    }

    // MARK: - Law 3: fail-loud on a missing re-render route

    /// FAILED BEFORE A91: `requestReRender?(id)` no-opped on nil and `renderAgain` returned true anyway —
    /// success reported for an ask that went nowhere, the exact dead-button shape A-T93 failed on.
    func test_renderAgain_withNoReRenderRouteBound_refusesAndMutatesNothing() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        XCTAssertNil(session.requestReRender)

        XCTAssertFalse(session.renderAgain(id: id),
                       "an ask that cannot be enqueued must refuse, never report success")

        XCTAssertTrue(session.reDevelopingIDs.isEmpty, "nothing was asked, so nothing is owed")
        let (reopened, _) = try loadedSession()
        try reopened.load()
        XCTAssertTrue(reopened.reDevelopingIDs.isEmpty, "and nothing was journaled for a refused ask")
    }

    func test_resumeRender_withNoReRenderRouteBound_refusesAndStaysParked() throws {
        let (session, store) = try loadedSession()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: img())
        try session.load()
        session.cancelRender = { _ in }
        session.pauseRender(id: id)
        XCTAssertTrue(session.pausedRenders.contains(id))

        XCTAssertFalse(session.resumeRender(id: id))

        XCTAssertTrue(session.pausedRenders.contains(id),
                      "the clip stays visibly parked rather than silently unparked over a no-op")
    }

    func test_retryRender_withNoReRenderRouteBound_refusesAndKeepsTheFailureNotice() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.markRenderFailed(id: id, reason: "boom")

        XCTAssertFalse(session.retryRender(id: id))

        XCTAssertEqual(session.renderFailures[id], "boom",
                       "the notice must stay up — clearing it over a no-op would leave a silent nothing")
    }

    // MARK: - Law 4: lifecycle — no leaks, no early unmount

    func test_reDevelopingIDs_clearedWhenTheReRenderLands() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.applyVideoRender(id: id, poster: img(), faces: [])

        XCTAssertFalse(session.reDevelopingIDs.contains(id),
                       "the developing chrome unmounts on the same publish as the developed flip")
    }

    func test_reDevelopingIDs_clearedWhenTheReRenderFails_andRetryReenters() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.markRenderFailed(id: id, reason: "boom")

        XCTAssertFalse(session.reDevelopingIDs.contains(id),
                       "the failure overlay owns the tile now — developing chrome must stand down")

        XCTAssertTrue(session.retryRender(id: id))

        XCTAssertTrue(session.reDevelopingIDs.contains(id),
                      "a Retry of a failed re-development is itself a re-development and must wear the chrome")
    }

    func test_reDevelopingIDs_clearedOnTheCancelPath() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        session.cancelRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.stopRenderForCut(id: id)

        XCTAssertFalse(session.reDevelopingIDs.contains(id),
                       "a stuck id would freeze developing chrome onto whatever wears this id next")
    }

    /// A pause is NOT an ending: the parked re-development is still owed, and the chrome keeps saying so
    /// with the play glyph exactly as a paused first render does. Same for iOS taking the background time.
    func test_reDevelopingIDs_survivesAPauseAndABackgroundPark() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        session.cancelRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.pauseRender(id: id)
        XCTAssertTrue(session.reDevelopingIDs.contains(id), "a parked ask is still owed")

        XCTAssertTrue(session.resumeRender(id: id))
        XCTAssertTrue(session.reDevelopingIDs.contains(id))

        session.markRenderPausedForBackground(id: id)
        XCTAssertTrue(session.reDevelopingIDs.contains(id),
                      "iOS taking the background time back parks the ask; it does not end it")
    }

    // MARK: - Law 5: the ask survives the process — journaled, re-seeded, drained

    /// FAILED BEFORE A91 (the honest limit at `markRenderPausedForBackground`): the ask lived only in memory,
    /// so a kill anywhere between the tap and the landed render silently forgot it.
    func test_anAcceptedAsk_survivesASimulatedRelaunch_andIsOwedToTheLaunchDrain() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        // The process dies here. A fresh session is the relaunch.
        let (reopened, _) = try loadedSession()
        try reopened.load()

        XCTAssertTrue(reopened.reDevelopingIDs.contains(id),
                      "the developing chrome remounts from the journal, before any worker tick")
        XCTAssertEqual(reopened.reRendersOwedOnLaunch, [id],
                       "and the launch drain re-enqueues the ask exactly as it re-enqueues .rendering items")
    }

    func test_theJournaledAsk_isClearedByTheLandedRender() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        // The worker's success path: seal the produced render (clears the journal in the same upsert).
        try store.setVideoRender(id: id, renderMovie: Data(repeating: 3, count: 32), posterRender: img(),
                                 faces: [])

        let (reopened, _) = try loadedSession()
        try reopened.load()
        XCTAssertTrue(reopened.reDevelopingIDs.isEmpty,
                      "a landed render answers the ask — a relaunch must not re-run it")
        XCTAssertTrue(reopened.reRendersOwedOnLaunch.isEmpty)
    }

    // MARK: - Law 6: a table reload is not a process death

    /// FAILED BEFORE THE REPAIR ROUND at `applyLoadedFrames`: the set was reassigned from the journal alone,
    /// so reopening the table mid-retry wiped the (deliberately unjournaled) membership — chrome unmounted,
    /// ticks refused again, and the sidecar's stale failure record raised a FAILED overlay with a Retry
    /// button over a render that was actually running, whose tap would have enqueued a second identical pass.
    func test_aTableReload_preservesARunningRetry_andDoesNotResurrectItsFailureOverlay() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")
        try session.load()
        XCTAssertEqual(session.renderFailures[id], "boom", "the failure seeds from the sidecar")

        session.requestReRender = { _ in }
        XCTAssertTrue(session.retryRender(id: id))
        XCTAssertTrue(session.reDevelopingIDs.contains(id))
        XCTAssertNil(session.renderFailures[id])

        // The table reopens while the retry still renders — `applyLoadedFrames` runs again over a sidecar
        // that STILL holds the failure record (it clears only when a render succeeds).
        try session.load()

        XCTAssertTrue(session.reDevelopingIDs.contains(id),
                      "a reload is not a process death — the running retry keeps its chrome")
        XCTAssertNil(session.renderFailures[id],
                     "the stale sidecar record must not raise a FAILED overlay over running work")
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertTrue(session.showsDevelopingChrome(frame))
        // And the ticks keep landing — the progress guard reads the set the reload used to wipe.
        session.updateRenderProgress(id: id, phase: .obscuring, fraction: 0.5)
        XCTAssertEqual(session.renderProgress[id], 0.5)
    }

    /// A membership whose clip is GONE from the loaded set does not survive the reload — the preservation is
    /// an intersection, never a resurrection.
    func test_aTableReload_dropsMembershipForAClipNoLongerOnTheTable() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.requestShred(id)
        try session.confirmShred(id)
        try session.load()

        XCTAssertTrue(session.reDevelopingIDs.isEmpty,
                      "an id with no frame behind it must never survive a reload")
    }

    // MARK: - Law 7: the #669 correction re-render is a re-development too

    /// FAILED BEFORE THE REPAIR ROUND: `setVideoTrackHidden` -> `obscureTrack` / `showAnywayTrack` re-enqueued
    /// a full worker pass over the developed clip with NO membership insert — the A91 invisibility, wholesale,
    /// on the show-anyway / re-blur path.
    func test_aCorrectionReRender_wearsTheDevelopingTreatment_onlyWithAWorkerBound() throws {
        let (session, store) = try loadedSession()
        let trackID = UUID()
        let id = try renderedClip(in: store, trackID: trackID)
        try session.load()

        // Headless (no worker route handed in): the edit persists, nothing renders, no chrome may mount.
        XCTAssertTrue(session.showAnywayTrack(id: id, trackID: trackID))
        XCTAssertTrue(session.reDevelopingIDs.isEmpty,
                      "no worker means nothing runs — chrome mounted here would freeze a lie onto the tile")

        // The production shape: `setVideoTrackHidden` hands `requestReRender` in.
        var asked = [UUID]()
        XCTAssertTrue(session.obscureTrack(id: id, trackID: trackID, reRender: { asked.append($0) }))
        XCTAssertEqual(asked, [id], "the correction still re-enqueues exactly once")
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertTrue(session.showsDevelopingChrome(frame),
                      "the correction's re-render is visible from the accept, queue wait included")

        // And it survives a table reload mid-render, exactly like the Retry shape.
        try session.load()
        XCTAssertTrue(session.reDevelopingIDs.contains(id))

        // Across a simulated kill only the persisted timeline edit survives — the honest limit, unchanged.
        let (reopened, _) = try loadedSession()
        try reopened.load()
        XCTAssertTrue(reopened.reDevelopingIDs.isEmpty,
                      "a correction ask is deliberately unjournaled — the re-run is lost with the process")
        XCTAssertTrue(reopened.reRendersOwedOnLaunch.isEmpty)
    }

    /// The destruction commit (`confirmShred`) leaves no unreachable id behind — the same A69/A13 rule the
    /// failure sets follow, applied to the owed re-development.
    func test_confirmShred_dropsTheOwedReDevelopmentWithTheClip() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        session.requestShred(id)
        try session.confirmShred(id)

        XCTAssertTrue(session.reDevelopingIDs.isEmpty,
                      "the ask dies with the clip — no unreachable id in a published set")
    }

    /// The A69/A13 rule holds across the journal: a recorded failure ends the ask, and the way back is the
    /// photographer's Retry — the launch drain must never automatically re-run what just failed.
    func test_theJournaledAsk_isClearedByARecordedFailure() throws {
        let (session, store) = try loadedSession()
        let id = try renderedClip(in: store)
        try session.load()
        session.requestReRender = { _ in }
        XCTAssertTrue(session.renderAgain(id: id))

        _ = try store.recordRenderFailure(id: id, reason: "boom", signature: "sig")

        let (reopened, _) = try loadedSession()
        try reopened.load()
        XCTAssertTrue(reopened.reDevelopingIDs.isEmpty,
                      "a failed ask is not owed — it is offered back as Retry, never re-run unasked")
        XCTAssertTrue(reopened.reRendersOwedOnLaunch.isEmpty)
        XCTAssertEqual(reopened.renderFailures[id], "boom", "the failure is what survives instead")
    }
}

/// The session needs an obscurer to construct; nothing here exercises obscuring. Its own copy rather than
/// sharing another suite's file-private stub, for the same reason `RenderAgainSessionTests` keeps one.
private struct ReDevelopPassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
