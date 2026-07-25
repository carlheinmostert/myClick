import XCTest
@testable import MyClick

/// Pure Variant G zoom math + `ZoomController` state machine (no AVFoundation / no device).
final class ZoomControllerTests: XCTestCase {

    private let stops: [CGFloat] = [0.5, 1, 2, 3]
    private let caps = ZoomCapabilities(
        minFactor: 0.5,
        maxFactor: 10,
        opticalStops: [0.5, 1, 2, 3],
        opticalMax: 3,
        displayMultiplier: 1)

    // MARK: - ZoomMath

    func test_softMagnet_pullsTowardNearestStop() {
        let pulled = ZoomMath.softMagnet(1.05, stops: stops)
        XCTAssertLessThan(pulled, 1.05)
        XCTAssertGreaterThan(pulled, 1.0)
        // Stronger magnet should still leave room to pass through (not glue to the stop).
        XCTAssertGreaterThan(pulled - 1.0, 0.01)
    }

    func test_softMagnet_leavesFarValuesAlone() {
        XCTAssertEqual(ZoomMath.softMagnet(1.5, stops: stops), 1.5, accuracy: 0.0001)
    }

    func test_softMagnet_engagesInsideTunedRadius() {
        // Radius 0.16 — a value just inside should pull; just outside should not.
        let inside = ZoomMath.softMagnet(1.0 + ZoomMath.softMagnetRadius * 0.9, stops: stops)
        XCTAssertLessThan(inside, 1.0 + ZoomMath.softMagnetRadius * 0.9)
        let outside = ZoomMath.softMagnet(1.0 + ZoomMath.softMagnetRadius + 0.01, stops: stops)
        XCTAssertEqual(outside, 1.0 + ZoomMath.softMagnetRadius + 0.01, accuracy: 0.0001)
    }

    func test_snapOnRelease_landsOnStopInsideWindow() {
        XCTAssertEqual(ZoomMath.snapOnRelease(1.08, stops: stops), 1.0, accuracy: 0.0001)
        XCTAssertEqual(ZoomMath.snapOnRelease(2.9, stops: stops), 3.0, accuracy: 0.0001)
    }

    func test_snapOnRelease_leavesBetweenAloneOutsideWindow() {
        XCTAssertEqual(ZoomMath.snapOnRelease(1.5, stops: stops), 1.5, accuracy: 0.0001)
    }

    func test_nextOpticalStop_cyclesOnStop() {
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 0.5, stops: stops), 1)
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 1, stops: stops), 2)
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 3, stops: stops), 0.5)
    }

    func test_nextOpticalStop_betweenGoesToNextAtOrAbove() {
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 1.4, stops: stops), 2)
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 2.2, stops: stops), 3)
    }

    func test_nextOpticalStop_digitalWrapsToFirst() {
        XCTAssertEqual(ZoomMath.nextOpticalStop(after: 5.0, stops: stops), 0.5)
    }

    func test_isDigital_pastOpticalMax() {
        XCTAssertFalse(ZoomMath.isDigital(3.0, opticalMax: 3))
        XCTAssertTrue(ZoomMath.isDigital(3.1, opticalMax: 3))
    }

    func test_factorFromDrag_upZoomsIn_equalPxEqualRelative() {
        let originLog = log(1.0)
        let a = ZoomMath.factorFromDrag(originLog: originLog, dist: 110, min: 0.5, max: 10)
        // ~110 pt ≈ one e-fold (doubled gain vs original ~220 pt)
        XCTAssertEqual(a, exp(1), accuracy: 0.05)
        // Floor below exp(-1) so the clamp does not hide the log mapping.
        let b = ZoomMath.factorFromDrag(originLog: originLog, dist: -110, min: 0.1, max: 10)
        XCTAssertEqual(b, exp(-1), accuracy: 0.05)
        // Device-shaped floor still clamps out-of-range drag.
        XCTAssertEqual(
            ZoomMath.factorFromDrag(originLog: originLog, dist: -110, min: 0.5, max: 10),
            0.5,
            accuracy: 0.0001)
    }

    func test_factorFromPinch_scalesFromOrigin() {
        XCTAssertEqual(
            ZoomMath.factorFromPinch(originFactor: 2, magnification: 1.5, min: 0.5, max: 10),
            3,
            accuracy: 0.0001)
    }

    func test_capabilities_fromSwitchOvers_includesMinAndIdentity() {
        let caps = ZoomCapabilities.from(
            deviceMin: 0.5,
            deviceMax: 10,
            switchOverFactors: [1, 2, 3])
        XCTAssertEqual(caps.opticalStops, [0.5, 1, 2, 3])
        XCTAssertEqual(caps.opticalMax, 3)
        XCTAssertEqual(caps.displayMultiplier, 1)
    }

    /// iPhone 17 Pro triple-cam: hardware min 1.0 is ultra-wide; multiplier 0.5 → UI 0.5×.
    func test_capabilities_displayMultiplier_mapsIPhone17ProStops() {
        let caps = ZoomCapabilities.from(
            deviceMin: 1,
            deviceMax: 123.75,
            switchOverFactors: [2, 8],
            secondaryNativeFactors: [4, 16],
            displayMultiplier: 0.5)
        XCTAssertEqual(caps.minFactor, 0.5, accuracy: 0.0001)
        XCTAssertEqual(caps.opticalStops, [0.5, 1, 2, 4, 8])
        XCTAssertEqual(caps.toDisplay(1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(caps.toHardware(0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(caps.toHardware(1), 2, accuracy: 0.0001)
    }

    func test_capabilities_singleLensFallback_opticalIsOne() {
        let caps = ZoomCapabilities.singleLensFallback
        XCTAssertEqual(caps.opticalStops, [1])
        XCTAssertEqual(caps.opticalMax, 1)
        XCTAssertTrue(ZoomMath.isDigital(2, opticalMax: caps.opticalMax))
    }

    func test_controller_applyToHardware_convertsDisplayToRaw() {
        let zoom = ZoomController()
        let caps = ZoomCapabilities.from(
            deviceMin: 1,
            deviceMax: 100,
            switchOverFactors: [2, 8],
            secondaryNativeFactors: [4],
            displayMultiplier: 0.5)
        var applied: [CGFloat] = []
        zoom.applyToHardware = { factor, _ in applied.append(factor) }
        zoom.adoptCapabilities(caps, deviceFactor: 2) // hardware 2 → display 1×
        XCTAssertEqual(zoom.factor, 1, accuracy: 0.001)
        applied.removeAll()
        zoom.setFactor(0.5) // display UW
        XCTAssertEqual(applied.last ?? -1, 1, accuracy: 0.001, "hardware UW floor is 1.0")
    }

    // MARK: - ZoomController

    func test_controller_dragUpIncreasesFactor_andExposesFlags() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 1)
        var applied: [(CGFloat, Bool)] = []
        zoom.applyToHardware = { applied.append(($0, $1)) }

        zoom.beginDrag(atY: 400)
        XCTAssertTrue(zoom.isGestureActive)
        zoom.updateDrag(atY: 300) // up 100 pt → zoom in
        XCTAssertGreaterThan(zoom.factor, 1)
        XCTAssertFalse(zoom.isDigital)
        zoom.endDrag()
        XCTAssertFalse(zoom.isGestureActive)
        XCTAssertFalse(applied.isEmpty)
        XCTAssertTrue(applied.allSatisfy { !$0.1 }, "drag must apply instantly (no ramp)")
    }

    func test_controller_doubleTapAppliesAnimated() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 1)
        var animatedFlags: [Bool] = []
        zoom.applyToHardware = { _, animated in animatedFlags.append(animated) }
        zoom.cycleOpticalStop()
        XCTAssertEqual(animatedFlags, [true])
    }

    func test_controller_releaseSnapsNearStop() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 1)
        zoom.setFactor(1.08)
        zoom.beginDrag(atY: 200)
        zoom.updateDrag(atY: 200) // no move — still near 1
        zoom.endDrag()
        XCTAssertEqual(zoom.factor, 1, accuracy: ZoomMath.lensEpsilon)
        XCTAssertTrue(zoom.isOnOpticalStop)
    }

    func test_controller_pinchSharesSameFactor() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 1)
        zoom.beginPinch()
        zoom.updatePinch(magnification: 2)
        XCTAssertEqual(zoom.factor, 2, accuracy: 0.05)
        XCTAssertTrue(zoom.isGestureActive)
        zoom.endPinch()
        XCTAssertFalse(zoom.isGestureActive)
        XCTAssertTrue(zoom.isOnOpticalStop)
    }

    func test_controller_doubleTapCyclesAndWraps() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 0.5)
        zoom.cycleOpticalStop()
        XCTAssertEqual(zoom.factor, 1, accuracy: 0.001)
        zoom.cycleOpticalStop()
        XCTAssertEqual(zoom.factor, 2, accuracy: 0.001)
        zoom.setFactor(5) // digital
        XCTAssertTrue(zoom.isDigital)
        zoom.cycleOpticalStop()
        XCTAssertEqual(zoom.factor, 0.5, accuracy: 0.001)
        XCTAssertFalse(zoom.isDigital)
    }

    func test_controller_adoptCapabilities_clampsOnFlip() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 8)
        XCTAssertEqual(zoom.factor, 8, accuracy: 0.001)
        XCTAssertTrue(zoom.isDigital)
        // Front / single-lens: clamp into [1, 5]
        let front = ZoomCapabilities(
            minFactor: 1, maxFactor: 5, opticalStops: [1], opticalMax: 1, displayMultiplier: 1)
        zoom.adoptCapabilities(front, deviceFactor: nil)
        XCTAssertLessThanOrEqual(zoom.factor, 5)
        XCTAssertGreaterThanOrEqual(zoom.factor, 1)
    }

    func test_controller_modeSwitchDoesNotResetFactor() {
        // Shared Photo/Video/Live session — no reset API; factor persists across adopt with same caps.
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 2)
        let before = zoom.factor
        zoom.adoptCapabilities(caps, deviceFactor: nil)
        XCTAssertEqual(zoom.factor, before, accuracy: 0.001)
    }

    // MARK: - Optical-stop haptic ticks

    func test_opticalStopHaptic_ticksOnCrossAndDebouncesUntilLeave() {
        var state = ZoomMath.OpticalStopHapticState()
        // Cross 1× from below.
        var step = ZoomMath.opticalStopHapticTick(from: 0.9, to: 1.02, stops: stops, state: state)
        XCTAssertTrue(step.shouldTick)
        state = step.state
        XCTAssertEqual(state.latchedStopIndex, 1)

        // Oscillate inside the same stop — no second tick.
        step = ZoomMath.opticalStopHapticTick(from: 1.02, to: 0.99, stops: stops, state: state)
        XCTAssertFalse(step.shouldTick)
        state = step.state

        // Leave epsilon, then re-enter — ticks again.
        step = ZoomMath.opticalStopHapticTick(from: 0.99, to: 1.2, stops: stops, state: state)
        XCTAssertFalse(step.shouldTick)
        state = step.state
        XCTAssertNil(state.latchedStopIndex)

        step = ZoomMath.opticalStopHapticTick(from: 1.2, to: 1.01, stops: stops, state: state)
        XCTAssertTrue(step.shouldTick)
        XCTAssertEqual(step.state.latchedStopIndex, 1)
    }

    func test_opticalStopHaptic_ticksOnFastCrossWithoutLanding() {
        let step = ZoomMath.opticalStopHapticTick(
            from: 0.8, to: 1.3, stops: stops, state: .init())
        XCTAssertTrue(step.shouldTick)
        XCTAssertEqual(step.state.latchedStopIndex, 1)
    }

    func test_opticalStopHaptic_initialStateLatchesCurrentStop() {
        let state = ZoomMath.initialOpticalStopHapticState(factor: 1, stops: stops)
        XCTAssertEqual(state.latchedStopIndex, 1)
        // Starting a gesture already on 1× must not tick on the first tiny move still on-stop.
        let step = ZoomMath.opticalStopHapticTick(from: 1.0, to: 1.02, stops: stops, state: state)
        XCTAssertFalse(step.shouldTick)
    }

    func test_controller_dragFiresOpticalStopHapticOncePerStop() {
        let zoom = ZoomController()
        zoom.adoptCapabilities(caps, deviceFactor: 1)
        var ticks = 0
        zoom.fireOpticalStopHaptic = { ticks += 1 }

        zoom.beginDrag(atY: 400)
        // Large upward drag that should pass 2× (and possibly 3× depending on gain).
        zoom.updateDrag(atY: 200)
        XCTAssertGreaterThanOrEqual(ticks, 1)
        let afterFirstPass = ticks
        // Tiny wiggle near the landed factor should not spam.
        zoom.updateDrag(atY: 202)
        zoom.updateDrag(atY: 198)
        XCTAssertEqual(ticks, afterFirstPass)
        zoom.endDrag()
    }
}
