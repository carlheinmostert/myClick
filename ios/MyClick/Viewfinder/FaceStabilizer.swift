import CoreGraphics

/// Tunables for the One-Euro filter (Casiez, Roussel & Vogel, "1euro filter", CHI 2012). One set is
/// shared across all faces. All four are device-tunable; the defaults bias HEAVY (calm) per device
/// feedback — the box should sit rock-steady when the face is still and only open up when it actually
/// moves.
///
///  - `minCutoff` Hz: the low-speed cutoff. LOWER = heavier smoothing / less jitter at rest (and a
///    touch more lag on slow motion). Carl wants it heavier, so this is biased low (~0.4).
///  - `beta`: speed coefficient. HIGHER = the cutoff opens up faster as the face speeds up, so fast
///    motion is tracked with little lag. Too high and jitter leaks back in during motion.
///  - `dCutoff` Hz: cutoff for the low-pass on the derivative (speed) estimate itself, so a noisy
///    per-frame speed doesn't make the adaptive cutoff jump around. ~1.0 is the paper's default.
struct OneEuroParams: Equatable {
    var minCutoff: CGFloat = 0.4
    var beta: CGFloat = 0.02
    var dCutoff: CGFloat = 1.0
    static let `default` = OneEuroParams()
}

/// A recognised face that has been temporally smoothed across frames. `rect`/`name` mirror
/// `RecognisedFace` (image-pixel coords, top-left origin) so it maps to the overlay the same way,
/// plus the bookkeeping the stabilizer needs: `misses` counts consecutive frames this face went
/// undetected (used for flicker tolerance), and `filter` carries the per-component One-Euro state so
/// the smoothing continues seamlessly frame to frame. LIVE PREVIEW ONLY — never baked into a saved
/// photo.
struct StabilizedFace: Equatable {
    var rect: CGRect
    var name: String
    /// Consecutive frames with no matching detection. 0 means matched this frame. A face is dropped
    /// once `misses` exceeds `maxMisses`, so a one- or two-frame detector flicker doesn't blink the box.
    var misses: Int
    /// Per-component One-Euro filter state (x, y, w, h). Carried across frames so each component keeps
    /// its own smoothed value + speed estimate.
    var filter: RectOneEuro

    /// The smoothed face surfaced to the overlay (drops the bookkeeping).
    var recognised: RecognisedFace { RecognisedFace(rect: rect, name: name) }
}

/// One scalar One-Euro low-pass with adaptive cutoff. Pure and deterministic: `filtered(_:dt:params:)`
/// returns the smoothed value AND the advanced state, so the caller threads state explicitly (no
/// hidden time, no Date — fully unit-testable given a fixed `dt`).
///
/// Math (paper):
///   exponential smoothing factor  a(cutoff)   = 1 / (1 + tau/dt),  tau = 1 / (2*pi*cutoff)
///   derivative                    dx          = (x - prevX) / dt
///   smoothed derivative           dxHat       = lowpass(dx, a(dCutoff))
///   adaptive cutoff               cutoff      = minCutoff + beta*|dxHat|
///   smoothed value                xHat        = lowpass(x, a(cutoff))
struct ScalarOneEuro: Equatable {
    /// True until the first sample has primed the state (first sample is passed through verbatim, so a
    /// new face snaps in at its detection value with no first-frame lag).
    private var hasPrev = false
    private var xPrev: CGFloat = 0      // previous RAW input (for the derivative)
    private var xHat: CGFloat = 0       // previous smoothed value
    private var dxHat: CGFloat = 0      // previous smoothed derivative

    /// Standard low-pass smoothing factor for a given cutoff and timestep.
    private static func alpha(cutoff: CGFloat, dt: CGFloat) -> CGFloat {
        let tau = 1 / (2 * .pi * max(cutoff, 1e-6))
        return 1 / (1 + tau / max(dt, 1e-6))
    }

    /// Filter one sample. Returns the smoothed value; mutates state in place.
    mutating func filtered(_ x: CGFloat, dt: CGFloat, params: OneEuroParams) -> CGFloat {
        guard hasPrev else {
            // First sample primes the state and passes through unchanged (snap-in, no lag).
            hasPrev = true
            xPrev = x; xHat = x; dxHat = 0
            return x
        }
        let dx = (x - xPrev) / max(dt, 1e-6)
        let ad = Self.alpha(cutoff: params.dCutoff, dt: dt)
        let edx = dxHat + ad * (dx - dxHat)              // low-pass the derivative
        let cutoff = params.minCutoff + params.beta * abs(edx)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let smoothed = xHat + a * (x - xHat)             // low-pass the value at the adaptive cutoff
        xPrev = x; xHat = smoothed; dxHat = edx
        return smoothed
    }
}

/// Four scalar One-Euro filters, one per CGRect component (x, y, w, h), threaded together.
struct RectOneEuro: Equatable {
    private var x = ScalarOneEuro()
    private var y = ScalarOneEuro()
    private var w = ScalarOneEuro()
    private var h = ScalarOneEuro()

    /// Filter a whole rect. Returns the smoothed rect; mutates the four component states in place.
    mutating func filtered(_ r: CGRect, dt: CGFloat, params: OneEuroParams) -> CGRect {
        CGRect(x: x.filtered(r.origin.x, dt: dt, params: params),
               y: y.filtered(r.origin.y, dt: dt, params: params),
               width: w.filtered(r.size.width, dt: dt, params: params),
               height: h.filtered(r.size.height, dt: dt, params: params))
    }
}

/// Pure, deterministic temporal smoothing for the live recognised-face boxes. Vision returns a
/// slightly different rect every frame even for a still face, so the raw outline buzzes. `step` runs
/// each box through a per-component One-Euro filter — a low-pass whose cutoff adapts to speed, so it
/// is VERY smooth when the face is still (kills jitter) but opens up when the face actually moves (no
/// lag on real motion) — and tolerates brief detect/no-detect flicker by aging boxes out over a few
/// frames instead of clearing instantly.
///
/// No time/Date inside: the caller supplies the previous state, this frame's detections, AND the
/// frame time delta `dt`, so the same inputs always produce the same output (unit-testable). This adds
/// NO detection or embedding to the frame loop; it is light array work (O(faces^2), and there are only
/// ever a few faces) on the already-computed per-frame detections.
struct FaceStabilizer {
    /// One smoothing step.
    /// - previous: the stabilized faces carried over from the last frame (with their filter state).
    /// - detections: this frame's RAW recognised faces from the FrameProcessor.
    /// - dt: seconds since the previous frame. Drives the One-Euro cutoffs; the caller supplies a real
    ///   delta from frame timestamps (with a sensible fallback). Must be > 0; clamped internally.
    /// - params: the One-Euro tunables (minCutoff / beta / dCutoff). Shared across all faces.
    /// - maxMisses: how many consecutive undetected frames a face survives before it is dropped
    ///   (flicker tolerance). ~2 damps the detect/no-detect blink.
    func step(previous: [StabilizedFace],
              detections: [RecognisedFace],
              dt: CGFloat,
              params: OneEuroParams,
              maxMisses: Int) -> [StabilizedFace] {
        var prevRemaining = previous
        var result: [StabilizedFace] = []

        // Match each detection to a previous face: same `name` first, tie-broken by nearest rect
        // centre, so a person keeps the same smoothed box (and its filter state) frame to frame and
        // two faces never swap identities. A matched previous face is consumed so it can't match two
        // detections.
        for detection in detections {
            if let idx = bestMatchIndex(for: detection, in: prevRemaining) {
                var prev = prevRemaining.remove(at: idx)
                // Advance this face's One-Euro filter toward the new detection. At low speed the box
                // barely moves (rock-steady); at high speed the cutoff opens and it follows promptly.
                let smoothed = prev.filter.filtered(detection.rect, dt: dt, params: params)
                result.append(StabilizedFace(rect: smoothed, name: detection.name,
                                             misses: 0, filter: prev.filter))
            } else {
                // New / unmatched detection: prime a fresh filter AT the detection rect — snap in,
                // no first-frame lag (the first sample passes through verbatim).
                var filter = RectOneEuro()
                let primed = filter.filtered(detection.rect, dt: dt, params: params)
                result.append(StabilizedFace(rect: primed, name: detection.name,
                                             misses: 0, filter: filter))
            }
        }

        // Previous faces with no detection this frame: keep them (frozen at their last smoothed rect,
        // filter state untouched) but age them. Drop only once misses exceeds maxMisses, so a brief
        // flicker is tolerated. A re-match above already reset misses to 0 (the face moved into
        // `result`, not here).
        for var stale in prevRemaining {
            stale.misses += 1
            if stale.misses <= maxMisses {
                result.append(stale)
            }
        }

        return result
    }

    /// Index of the best previous face for a detection: prefer a same-name candidate, choosing the
    /// nearest rect centre among those; if no name matches, fall back to the nearest centre overall.
    /// Returns nil only when there are no previous faces. Name-first keeps identities stable even when
    /// two people cross; the centre tie-break disambiguates two same-named faces (rare) and anchors the
    /// no-name fallback.
    private func bestMatchIndex(for detection: RecognisedFace, in candidates: [StabilizedFace]) -> Int? {
        guard !candidates.isEmpty else { return nil }
        let target = center(detection.rect)
        var bestNamed: (index: Int, dist: CGFloat)?
        var bestAny: (index: Int, dist: CGFloat)?
        for (i, c) in candidates.enumerated() {
            let d = squaredDistance(center(c.rect), target)
            if bestAny == nil || d < bestAny!.dist { bestAny = (i, d) }
            if c.name == detection.name, bestNamed == nil || d < bestNamed!.dist { bestNamed = (i, d) }
        }
        return (bestNamed ?? bestAny)?.index
    }

    private func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    private func squaredDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return dx * dx + dy * dy
    }
}
