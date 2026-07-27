import XCTest
import CoreGraphics
@testable import MyClick

/// THE TWO BRUSH SURFACES MUST FAIL CLOSED IDENTICALLY (founder decision 2026-07-26, stills-only removal).
///
/// Before this gate the FILMSTRIP and the LOUPE disagreed. The loupe failed closed on a plain video only by
/// accident (a movie decrypts no still `original`, so `editable` was false) and NOT at all on a Live Photo,
/// which it treats as an ordinary editable still. The filmstrip failed closed nowhere: its centre-plate mount
/// hardcoded `editable: true`, so the erase brush and its two-tap confirm were reachable on any plate and only
/// died deep in `LightTableSession.confirmStripRemoval` with a generic "Couldn't open that photo…".
///
/// Both surfaces now compose the SAME two pure pieces — `PersonRemovalAvailability` for the media answer,
/// `LoupeBrushGesturePolicy.brushArmed` for the mount. These tests re-compose those call sites exactly (the
/// Light Table is not simulator-renderable, so the composition is proven here) and assert the two surfaces
/// return the same answer for every media kind.
final class PersonRemovalSurfaceGateTests: XCTestCase {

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
            removalAllowed: PersonRemovalAvailability.allows(frame))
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
            removalAllowed: PersonRemovalAvailability.allows(frame))
    }

    // MARK: - the erase brush cannot arm on gated media, on either surface

    func test_livePhoto_neitherSurfaceArmsTheEraseBrush() {
        let live = PersonRemovalAvailabilityTests.frame(isVideo: true, isLivePhoto: true)
        XCTAssertFalse(filmstripBrushMounts(on: live),
                       "the filmstrip mounted the erase brush on a Live Photo plate — the leak this gate closes")
        // A Live Photo IS editable in the loupe (its original is a still), which is exactly why the media gate
        // has to be explicit here rather than riding on the decrypt path.
        XCTAssertFalse(loupeBrushMounts(on: live, editable: true),
                       "the loupe erased the still half of a Live Photo while develop shipped the untreated movie")
    }

    func test_plainVideo_neitherSurfaceArmsTheEraseBrush() {
        let video = PersonRemovalAvailabilityTests.frame(isVideo: true)
        XCTAssertFalse(filmstripBrushMounts(on: video),
                       "the filmstrip armed the brush on a video plate and only failed at the erase")
        XCTAssertFalse(loupeBrushMounts(on: video, editable: false))
        // ...and it stays refused even if the loupe ever managed to decrypt a still for a video frame: the
        // gate is the media kind, not a side effect of the decrypt.
        XCTAssertFalse(loupeBrushMounts(on: video, editable: true))
    }

    func test_stillRendering_neitherSurfaceArmsTheEraseBrush() {
        let rendering = PersonRemovalAvailabilityTests.frame(state: .rendering)
        XCTAssertFalse(filmstripBrushMounts(on: rendering))
        XCTAssertFalse(loupeBrushMounts(on: rendering, editable: true))
    }

    // MARK: - stills are untouched, and the focus tool is untouched everywhere

    func test_plainStill_bothSurfacesStillArmTheEraseBrush() {
        let still = PersonRemovalAvailabilityTests.frame()
        XCTAssertTrue(filmstripBrushMounts(on: still))
        XCTAssertTrue(loupeBrushMounts(on: still, editable: true))
        // A view-only still (decrypt failed) keeps its pre-existing refusal — unchanged by this gate.
        XCTAssertFalse(loupeBrushMounts(on: still, editable: false))
    }

    func test_focusRefineBrushSurvivesOnGatedMedia() {
        // The gate is REMOVAL-only (the founder took the blur / focus / style / lens question separately). A
        // Live Photo carrying DoF must still mount the refine brush on both surfaces.
        let live = PersonRemovalAvailabilityTests.frame(isVideo: true, isLivePhoto: true)
        XCTAssertTrue(filmstripBrushMounts(on: live, removeMode: false, removeBrushMode: false,
                                           dofBrushMode: true, dofOnThisPhoto: true))
        XCTAssertTrue(loupeBrushMounts(on: live, editable: true, removeMode: false, removeBrushMode: false,
                                       dofBrushMode: true, dofOnThisPhoto: true))
    }
}
