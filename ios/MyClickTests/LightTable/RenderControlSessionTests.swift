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
