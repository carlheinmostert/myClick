import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

/// THE TOOLBAR MUST ASK ABOUT THE PHOTO ON SCREEN. Nothing asserted that before this file, which is why a fully
/// green suite shipped the wrong-photo-edit bug: every existing gate test STUBS the seam that was broken.
/// `StillOnlyToolMediaGateTests` injects `manualBlurVerdict: { verdict }`, `StillOnlyEditSurfaceGateTests` is
/// handed the frame as a parameter, `ManualBlurMediaGateTests` passes the photo id explicitly. All three prove
/// "given the right photo, the rule is right" — none proves the surfaces AGREE on which photo that is.
///
/// THE BUG THIS FILE LOCKS SHUT. The Light Table host resolved its per-photo edit target for itself, and was
/// wrong two independent ways:
///
///   1. THE LOUPE'S TARGET FROZE. The loupe does not render the frame the host handed it: it resolves live from
///      `session.currentIndex`, and its loupe-slide advances that index while telling the host NOTHING (`onClose`
///      is the only callback). The host kept answering with the frame inspect OPENED on, so from the first swipe
///      the picture on screen and the toolbar's target diverged permanently.
///   2. THE STRIP FELL BACK TO AN UNRELATED STILL. `currentIndex` pages `pageableFrames` (negatives + still-
///      rendering tiles) and the strip's centred tile reads it that way, but the host indexed `negativeFrames`
///      ALONE — so a centred rendering video / Live Photo fell through to `negativeFrames.first`, a different
///      photo. That is the DEFAULT state right after capturing a video or Live Photo, because the open path ends
///      in `focusNewestNegative()`, which lands on exactly that tile.
///
/// WHAT LEAKED. The stills-only gate is a pure function of that target, so Remove and Face blur ARMED on motion
/// media (false permission and a false signal — the downstream surfaces read the live frame and still refused the
/// pixels). Ungated and worse: Style, Focus/DoF, `performUndo`, the Undo-chip depth, `hasAppliedRemovals` and
/// `chromeTargetPhotoID` all read the same target, so after paging in the loupe an edit silently mutated the
/// photo you opened on rather than the one you were looking at.
///
/// The fix is one seam — `LightTableSession.editTargetFrame(inspectingID:)` — that BOTH readers share
/// (`LightTableView.styleTargetFrame` and `LightTableInspectEditor.frame`), so they cannot drift apart again.
/// These tests drive that seam directly; it is pure model, so no SwiftUI host is needed.
@MainActor
final class LightTableEditTargetTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-edit-target-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - fixtures

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    /// A REVIEWABLE Live Photo: sealed as a rendering video carrying the Live flag, then given its render so it
    /// reaches `.undecided` — exactly the shape the strip shows once a Live capture has finished. Same fixture
    /// shape as `ManualBlurMediaGateTests.putLivePhoto`.
    private func putLivePhoto(_ s: EncryptedPocketStore) throws -> UUID {
        let id = try s.putRenderingVideo(originalMovie: Data([1, 2, 3]), placeholderThumbnail: img(),
                                         isLivePhoto: true)
        try s.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: img(16), faces: [])
        return id
    }

    /// THE LOUPE'S OWN LINE (`LightTableInspectEditor.frame`), re-composed so a test can see the picture the loupe
    /// is DRAWING. Mirroring the call site is the house pattern for a surface the Light Table cannot render in a
    /// simulator (see `StillOnlyEditSurfaceGateTests`). If this expression and the host's ever diverge again, the
    /// agreement tests below fail.
    private func loupeDrawnFrame(_ session: LightTableSession,
                                 openedOn initialFrame: LightTableFrame) -> LightTableFrame {
        session.editTargetFrame(inspectingID: initialFrame.id) ?? initialFrame
    }

    /// THE HOST'S LINE (`LightTableView.styleTargetFrame`), re-composed the same way. `inspecting` is nil on the
    /// strip and the opened-on frame while the loupe is up.
    private func hostTargetFrame(_ session: LightTableSession,
                                 inspecting: LightTableFrame?) -> LightTableFrame? {
        session.editTargetFrame(inspectingID: inspecting?.id)
    }

    // MARK: - cause 1: the loupe's target used to freeze on the frame it opened on

    /// FAILS ON THE PRE-FIX CODE. A still, then a reviewable Live Photo; the user opened the loupe on the still
    /// and paged one to the right. The old host answered "the still" (frozen `inspecting`) and the stills-only
    /// gate read `.available`, so Remove and Face blur ARMED while a Live Photo filled the screen.
    func test_loupeTarget_isThePagedPhoto_notTheOneInspectOpenedOn() throws {
        let s = try store()
        let stillID = try s.putUndecided(original: img(), render: img(), faces: [])
        let liveID = try putLivePhoto(s)
        let session = LightTableSession(store: s)
        try session.load()

        let opened = try XCTUnwrap(session.frames.first(where: { $0.id == stillID }))
        session.currentIndex = try XCTUnwrap(session.negativeFrames.firstIndex(where: { $0.id == liveID }))

        let target = try XCTUnwrap(hostTargetFrame(session, inspecting: opened))
        XCTAssertEqual(target.id, liveID,
                       "the toolbar targeted the photo the loupe OPENED on, not the one it is drawing")
        XCTAssertNotEqual(target.id, stillID)          // the pre-fix answer
        XCTAssertEqual(target.id, loupeDrawnFrame(session, openedOn: opened).id,
                       "host and loupe must resolve the same photo")

        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: target), .livePhoto,
                       "Remove / Face blur ARM on a Live Photo — false permission, and a false signal to the user")
        XCTAssertFalse(StillOnlyEditAvailability.allows(target))
    }

    // MARK: - cause 2: the strip fell back to an unrelated still on a centred rendering tile

    /// FAILS ON THE PRE-FIX CODE. Two stills, then a video still rendering, then `focusNewestNegative()` — the
    /// exact state the Light Table opens in right after capturing a video or Live Photo. `currentIndex` now
    /// addresses the rendering tile, which lives past the end of `negativeFrames`; the old host indexed
    /// `negativeFrames` alone, missed, and fell back to `negativeFrames.first` — the OLDEST still on the table.
    func test_stripTarget_isTheCentredRenderingVideo_notAnUnrelatedStill() throws {
        let s = try store()
        let oldest = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        let renderingID = UUID()
        session.appendRenderingVideo(id: renderingID, placeholder: img())   // newest capture, still developing
        session.focusNewestNegative()
        // A53 — the precondition used to be that `currentNegativeFrame` is NIL here. It no longer is, and that
        // is the fix rather than a regression: the nil came from indexing the negatives with a paged index and
        // falling out of range, which only looked like a refusal while renders were appended last. What matters
        // to this test is unchanged and asserted below — the tools target the CENTRED tile, and the gate refuses
        // it. Being centred was never the same thing as being editable.
        XCTAssertEqual(session.currentNegativeFrame?.id, renderingID,
                       "precondition: the centred tile resolves honestly, whatever its state")

        let target = try XCTUnwrap(hostTargetFrame(session, inspecting: nil))
        XCTAssertEqual(target.id, renderingID, "the toolbar must target the tile the strip has centred")
        XCTAssertNotEqual(target.id, oldest,
                          "the old fallback handed the tools `negativeFrames.first` — a foreign still")

        // THE REFUSAL THE HONEST RESOLUTION BUYS, and the reason it is `.video` rather than `.rendering`: a
        // rendering TILE is always a video or a Live Photo (`appendRenderingVideo` / `putRenderingVideo` are its
        // only producers, and both set `isVideo`), and `StillOnlyEditAvailability.verdict` checks the media kind
        // BEFORE `isRendering` on purpose — motion is the DURABLE reason, and "still finishing" would promise a
        // tool that is never going to open for it. So the tile refuses with the honest motion sentence instead of
        // enabling against someone else's photo. `.rendering` stays the arm for a still that has no render yet.
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: target), .video)
        XCTAssertFalse(StillOnlyEditAvailability.allows(target))
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: target).refusalHint(for: .personRemoval),
                       "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion.")
    }

    /// The same trap with a still-rendering LIVE PHOTO — the capture that most often leaves the table in this
    /// state. The verdict is `.livePhoto` (checked before `.rendering` on purpose: it will never open for it).
    func test_stripTarget_isTheCentredRenderingLivePhoto_notAnUnrelatedStill() throws {
        let s = try store()
        let oldest = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        let renderingLiveID = UUID()
        session.appendRenderingVideo(id: renderingLiveID, placeholder: img(), isLivePhoto: true)
        session.focusNewestNegative()

        let target = try XCTUnwrap(hostTargetFrame(session, inspecting: nil))
        XCTAssertEqual(target.id, renderingLiveID)
        XCTAssertNotEqual(target.id, oldest)
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: target), .livePhoto)
    }

    // MARK: - the wrong-photo MUTATION (Style / Focus / Undo depth all key off this id)

    /// FAILS ON THE PRE-FIX CODE, and this is the ungated half: no media gate stands between Style / Focus /
    /// Undo and the target id. Open the loupe on the first photo, page twice, and the id the toolbar mutates
    /// must be the id of the photo being drawn — not the one inspect opened on.
    func test_afterPagingInTheLoupe_theMutationTargetIsTheDrawnPhoto() throws {
        let s = try store()
        let first = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let third = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        let opened = try XCTUnwrap(session.frames.first(where: { $0.id == first }))
        session.currentIndex = 0

        // Two loupe-slides right — what `commitSlide` does, and all it tells the host.
        session.currentIndex += 1
        session.currentIndex += 1

        let drawn = loupeDrawnFrame(session, openedOn: opened)
        XCTAssertEqual(drawn.id, third, "precondition: the loupe is drawing the third photo")

        let targetID = hostTargetFrame(session, inspecting: opened)?.id
        XCTAssertEqual(targetID, drawn.id,
                       "Style / Focus / Undo would edit the photo the loupe opened on, not the one on screen")
        XCTAssertNotEqual(targetID, first)          // the pre-fix answer — the silent wrong-photo mutation
    }

    /// The Undo chip is the same target read back. The loupe records an erase against the LIVE frame
    /// (`LightTableInspectEditor.commitRemoval` → `session.recordLoupeRemoval(on: frame.id)`) while the host's
    /// chip asked for the depth of the FROZEN one — so after any paging the chip stayed empty on a real erase.
    /// One target for both ends closes that: the id the erase lands on IS the id the chip reads.
    func test_undoDepthIsReadOffThePhotoTheLoupeEditedAfterPaging() throws {
        let s = try store()
        let first = try s.putUndecided(original: img(), render: img(), faces: [])
        let second = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        let opened = try XCTUnwrap(session.frames.first(where: { $0.id == first }))
        session.currentIndex = 1                      // one loupe-slide right, onto the second photo

        // The loupe's erase records the op against the frame it is DRAWING.
        let drawn = loupeDrawnFrame(session, openedOn: opened)
        XCTAssertEqual(drawn.id, second)
        session.recordLoupeRemoval(faceID: UUID(), on: drawn.id, checkpointRender: nil)

        // The host's chip reads the depth of its target. Same photo now, so the chip populates.
        let targetID = try XCTUnwrap(hostTargetFrame(session, inspecting: opened)?.id)
        XCTAssertEqual(session.editUndoDepth(for: targetID), 1,
                       "the Undo chip read a different photo's stack than the erase landed on")
        XCTAssertEqual(session.editUndoDepth(for: first), 0,
                       "nothing may accumulate on the photo the loupe merely opened on")
    }

    // MARK: - fail-closed edges

    /// An empty table has nothing under the tool. `nil` is the honest answer and every gate treats it as a
    /// refusal (`.noPhoto`), never as a fall-through to available.
    func test_emptyTable_resolvesNoTarget_andFailsClosed() throws {
        let s = try store()
        let session = LightTableSession(store: s)
        try session.load()

        XCTAssertNil(hostTargetFrame(session, inspecting: nil))
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: hostTargetFrame(session, inspecting: nil)), .noPhoto)
        XCTAssertFalse(StillOnlyEditAvailability.allows(hostTargetFrame(session, inspecting: nil)))
    }

    /// The loupe's out-of-range fallback: the strip shrank under it (the drawn photo was kept, so it left
    /// `negativeFrames`). The seam resolves the inspected id LIVE from `frames` — the same photo, current
    /// contents — which is what the loupe falls back to as well.
    func test_loupeTarget_fallsBackToTheInspectedPhoto_whenTheIndexIsOutOfRange() throws {
        let s = try store()
        let only = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        let opened = try XCTUnwrap(session.frames.first(where: { $0.id == only }))
        try session.keep(only)                        // leaves the negatives strip
        XCTAssertTrue(session.negativeFrames.isEmpty)

        let target = try XCTUnwrap(hostTargetFrame(session, inspecting: opened))
        XCTAssertEqual(target.id, only)
        XCTAssertEqual(target.id, loupeDrawnFrame(session, openedOn: opened).id)
    }

    /// With the loupe CLOSED the target is the strip's centred tile even when a rendering tile is present
    /// further along — the seam must not quietly prefer negatives when the index addresses one of them.
    func test_stripTarget_tracksTheCentredNegative_withARenderingTileOnTheTable() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let middle = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        session.appendRenderingVideo(id: UUID(), placeholder: img())

        session.currentIndex = try XCTUnwrap(session.negativeFrames.firstIndex(where: { $0.id == middle }))
        XCTAssertEqual(hostTargetFrame(session, inspecting: nil)?.id, middle)
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: hostTargetFrame(session, inspecting: nil)),
                       .available)
    }
}
