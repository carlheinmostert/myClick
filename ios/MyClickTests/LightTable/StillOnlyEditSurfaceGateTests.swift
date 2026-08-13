import XCTest
import CoreGraphics
@testable import MyClick

/// THE TWO EDITING SURFACES MUST FAIL CLOSED IDENTICALLY — for person removal (founder decision 2026-07-26) and
/// for manual blur (2026-07-27). Before these gates the FILMSTRIP and the LOUPE disagreed, on both tools.
///
/// REMOVAL. The loupe failed closed on a plain video only by accident (a movie decrypts no still `original`, so
/// `editable` was false) and NOT at all on a Live Photo, which it treats as an ordinary editable still. The
/// filmstrip failed closed nowhere: its centre-plate mount hardcoded `editable: true`, so the erase brush and
/// its two-tap confirm were reachable on any plate and only died deep in
/// `LightTableSession.confirmStripRemoval` with a generic "Couldn't open that photo…".
///
/// MANUAL BLUR had the same split. The loupe's marker edits ride `editable` (true for a Live Photo — its
/// original IS a still), so placing, moving, resizing, deleting and blur/unblur all worked there; the filmstrip's
/// single tap ran straight into `placeManualMask`, which rewrote `renderBlob` and never `renderVideoBlob`. On a
/// plain video BOTH surfaces refused only because `decryptOriginal` throws on a phantom `originalBlob` — a
/// storage accident wearing the costume of a policy.
///
/// Every surface now composes the SAME pure pieces — `StillOnlyEditAvailability` for the media answer, plus
/// `LoupeBrushGesturePolicy.brushArmed` for the removal brush mount. These tests re-compose those call sites
/// exactly (the Light Table is not simulator-renderable, so the composition is proven here) and assert the two
/// surfaces return the same answer for every media kind. The REAL session functions are proven separately in
/// `ManualBlurMediaGateTests`.
final class StillOnlyEditSurfaceGateTests: XCTestCase {

    // MARK: - person removal: the erase brush mount

    /// Mirror of the FILMSTRIP centre-plate mount (`LightTableView.centrePlate` → `brushOn`): `editable` is
    /// hardcoded true (the strip plate always draws a render), and the removal arm reads the predicate.
    private func filmstripBrushMounts(on frame: LightTableFrame,
                                      removeMode: Bool = true,
                                      removeBrushMode: Bool = true,
                                      dofBrushMode: Bool = false,
                                      dofOnThisPhoto: Bool = false) -> Bool {
        LoupeBrushGesturePolicy.brushArmed(
            editable: true,
            dofBrushMode: dofBrushMode,
            dofOnThisPhoto: dofOnThisPhoto,
            removeMode: removeMode,
            removeBrushMode: removeBrushMode,
            removalAllowed: StillOnlyEditAvailability.allows(frame))
    }

    /// Mirror of the LOUPE mount (`LightTableInspectEditor.brushArmed`): `editable` is `original != nil` —
    /// true for a still and for a Live Photo (both decrypt a still), false for a plain video whose original is
    /// a movie — and the removal arm reads the same predicate.
    private func loupeBrushMounts(on frame: LightTableFrame,
                                  editable: Bool,
                                  removeMode: Bool = true,
                                  removeBrushMode: Bool = true,
                                  dofBrushMode: Bool = false,
                                  dofOnThisPhoto: Bool = false) -> Bool {
        guard editable else { return false }
        return LoupeBrushGesturePolicy.brushArmed(
            editable: true,
            dofBrushMode: dofBrushMode,
            dofOnThisPhoto: dofOnThisPhoto,
            removeMode: removeMode,
            removeBrushMode: removeBrushMode,
            removalAllowed: StillOnlyEditAvailability.allows(frame))
    }

    // MARK: - manual blur: the mask-edit gate on each surface

    /// Mirror of the FILMSTRIP single-tap placement (`LightTableView`'s `onTapGesture(count: 1)` → the Blur-mode
    /// guard, then the media guard, then `session.placeManualMask`). Blur mode is the user's own switch; the
    /// media verdict is the rule.
    private func filmstripPlacesAMask(on frame: LightTableFrame, manualObscureMode: Bool = true) -> Bool {
        guard manualObscureMode else { return false }
        return StillOnlyEditAvailability.allows(frame)
    }

    /// Mirror of the LOUPE's mask-edit gate (`LightTableInspectEditor.allowManualBlurEdit`, behind the
    /// `editable` / `original != nil` precondition the tap router already enforces). This one predicate governs
    /// placing, selecting (and therefore moving / resizing / deleting), and blur/unblur.
    private func loupeEditsAMask(on frame: LightTableFrame, editable: Bool) -> Bool {
        guard editable else { return false }
        return StillOnlyEditAvailability.allows(frame)
    }

    // MARK: - neither tool can arm on gated media, on either surface

    func test_livePhoto_neitherSurfaceArmsTheEraseBrush() {
        let live = StillOnlyEditAvailabilityTests.frame(isVideo: true, isLivePhoto: true)
        XCTAssertFalse(filmstripBrushMounts(on: live),
                       "the filmstrip mounted the erase brush on a Live Photo plate — the leak this gate closes")
        // A Live Photo IS editable in the loupe (its original is a still), which is exactly why the media gate
        // has to be explicit here rather than riding on the decrypt path.
        XCTAssertFalse(loupeBrushMounts(on: live, editable: true),
                       "the loupe erased the still half of a Live Photo while develop shipped the untreated movie")
    }

    func test_livePhoto_neitherSurfaceEditsAManualMask() {
        // The blur leak is WORSE than the removal leak: manual blur is the fallback for a person the DETECTOR
        // MISSED, so that person has no track on the render movie either — a mask on the still leaves them
        // fully visible on play, while the provenance stamp counts the mask.
        let live = StillOnlyEditAvailabilityTests.frame(isVideo: true, isLivePhoto: true)
        XCTAssertFalse(filmstripPlacesAMask(on: live),
                       "a filmstrip tap placed a mask on a Live Photo — it reaches renderBlob, never renderVideoBlob")
        XCTAssertFalse(loupeEditsAMask(on: live, editable: true),
                       "the loupe edited a mask on a Live Photo — editable is true there, so the gate must be explicit")
    }

    func test_plainVideo_neitherSurfaceArmsTheEraseBrush() {
        let video = StillOnlyEditAvailabilityTests.frame(isVideo: true)
        XCTAssertFalse(filmstripBrushMounts(on: video),
                       "the filmstrip armed the brush on a video plate and only failed at the erase")
        XCTAssertFalse(loupeBrushMounts(on: video, editable: false))
        // ...and it stays refused even if the loupe ever managed to decrypt a still for a video frame: the
        // gate is the media kind, not a side effect of the decrypt.
        XCTAssertFalse(loupeBrushMounts(on: video, editable: true))
    }

    func test_plainVideo_neitherSurfaceEditsAManualMask() {
        let video = StillOnlyEditAvailabilityTests.frame(isVideo: true)
        XCTAssertFalse(filmstripPlacesAMask(on: video))
        XCTAssertFalse(loupeEditsAMask(on: video, editable: false))
        // THE POINT of gating video explicitly: it used to refuse only because `decryptOriginal` throws on a
        // phantom `originalBlob`. Take that accident away — pretend a still decrypted — and the rule must still
        // hold on its own.
        XCTAssertFalse(loupeEditsAMask(on: video, editable: true),
                       "video refused only by storage accident; the media rule must stand without it")
    }

    func test_stillRendering_neitherSurfaceArmsEitherTool() {
        let rendering = StillOnlyEditAvailabilityTests.frame(state: .rendering)
        XCTAssertFalse(filmstripBrushMounts(on: rendering))
        XCTAssertFalse(loupeBrushMounts(on: rendering, editable: true))
        XCTAssertFalse(filmstripPlacesAMask(on: rendering))
        XCTAssertFalse(loupeEditsAMask(on: rendering, editable: true))
    }

    // MARK: - stills are untouched, and the focus tool is untouched everywhere

    func test_plainStill_bothSurfacesStillArmTheEraseBrush() {
        let still = StillOnlyEditAvailabilityTests.frame()
        XCTAssertTrue(filmstripBrushMounts(on: still))
        XCTAssertTrue(loupeBrushMounts(on: still, editable: true))
        // A view-only still (decrypt failed) keeps its pre-existing refusal — unchanged by this gate.
        XCTAssertFalse(loupeBrushMounts(on: still, editable: false))
    }

    func test_plainStill_bothSurfacesStillEditManualMasks() {
        // The regression guard for the tool that actually gets used every day: gating motion media must not
        // have touched the working stills flow on either surface.
        let still = StillOnlyEditAvailabilityTests.frame()
        XCTAssertTrue(filmstripPlacesAMask(on: still))
        XCTAssertTrue(loupeEditsAMask(on: still, editable: true))
        // Blur mode OFF is still the browse-safe gate: a strip tap places nothing.
        XCTAssertFalse(filmstripPlacesAMask(on: still, manualObscureMode: false))
        // A view-only still (decrypt failed) keeps its pre-existing refusal — unchanged by this gate.
        XCTAssertFalse(loupeEditsAMask(on: still, editable: false))
    }

    func test_focusRefineBrushSurvivesOnGatedMedia() {
        // The gate is REMOVAL + MANUAL BLUR only. Focus/DoF and Style diverge the same way but do NOT leak —
        // they only ever ADD obscuring, so the movie ends up MORE covered than the still, never less — and the
        // founder has not taken that (stamp-mismatch) decision. A Live Photo carrying DoF must still mount the
        // refine brush on both surfaces.
        let live = StillOnlyEditAvailabilityTests.frame(isVideo: true, isLivePhoto: true)
        XCTAssertTrue(filmstripBrushMounts(on: live, removeMode: false, removeBrushMode: false,
                                           dofBrushMode: true, dofOnThisPhoto: true))
        XCTAssertTrue(loupeBrushMounts(on: live, editable: true, removeMode: false, removeBrushMode: false,
                                       dofBrushMode: true, dofOnThisPhoto: true))
    }
}
