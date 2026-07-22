import CoreGraphics
import Foundation

/// Pure Variant G zoom math — magnets, log drag, double-tap cycle, optical/digital flags.
/// No AVFoundation; unit-tested in `ZoomControllerTests`. Tunables match
/// `docs/engineering/camera-viewfinder-zoom-and-focus.md` / the G + focus mockups.
enum ZoomMath {
    /// Vertical drag gain: ~110 pt ≈ one e-fold (~2.7× relative). Distance-based; no velocity.
    /// (Was 0.0045 / ~220 pt; doubled after device feedback — focus EV gain stays separate.)
    static let logDragK: CGFloat = 0.009
    /// Arm drag after this many points of vertical travel so taps do not zoom.
    static let dragArmThreshold: CGFloat = 10
    /// Soft magnet radius while gesturing (factor units).
    /// Tuned up modestly so drag/pinch linger briefly at optical stops without sticking.
    static let softMagnetRadius: CGFloat = 0.16
    /// Soft magnet pull strength at the stop (quadratic falloff inside the radius).
    static let softMagnetStrength: CGFloat = 0.58
    /// Stronger release snap window onto optical stops.
    static let releaseSnapRadius: CGFloat = 0.12
    /// Epsilon for "on an optical stop".
    static let lensEpsilon: CGFloat = 0.04
    /// Epsilon past optical max before the factor is treated as digital.
    static let digitalEpsilon: CGFloat = 0.02

    /// Debounce latch for optical-stop haptic ticks while gesturing.
    struct OpticalStopHapticState: Equatable {
        /// Stop index last ticked; cleared once the factor leaves that stop's epsilon.
        var latchedStopIndex: Int? = nil
    }

    static func clamp(_ z: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat {
        Swift.min(max, Swift.max(min, z))
    }

    static func isOnOpticalStop(_ z: CGFloat, stops: [CGFloat]) -> Bool {
        stops.contains { abs($0 - z) < lensEpsilon }
    }

    static func isDigital(_ z: CGFloat, opticalMax: CGFloat) -> Bool {
        z > opticalMax + digitalEpsilon
    }

    /// Soft pull toward the nearest optical stop while dragging / pinching.
    static func softMagnet(_ z: CGFloat, stops: [CGFloat]) -> CGFloat {
        guard let nearest = nearestStop(to: z, in: stops) else { return z }
        let d = abs(z - nearest)
        guard d < softMagnetRadius else { return z }
        let t = 1 - d / softMagnetRadius
        return z + (nearest - z) * (softMagnetStrength * t * t)
    }

    /// Stronger snap on gesture end — lands exactly on a stop when inside the release window.
    static func snapOnRelease(_ z: CGFloat, stops: [CGFloat]) -> CGFloat {
        guard let nearest = nearestStop(to: z, in: stops) else { return z }
        if abs(z - nearest) < releaseSnapRadius { return nearest }
        return z
    }

    /// Double-tap cycle: on a stop → next L→R (wrap); between/digital → next ≥ current else wrap to first.
    static func nextOpticalStop(after z: CGFloat, stops: [CGFloat]) -> CGFloat {
        guard !stops.isEmpty else { return z }
        if let idx = stops.firstIndex(where: { abs($0 - z) < lensEpsilon }) {
            return stops[(idx + 1) % stops.count]
        }
        if let atOrAbove = stops.first(where: { $0 >= z - lensEpsilon }) {
            return atOrAbove
        }
        return stops[0]
    }

    /// Log-space factor from vertical drag distance. `dist` = originY − currentY (up positive = zoom in).
    static func factorFromDrag(originLog: CGFloat, dist: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat {
        clamp(exp(originLog + dist * logDragK), min: min, max: max)
    }

    /// Pinch: scale the factor that was active at pinch begin.
    static func factorFromPinch(originFactor: CGFloat, magnification: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat {
        // `max` is a parameter name — use Swift.max so it is not shadowed.
        clamp(originFactor * Swift.max(magnification, 0.01), min: min, max: max)
    }

    static func nearestStop(to z: CGFloat, in stops: [CGFloat]) -> CGFloat? {
        guard !stops.isEmpty else { return nil }
        return stops.min(by: { abs($0 - z) < abs($1 - z) })
    }

    /// Deduplicate sorted optical factors within `eps`.
    static func uniquedSorted(_ values: [CGFloat], eps: CGFloat = 0.01) -> [CGFloat] {
        let sorted = values.sorted()
        var out: [CGFloat] = []
        for v in sorted {
            if let last = out.last, abs(last - v) < eps { continue }
            out.append(v)
        }
        return out
    }

    /// Seed haptic debounce at gesture begin — latches the current stop so starting on 1× does not tick.
    static func initialOpticalStopHapticState(factor: CGFloat, stops: [CGFloat]) -> OpticalStopHapticState {
        var state = OpticalStopHapticState()
        if let idx = stopIndex(on: factor, stops: stops) {
            state.latchedStopIndex = idx
        }
        return state
    }

    /// Pure “should tick haptic” step: fire once when the factor crosses or lands on a stop, then
    /// require leaving that stop’s epsilon before the same index can tick again.
    static func opticalStopHapticTick(
        from previous: CGFloat,
        to next: CGFloat,
        stops: [CGFloat],
        state: OpticalStopHapticState
    ) -> (shouldTick: Bool, state: OpticalStopHapticState) {
        var nextState = state
        if let latched = nextState.latchedStopIndex,
           latched >= 0, latched < stops.count,
           abs(next - stops[latched]) >= lensEpsilon {
            nextState.latchedStopIndex = nil
        }

        guard let idx = stopIndexEnteredOrCrossed(from: previous, to: next, stops: stops) else {
            return (false, nextState)
        }
        if nextState.latchedStopIndex == idx {
            return (false, nextState)
        }
        nextState.latchedStopIndex = idx
        return (true, nextState)
    }

    /// Index of a stop within `lensEpsilon` of `z`, preferring the nearest when two overlap.
    static func stopIndex(on z: CGFloat, stops: [CGFloat]) -> Int? {
        var best: (Int, CGFloat)?
        for (i, s) in stops.enumerated() {
            let d = abs(s - z)
            guard d < lensEpsilon else { continue }
            if let cur = best, cur.1 <= d { continue }
            best = (i, d)
        }
        return best?.0
    }

    /// Stop index entered (into epsilon) or crossed between `previous` and `next`.
    /// Leaving a stop does not count — only landing on one or jumping clean through it.
    static func stopIndexEnteredOrCrossed(from previous: CGFloat, to next: CGFloat, stops: [CGFloat]) -> Int? {
        guard !stops.isEmpty, abs(previous - next) > 0.000_5 else { return nil }
        var best: (Int, CGFloat)?
        for (i, s) in stops.enumerated() {
            let wasOn = abs(previous - s) < lensEpsilon
            let nowOn = abs(next - s) < lensEpsilon
            let crossedThrough = !wasOn && !nowOn && (previous - s) * (next - s) < 0
            guard (nowOn && !wasOn) || crossedThrough else { continue }
            let score = abs(next - s)
            if let cur = best, cur.1 <= score { continue }
            best = (i, score)
        }
        return best?.0
    }
}

/// Device zoom range + optical lens stops (Variant G).
///
/// All `minFactor` / `maxFactor` / `opticalStops` / controller `factor` values are in **display**
/// space (what the pull and shutter show — matching Apple Camera), not raw
/// `AVCaptureDevice.videoZoomFactor`. On iPhone 17 Pro the hardware min is `1.0` (ultra-wide) while
/// `displayVideoZoomFactorMultiplier` is `0.5`, so UI shows `0.5×` at that hardware floor.
struct ZoomCapabilities: Equatable {
    /// Display-space minimum (e.g. 0.5 on triple-cam Pro).
    let minFactor: CGFloat
    /// Display-space maximum.
    let maxFactor: CGFloat
    /// Sorted optical stops in display space. Magnets + double-tap use these only.
    let opticalStops: [CGFloat]
    /// Highest optical stop; factors above this (+eps) are digital.
    let opticalMax: CGFloat
    /// `AVCaptureDevice.displayVideoZoomFactorMultiplier` — `display = hardware × multiplier`.
    let displayMultiplier: CGFloat

    /// Single-lens / simulator fallback when AVFoundation reports no virtual switch-overs.
    ///
    /// **Simulator + older single-wide phones:** `DiscoverySession` rarely surfaces triple/dual-wide,
    /// so `CameraSession.preferredVideoDevice` falls through to `.builtInWideAngleCamera` and
    /// `virtualDeviceSwitchOverVideoZoomFactors` is empty. Optical stops collapse to `[1]`;
    /// drag/pinch still work into digital (up to `maxFactor`); double-tap is a no-op cycle on 1×
    /// (or snaps back from digital → 1×). Real multi-cam devices replace this via
    /// `ZoomCapabilities.from(...)`.
    static let singleLensFallback = ZoomCapabilities(
        minFactor: 1,
        maxFactor: 10,
        opticalStops: [1],
        opticalMax: 1,
        displayMultiplier: 1)

    /// Build from a live `AVCaptureDevice` zoom report. Prefer calling on the session queue.
    ///
    /// - Parameters:
    ///   - deviceMin/deviceMax/switchOverFactors: raw `videoZoomFactor` space from AVFoundation.
    ///   - secondaryNativeFactors: `secondaryNativeResolutionZoomFactors` (e.g. 2× display on 17 Pro).
    ///   - displayMultiplier: `displayVideoZoomFactorMultiplier` (0.5 on iPhone 17 Pro triple-cam).
    static func from(deviceMin minZ: CGFloat,
                     deviceMax maxZ: CGFloat,
                     switchOverFactors: [CGFloat],
                     secondaryNativeFactors: [CGFloat] = [],
                     displayMultiplier: CGFloat = 1) -> ZoomCapabilities {
        let mult = displayMultiplier > 0 ? displayMultiplier : 1
        let loHW = min(minZ, maxZ)
        let hiHW = max(minZ, maxZ)
        let lo = loHW * mult
        let hi = hiHW * mult
        var stops: [CGFloat] = [lo]
        // 1× wide framing is always an optical detent when in display range.
        if lo <= 1 && 1 <= hi { stops.append(1) }
        for zHW in switchOverFactors {
            let z = zHW * mult
            if z >= lo && z <= hi { stops.append(z) }
        }
        for zHW in secondaryNativeFactors {
            let z = zHW * mult
            if z >= lo && z <= hi { stops.append(z) }
        }
        let unique = ZoomMath.uniquedSorted(stops)
        let opticalMax = unique.last ?? lo
        return ZoomCapabilities(
            minFactor: lo,
            maxFactor: hi,
            opticalStops: unique,
            opticalMax: opticalMax,
            displayMultiplier: mult)
    }

    func clamp(_ z: CGFloat) -> CGFloat {
        ZoomMath.clamp(z, min: minFactor, max: maxFactor)
    }

    /// Raw `videoZoomFactor` → pull / shutter display factor.
    func toDisplay(_ hardwareFactor: CGFloat) -> CGFloat {
        hardwareFactor * displayMultiplier
    }

    /// Pull / controller display factor → raw `videoZoomFactor` for the device.
    func toHardware(_ displayFactor: CGFloat) -> CGFloat {
        guard displayMultiplier > 0 else { return displayFactor }
        return displayFactor / displayMultiplier
    }
}
