import CoreGraphics
import Foundation

/// Pure Variant G zoom math — magnets, log drag, double-tap cycle, optical/digital flags.
/// No AVFoundation; unit-tested in `ZoomControllerTests`. Tunables match
/// `docs/engineering/camera-zoom-control-variant-g.md` / the G mockup.
enum ZoomMath {
    /// Vertical drag gain: ~220 pt ≈ one e-fold (~2.7× relative). Distance-based; no velocity.
    static let logDragK: CGFloat = 0.0045
    /// Arm drag after this many points of vertical travel so taps do not zoom.
    static let dragArmThreshold: CGFloat = 10
    /// Soft magnet radius while gesturing (factor units).
    static let softMagnetRadius: CGFloat = 0.11
    /// Soft magnet pull strength at the stop (quadratic falloff inside the radius).
    static let softMagnetStrength: CGFloat = 0.42
    /// Stronger release snap window onto optical stops.
    static let releaseSnapRadius: CGFloat = 0.12
    /// Epsilon for "on an optical stop".
    static let lensEpsilon: CGFloat = 0.04
    /// Epsilon past optical max before the factor is treated as digital.
    static let digitalEpsilon: CGFloat = 0.02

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
}

/// Device zoom range + optical lens stops (Variant G).
struct ZoomCapabilities: Equatable {
    let minFactor: CGFloat
    let maxFactor: CGFloat
    /// Sorted optical stops (native lens / virtual-device switch-overs). Magnets + double-tap use these only.
    let opticalStops: [CGFloat]
    /// Highest optical stop; factors above this (+eps) are digital.
    let opticalMax: CGFloat

    /// Single-lens / simulator fallback when AVFoundation reports no virtual switch-overs.
    ///
    /// **Simulator + older single-wide phones:** `DiscoverySession` rarely surfaces triple/dual-wide,
    /// so `CameraSession.preferredVideoDevice` falls through to `.builtInWideAngleCamera` and
    /// `virtualDeviceSwitchOverVideoZoomFactors` is empty. Optical stops collapse to `[1]`;
    /// drag/pinch still work into digital (up to `maxFactor`); double-tap is a no-op cycle on 1×
    /// (or snaps back from digital → 1×). Real multi-cam devices replace this via
    /// `ZoomCapabilities.from(deviceMin:deviceMax:switchOverFactors:)`.
    static let singleLensFallback = ZoomCapabilities(
        minFactor: 1,
        maxFactor: 10,
        opticalStops: [1],
        opticalMax: 1)

    /// Build from a live `AVCaptureDevice`. Prefer calling on the session queue.
    static func from(deviceMin minZ: CGFloat,
                     deviceMax maxZ: CGFloat,
                     switchOverFactors: [CGFloat]) -> ZoomCapabilities {
        let lo = min(minZ, maxZ)
        let hi = max(minZ, maxZ)
        var stops: [CGFloat] = [lo]
        // Identity framing is always an optical detent when in range.
        if lo <= 1 && 1 <= hi { stops.append(1) }
        for z in switchOverFactors where z >= lo && z <= hi {
            stops.append(z)
        }
        let unique = ZoomMath.uniquedSorted(stops)
        let opticalMax = unique.last ?? lo
        return ZoomCapabilities(
            minFactor: lo,
            maxFactor: hi,
            opticalStops: unique,
            opticalMax: opticalMax)
    }

    func clamp(_ z: CGFloat) -> CGFloat {
        ZoomMath.clamp(z, min: minFactor, max: maxFactor)
    }
}
