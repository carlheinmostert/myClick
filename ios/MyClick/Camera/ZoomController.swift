import Combine
import CoreGraphics
import Foundation

/// Variant G zoom engine — one continuous factor shared by drag, pinch, and double-tap.
///
/// Owned by `ViewfinderModel` and applied to `CameraSession.videoZoomFactor`. Chrome (capsule /
/// shutter readout) should observe **this** object, not `ViewfinderModel`, so factor ticks do not
/// invalidate the ring shell (AF99c).
///
/// Photo / Video / Live share this session: capture-mode switches must not reset `factor`.
final class ZoomController: ObservableObject {
    /// Current zoom factor (1× = wide identity on multi-cam; device min on ultra-wide-capable).
    @Published private(set) var factor: CGFloat = 1
    /// True when `factor` is past the highest optical stop.
    @Published private(set) var isDigital: Bool = false
    /// True when `factor` sits on an optical stop (within epsilon).
    @Published private(set) var isOnOpticalStop: Bool = true
    /// True while a real drag or pinch is armed / in progress (not double-tap).
    @Published private(set) var isGestureActive: Bool = false
    /// Device optical stops (sorted). Empty only before the first capabilities adopt.
    @Published private(set) var opticalStops: [CGFloat] = ZoomCapabilities.singleLensFallback.opticalStops

    private(set) var capabilities: ZoomCapabilities = .singleLensFallback

    /// Hardware sink — `ViewfinderModel` binds this to `CameraSession.set` / `ramp`.
    /// `animated == true` is for discrete jumps (double-tap); drag/pinch always pass `false`.
    var applyToHardware: ((_ factor: CGFloat, _ animated: Bool) -> Void)?

    // MARK: - Gesture anchors

    private var dragOriginY: CGFloat = 0
    private var dragOriginLog: CGFloat = 0
    private var pinchOriginFactor: CGFloat = 1
    private var gestureSource: GestureSource?

    private enum GestureSource {
        case drag
        case pinch
    }

    // MARK: - Capabilities / hardware

    /// Re-query after cold start or flip. Clamps the live factor into the new range; prefers 1× when
    /// adopting for the first time from the single-lens fallback at identity.
    func adoptCapabilities(_ caps: ZoomCapabilities, deviceFactor: CGFloat? = nil) {
        capabilities = caps
        opticalStops = caps.opticalStops
        let preferred: CGFloat
        if let deviceFactor {
            preferred = caps.clamp(deviceFactor)
        } else if caps.minFactor <= 1 && 1 <= caps.maxFactor {
            preferred = factor == 1 || abs(factor - 1) < ZoomMath.lensEpsilon
                ? 1
                : caps.clamp(factor)
        } else {
            preferred = caps.clamp(factor)
        }
        setFactor(preferred, magnetize: false, publishHardware: true, animated: false)
    }

    /// Jump to an exact factor (e.g. tests / future capsule chips). Clamps; no soft magnet.
    func setFactor(_ z: CGFloat, animated: Bool = false) {
        setFactor(z, magnetize: false, publishHardware: true, animated: animated)
    }

    // MARK: - Vertical drag

    /// Arm a drag at `y` (view coordinates). Call after the arm threshold has been crossed.
    func beginDrag(atY y: CGFloat) {
        gestureSource = .drag
        isGestureActive = true
        dragOriginY = y
        dragOriginLog = log(max(factor, capabilities.minFactor))
    }

    /// Distance-based log zoom. `y` is the current finger Y (up = smaller y = zoom in).
    func updateDrag(atY y: CGFloat) {
        guard gestureSource == .drag else { return }
        let dist = dragOriginY - y
        let raw = ZoomMath.factorFromDrag(
            originLog: dragOriginLog,
            dist: dist,
            min: capabilities.minFactor,
            max: capabilities.maxFactor)
        let magnetized = ZoomMath.softMagnet(raw, stops: capabilities.opticalStops)
        setFactor(magnetized, magnetize: false, publishHardware: true, animated: false)
    }

    func endDrag() {
        guard gestureSource == .drag else {
            clearGesture()
            return
        }
        let snapped = ZoomMath.snapOnRelease(factor, stops: capabilities.opticalStops)
        setFactor(snapped, magnetize: false, publishHardware: true, animated: false)
        clearGesture()
    }

    // MARK: - Pinch

    func beginPinch() {
        gestureSource = .pinch
        isGestureActive = true
        pinchOriginFactor = factor
    }

    /// `magnification` is the cumulative pinch scale from gesture begin (1 = unchanged).
    func updatePinch(magnification: CGFloat) {
        guard gestureSource == .pinch else { return }
        let raw = ZoomMath.factorFromPinch(
            originFactor: pinchOriginFactor,
            magnification: magnification,
            min: capabilities.minFactor,
            max: capabilities.maxFactor)
        let magnetized = ZoomMath.softMagnet(raw, stops: capabilities.opticalStops)
        setFactor(magnetized, magnetize: false, publishHardware: true, animated: false)
    }

    func endPinch() {
        guard gestureSource == .pinch else {
            clearGesture()
            return
        }
        let snapped = ZoomMath.snapOnRelease(factor, stops: capabilities.opticalStops)
        setFactor(snapped, magnetize: false, publishHardware: true, animated: false)
        clearGesture()
    }

    // MARK: - Double-tap

    /// Cycle optical stops L→R (wrap). Between/digital → next ≥ current else first.
    func cycleOpticalStop() {
        let target = ZoomMath.nextOpticalStop(after: factor, stops: capabilities.opticalStops)
        setFactor(target, magnetize: false, publishHardware: true, animated: true)
    }

    // MARK: - Internals

    private func clearGesture() {
        gestureSource = nil
        if isGestureActive { isGestureActive = false }
    }

    private func setFactor(_ z: CGFloat, magnetize: Bool, publishHardware: Bool, animated: Bool) {
        var next = capabilities.clamp(z)
        if magnetize {
            next = ZoomMath.softMagnet(next, stops: capabilities.opticalStops)
        }
        let digital = ZoomMath.isDigital(next, opticalMax: capabilities.opticalMax)
        let onStop = ZoomMath.isOnOpticalStop(next, stops: capabilities.opticalStops)
        let factorChanged = abs(factor - next) > 0.000_5
        if factorChanged { factor = next }
        if isDigital != digital { isDigital = digital }
        if isOnOpticalStop != onStop { isOnOpticalStop = onStop }
        if publishHardware, factorChanged {
            applyToHardware?(next, animated)
        }
    }
}
