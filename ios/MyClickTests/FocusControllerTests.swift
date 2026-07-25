import XCTest
@testable import MyClick

/// Pure FocusMath + FocusController state machine (no AVFoundation / no device).
final class FocusControllerTests: XCTestCase {

    private let imageSize = CGSize(width: 100, height: 200)
    private let displaySize = CGSize(width: 100, height: 200) // exact fit, no letterbox

    // MARK: - FocusMath

    func test_formatEV_includesSignAndOneDecimal() {
        XCTAssertEqual(FocusMath.formatEV(0), "EV +0.0")
        XCTAssertEqual(FocusMath.formatEV(1.25), "EV +1.3")
        XCTAssertEqual(FocusMath.formatEV(-0.5), "EV -0.5")
    }

    func test_formatEVFigure_signedOneDecimalWithoutEVPrefix() {
        XCTAssertEqual(FocusMath.formatEVFigure(0), "+0.0")
        XCTAssertEqual(FocusMath.formatEVFigure(0.5), "+0.5")
        XCTAssertEqual(FocusMath.formatEVFigure(-1.5), "-1.5")
    }

    func test_adjustmentBannerLiveKind_evWinsOverZoom() {
        XCTAssertEqual(
            AdjustmentBannerLogic.liveKind(zoomGesturing: true, evGesturing: true),
            .exposure)
        XCTAssertEqual(
            AdjustmentBannerLogic.liveKind(zoomGesturing: true, evGesturing: false),
            .zoom)
        XCTAssertNil(AdjustmentBannerLogic.liveKind(zoomGesturing: false, evGesturing: false))
    }

    func test_adjustmentBannerLiveKind_idleIsNil() {
        XCTAssertNil(
            AdjustmentBannerLogic.liveKind(zoomGesturing: false, evGesturing: false))
    }

    func test_pullExpandDragTipTiming_isOneSecond() {
        XCTAssertEqual(PullExpandDragTipTiming.visibleSeconds, 1.0, accuracy: 0.001)
    }

    func test_unlockedFadeSeconds_isOnePointFive() {
        XCTAssertEqual(FocusMath.unlockedFadeSeconds, 1.5, accuracy: 0.001)
    }

    func test_evDragK_isThirtyPercentFasterThanBaseSixty() {
        XCTAssertEqual(FocusMath.evDragK, 1.0 / 60.0 * 1.3, accuracy: 0.000_001)
    }

    func test_biasFromDrag_upBrightens() {
        let oneEV = CGFloat(1) / FocusMath.evDragK
        let brighter = FocusMath.biasFromDrag(originBias: 0, dist: oneEV)
        XCTAssertEqual(brighter, 1.0, accuracy: 0.01)
        let darker = FocusMath.biasFromDrag(originBias: 0, dist: -oneEV)
        XCTAssertEqual(darker, -1.0, accuracy: 0.01)
    }

    func test_biasFromDrag_clampsToUIRange() {
        XCTAssertEqual(FocusMath.biasFromDrag(originBias: 0, dist: 500), FocusMath.uiBiasMax)
        XCTAssertEqual(FocusMath.biasFromDrag(originBias: 0, dist: -500), FocusMath.uiBiasMin)
    }

    func test_imagePoint_rejectsLetterbox() {
        // Tall image in wide display → pillarbox sides
        let display = CGSize(width: 200, height: 100)
        let image = CGSize(width: 100, height: 100)
        // Left pillar
        XCTAssertNil(FocusMath.imagePoint(fromDisplay: CGPoint(x: 10, y: 50),
                                          imageSize: image, displaySize: display))
        // Centre of drawn image
        let mid = FocusMath.imagePoint(fromDisplay: CGPoint(x: 100, y: 50),
                                       imageSize: image, displaySize: display)
        XCTAssertNotNil(mid)
        XCTAssertEqual(mid!.x, 50, accuracy: 0.5)
        XCTAssertEqual(mid!.y, 50, accuracy: 0.5)
    }

    func test_devicePointOfInterest_mirrorsFrontCameraX() {
        let back = FocusMath.devicePointOfInterest(
            fromDisplay: CGPoint(x: 25, y: 50),
            imageSize: CGSize(width: 100, height: 100),
            displaySize: CGSize(width: 100, height: 100),
            isFrontCamera: false)
        let front = FocusMath.devicePointOfInterest(
            fromDisplay: CGPoint(x: 25, y: 50),
            imageSize: CGSize(width: 100, height: 100),
            displaySize: CGSize(width: 100, height: 100),
            isFrontCamera: true)
        XCTAssertEqual(back!.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(front!.x, 0.75, accuracy: 0.001)
        XCTAssertEqual(back!.y, front!.y, accuracy: 0.001)
    }

    func test_faceFollow_prefersLargerCentralFace() {
        let edge = RecognisedFace(rect: CGRect(x: 0, y: 0, width: 40, height: 40), name: "Edge")
        let centre = RecognisedFace(rect: CGRect(x: 30, y: 60, width: 40, height: 40), name: "Centre")
        let winner = FocusMath.pickFaceFollowWinner(
            faces: [edge, centre],
            imageSize: imageSize,
            previousKey: nil)
        XCTAssertEqual(winner?.face.name, "Centre")
    }

    func test_faceFollow_hysteresisKeepsPrevious() {
        let a = RecognisedFace(rect: CGRect(x: 30, y: 60, width: 40, height: 40), name: "A")
        let b = RecognisedFace(rect: CGRect(x: 28, y: 58, width: 42, height: 42), name: "B")
        // First pick A
        let first = FocusMath.pickFaceFollowWinner(faces: [a, b], imageSize: imageSize, previousKey: nil)
        XCTAssertNotNil(first)
        // Slightly stronger B should not steal within hysteresis
        let kept = FocusMath.pickFaceFollowWinner(
            faces: [a, b],
            imageSize: imageSize,
            previousKey: first!.key)
        // If first was B already, hysteresis still returns a stable key among the pair.
        XCTAssertNotNil(kept)
        XCTAssertEqual(kept!.key, first!.key)
    }

    // MARK: - FocusController

    func test_tap_entersUnlocked_andPublishesPOI() {
        let focus = FocusController()
        var points: [CGPoint] = []
        focus.applyPointOfInterest = { points.append($0) }
        var chromeFlags: [Bool] = []
        focus.onChromeVisibilityChanged = { chromeFlags.append($0) }

        focus.handleTap(at: CGPoint(x: 50, y: 100),
                        imageSize: imageSize,
                        displaySize: displaySize,
                        isFrontCamera: false)

        XCTAssertEqual(focus.mode, .unlocked)
        XCTAssertTrue(focus.ownsVerticalDrag)
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points[0].x, 0.5, accuracy: 0.01)
        XCTAssertEqual(chromeFlags, [true])
    }

    func test_longPress_locks() {
        let focus = FocusController()
        var locked = 0
        focus.applyLock = { locked += 1 }

        focus.handleLongPress(at: CGPoint(x: 50, y: 100),
                              imageSize: imageSize,
                              displaySize: displaySize,
                              isFrontCamera: false)

        XCTAssertEqual(focus.mode, .locked)
        XCTAssertEqual(locked, 1)
        XCTAssertTrue(focus.isChromeVisible)
    }

    func test_evDrag_upIncreasesBias() {
        let focus = FocusController()
        var biases: [Float] = []
        focus.applyExposureBias = { biases.append($0) }
        focus.handleTap(at: CGPoint(x: 50, y: 100),
                        imageSize: imageSize,
                        displaySize: displaySize,
                        isFrontCamera: false)
        biases.removeAll()

        focus.beginEVDrag(atY: 100)
        let oneEV = CGFloat(1) / FocusMath.evDragK
        focus.updateEVDrag(atY: 100 - oneEV) // up ~46 pt → +1 EV (30% faster than old 60 pt)
        XCTAssertEqual(focus.exposureBias, 1.0, accuracy: 0.05)
        XCTAssertFalse(biases.isEmpty)
        focus.endEVDrag()
    }

    func test_clearForFlip_resetsChromeAndBias() {
        let focus = FocusController()
        var unlocked = 0
        focus.applyUnlockContinuous = { unlocked += 1 }
        focus.handleTap(at: CGPoint(x: 50, y: 100),
                        imageSize: imageSize,
                        displaySize: displaySize,
                        isFrontCamera: false)
        focus.beginEVDrag(atY: 100)
        focus.updateEVDrag(atY: 40)
        focus.endEVDrag()

        focus.clearForFlip()
        XCTAssertEqual(focus.mode, .idle)
        XCTAssertEqual(focus.exposureBias, 0, accuracy: 0.001)
        XCTAssertNil(focus.reticleDisplayPoint)
        XCTAssertGreaterThanOrEqual(unlocked, 1)
    }

    func test_faceFollow_skippedWhileChromeUp() {
        let focus = FocusController()
        var points: [CGPoint] = []
        focus.applyPointOfInterest = { points.append($0) }
        focus.handleTap(at: CGPoint(x: 50, y: 100),
                        imageSize: imageSize,
                        displaySize: displaySize,
                        isFrontCamera: false)
        points.removeAll()

        let face = RecognisedFace(rect: CGRect(x: 30, y: 60, width: 40, height: 40), name: "Maya")
        focus.tickFaceFollow(faces: [face], imageSize: imageSize, isFrontCamera: false, now: 10)
        XCTAssertTrue(points.isEmpty, "face-follow must pause while focus chrome is up")
    }

    func test_pillVisible_whenFocusChromeEvenIfPreferenceOff() {
        XCTAssertTrue(ZoomPillVisibility.isVisible(
            showZoomPill: false, isZoomGesturing: false, focusChromeVisible: true))
        XCTAssertFalse(ZoomPillVisibility.isVisible(
            showZoomPill: false, isZoomGesturing: false, focusChromeVisible: false))
    }
}
