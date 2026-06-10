import SwiftUI

/// The LASER CURTAIN (issue #153 item 4, build 361 — Carl: "the room has a laser trimmer"). A horizontal row
/// of small laser dots that idles at `beamYLocal` — halfway between the resting plate's top edge and the
/// screen top — and stays ALWAYS visible while the table is on (subtle at idle, brightening as the plate feeds
/// up to it). When a negative feeds UP through the curtain (the parent's `LaserCurtainCut` slices the picture
/// into lifting strips above the beam) a SPARKLE of small motes plays along the contact line where the plate
/// meets the beam.
///
/// COLOUR (Carl 2026-06-10 — the one sanctioned colour): the lasers are RED. Red is DESCRIPTIVE of the object
/// — a laser trimmer's beam — not a colour-coded verdict, so it does not break the no-colour-coding rule: cut
/// and keep are still told apart by geography, motion, the word, and the haptic, never by hue. The red is
/// `Color.chinagraph` (#E11D2A), the wax-pencil red already parked in `Theme.swift`; reusing it avoids a second
/// invented constant. Each dot is a red glow around a WHITE-HOT core — the way a real laser point reads: a hot
/// white centre bleeding into a red bloom.
///
/// DRESS-UP (issue #153 item 7): the dots are no longer dead points with a beam line hanging beneath them.
/// There is NO downward beam (removed — dots only), and each dot is ALIVE: a cheap `TimelineView`-driven
/// shimmer of tiny red micro-glints flickers AROUND it, like a laser point scattering in the air. The dots
/// themselves never grow (Carl: the furniture stays put) — only their glow firms up and the glints twinkle.
///
/// REDUCE MOTION: the dots still show (static furniture, not motion), but BOTH per-frame particle animations —
/// the around-the-dot shimmer AND the contact sparkle — are suppressed; the dots render as plain static points.
struct LaserCurtain: View {
    /// The beam row's y in the centred local frame the curtain shares with the strip (both offset by the
    /// parent's `centreOffset`). The dots sit on this line.
    let beamYLocal: CGFloat
    /// The dots span this width (the plate width), centred — the beam comb is exactly as wide as a negative.
    let plateWidth: CGFloat
    let dotCount: Int
    let dotRadius: CGFloat
    /// Resting (no plate near) dot opacity — present but subtle.
    let idleOpacity: Double
    let sparkleCount: Int
    /// 0…1 — how much of a plate is currently fed through the beam (`shred.progress`). Brightens the dots and
    /// drives the contact sparkle; 0 at idle.
    let feed: Double
    let reduceMotion: Bool

    /// The laser red — the wax-pencil red parked in `Theme.swift`, reused here as the sanctioned laser colour
    /// (issue #153 item 7, Carl 2026-06-10) rather than inventing a second red constant.
    private let laserRed = Color.chinagraph
    /// How many micro-glints shimmer around EACH dot (issue #153 item 7b). A handful reads as a laser point
    /// scattering in the air without clutter. Cheap; deterministic per-index phases, no per-frame RNG.
    private let glintsPerDot = 4
    /// The radius (pt) the glints orbit their dot at. Small — the shimmer hugs the dot, it does not spray.
    private let glintOrbit: CGFloat = 5
    /// Each glint's own radius (pt). Tiny specks of red light.
    private let glintRadius: CGFloat = 0.9
    /// The white-hot core's radius as a fraction of `dotRadius` — the hot centre inside the red bloom.
    private let coreFraction: CGFloat = 0.55

    var body: some View {
        ZStack {
            beamComb
            if !reduceMotion { glints }
            if !reduceMotion, feed > 0 { sparkle }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The dot centres, spread across the plate width, centred — first and last dots sit just inside the
    /// negative's edges. Computed against the laid-out canvas centre `cx`. Shared by the comb and the glints
    /// so the shimmer rides exactly on the dots.
    private func dotCentres(cx: CGFloat) -> [CGFloat] {
        let count = max(dotCount, 1)
        let step = count > 1 ? plateWidth / CGFloat(count - 1) : 0
        let startX = cx - plateWidth / 2
        return (0..<count).map { startX + CGFloat($0) * step }
    }

    // MARK: the beam comb — red glow + white-hot core, always on (no downward beam; issue #153 item 7a)

    private var beamComb: some View {
        // Brighten as a plate approaches/feeds: idle → ~1 as `feed` rises. The dots never GROW (Carl: the
        // furniture stays put), only their glow firms up.
        let glow = idleOpacity + (1 - idleOpacity) * min(max(feed, 0), 1)
        return Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2 + beamYLocal      // beam line in the canvas's top-left coordinate space
            let coreR = dotRadius * coreFraction
            for x in dotCentres(cx: cx) {
                // The red bloom — the laser point's glow.
                let bloom = CGRect(x: x - dotRadius, y: cy - dotRadius,
                                   width: dotRadius * 2, height: dotRadius * 2)
                ctx.fill(Path(ellipseIn: bloom), with: .color(laserRed.opacity(glow)))
                // The white-hot core inside it — the hot centre of the beam.
                let core = CGRect(x: x - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2)
                ctx.fill(Path(ellipseIn: core), with: .color(.white.opacity(glow)))
            }
        }
        // A soft RED bloom on the whole comb so the dots read as laser light, not paint.
        .shadow(color: laserRed.opacity(glow * 0.7), radius: 4)
        .allowsHitTesting(false)
    }

    // MARK: the around-the-dot shimmer — tiny red micro-glints flickering on each dot (issue #153 item 7b)

    /// A cheap `TimelineView`-driven shimmer: a few tiny RED specks orbit each dot, twinkling in and out. The
    /// glow tracks `feed` so the shimmer firms up as a plate approaches, but the glints are present (faint) at
    /// idle too — the laser is alive the whole time. Deterministic per-(dot, glint) phases, no per-frame RNG,
    /// so they shimmer rather than jitter randomly each frame. None under Reduce Motion (suppressed at the call
    /// site) — the dots are then plain static points.
    private var glints: some View {
        let glow = idleOpacity + (1 - idleOpacity) * min(max(feed, 0), 1)
        return TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let cx = size.width / 2
                let cy = size.height / 2 + beamYLocal
                let centres = dotCentres(cx: cx)
                let per = max(glintsPerDot, 0)
                for (d, x) in centres.enumerated() {
                    for g in 0..<per {
                        // Stable per-(dot, glint) phase + a fixed orbital angle, so each speck has its own
                        // home on the dot and its own twinkle rhythm — a shimmer, not a swarm.
                        let phase = Double(d) * 0.7 + Double(g) * 1.9
                        let angle = (Double(g) / Double(max(per, 1))) * 2 * .pi + Double(d) * 0.4
                        let twinkle = (sin(t * 4 + phase) + 1) / 2           // 0…1
                        // The speck breathes a little in and out along its orbital angle as it twinkles.
                        let r = glintOrbit * CGFloat(0.5 + 0.5 * twinkle)
                        let gx = x + r * CGFloat(cos(angle))
                        let gy = cy + r * CGFloat(sin(angle))
                        let rect = CGRect(x: gx - glintRadius, y: gy - glintRadius,
                                          width: glintRadius * 2, height: glintRadius * 2)
                        ctx.fill(Path(ellipseIn: rect),
                                 with: .color(laserRed.opacity(twinkle * glow)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: the contact sparkle — small red motes along the slice line while feeding

    /// A cheap particle scatter along the beam line, animated by a `TimelineView` so it twinkles while the
    /// plate feeds through. Deterministic per-index phases (no per-frame RNG), each mote rising a little off
    /// the contact line and fading — reads as RED sparks off the cut. Intensity tracks `feed`.
    private var sparkle: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let cx = size.width / 2
                let cy = size.height / 2 + beamYLocal
                let intensity = min(max(feed, 0), 1)
                let count = max(sparkleCount, 0)
                for i in 0..<count {
                    // Stable per-mote phase + horizontal home, so motes don't jitter randomly each frame.
                    let phase = Double(i) * 0.3163
                    let cycle = (sin(t * 3 + phase) + 1) / 2          // 0…1 twinkle
                    let homeX = cx - plateWidth / 2
                        + CGFloat((Double(i) / Double(max(count - 1, 1)))) * plateWidth
                    // A small horizontal wobble + a rise off the contact line as the mote brightens.
                    let wobble = CGFloat(sin(t * 5 + phase * 2)) * 3
                    let rise = CGFloat(cycle) * 6
                    let r: CGFloat = 1.2
                    let rect = CGRect(x: homeX + wobble - r, y: cy - rise - r,
                                      width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .color(laserRed.opacity(cycle * intensity)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
