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
/// The idle dot RADIUS was DOUBLED (issue #153 item 7a, Carl 2026-06-10) — that constant lives in
/// `LightTableView` and is passed in as `dotRadius`.
///
/// SPARK SHOWERS (issue #153 item 7c, Carl 2026-06-10: "the dots themselves throw spark showers"): while the
/// film is FEEDING (`feed > 0`), each dot continuously throws a small fan of discrete sparks that fly off, arc
/// down under gravity, and fade — a cutting-tool's spray, white-hot at the tip cooling to laser red. This is
/// DISTINCT FROM and ADDITIONAL TO the contact-line `sparkle`: the sparkle scatters motes along the whole slice;
/// the showers launch off each DOT. At idle (no feed) there are no showers — just the calm glinting dots.
///
/// REDUCE MOTION: the dots still show (static furniture, not motion), but ALL three per-frame particle layers —
/// the around-the-dot shimmer, the contact sparkle, AND the spark showers — are suppressed; the dots render as
/// plain static points.
struct LaserCurtain: View {
    /// The beam row's y in the centred local frame the curtain shares with the strip (both offset by the
    /// parent's `centreOffset`). The dots sit on this line.
    let beamYLocal: CGFloat
    /// The dots span this width (the plate width), centred — the beam comb is exactly as wide as a negative.
    let plateWidth: CGFloat
    let dotCount: Int
    let dotRadius: CGFloat
    /// The far-left and far-right beams are INSET from the plate edges by this much (issue #153 item 24b), so the
    /// outermost beams never trim the picture's very edge. Passed in from `LightTableView` (where Carl tunes it),
    /// and shared with the cut's kerf geometry (`Kerf.beamCentresX`) so the dots sit EXACTLY where the channels cut.
    let edgeInset: CGFloat
    /// Resting (no plate near) dot opacity — present but subtle.
    let idleOpacity: Double
    let sparkleCount: Int
    /// SPARK SHOWER tunables (issue #153 item 7c) — passed in from `LightTableView` (where Carl tunes them).
    /// How many sparks each dot throws, their launch speed (pt/s), their lifetime (s), and the downward pull
    /// (pt/s^2) that bends the arc. Drive the cutting-tool spray off each dot while the film feeds.
    let sparkShowerPerDot: Int
    let sparkShowerSpeed: CGFloat
    let sparkShowerLife: Double
    let sparkShowerGravity: CGFloat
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
            // SPARK SHOWERS (issue #153 item 7c) — the dots throw a cutting-tool spray while the film feeds.
            // ADDITIONAL to the contact-line `sparkle`, off each DOT rather than along the slice. None under
            // Reduce Motion (the dots stay calm static points).
            if !reduceMotion, feed > 0 { sparkShowers }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The dot centres, EDGE-INSET across the plate width (issue #153 item 24b) — the far-left/far-right dots sit
    /// `edgeInset` inside the negative's edges, never on the very edge. Computed against the laid-out canvas
    /// centre `cx` by mapping the shared plate-POINT beam centres (`Kerf.beamCentresX`, also the cut's channel
    /// centres) into canvas space, so the dots, the vaporised channels, and the crop are one geometry. Shared by
    /// the comb and the glints so the shimmer rides exactly on the dots.
    private func dotCentres(cx: CGFloat) -> [CGFloat] {
        let startX = cx - plateWidth / 2
        return Kerf.beamCentresX(plateWidth: plateWidth, beamCount: dotCount, edgeInset: edgeInset)
            .map { startX + $0 }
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

    // MARK: the spark showers — discrete sparks flying off EACH dot while the film feeds (issue #153 item 7c)

    /// The cutting-tool spray: each dot continuously throws a small fan of discrete sparks that fly off, arc
    /// down under gravity, and fade out — born white-hot at the tip and cooling to laser red as they go. This
    /// is DISTINCT from `sparkle` (which scatters motes along the whole contact LINE); these launch from each
    /// DOT'S position, like a trimmer biting metal. Intensity tracks `feed`. None under Reduce Motion (gated at
    /// the call site).
    ///
    /// DETERMINISTIC, no per-frame RNG: the Canvas re-renders every animation tick, so each spark's launch
    /// angle and speed are STABLE functions of its (dot, spark) index, and its age is a sawtooth of wall-clock
    /// time offset by a per-spark phase — so sparks are born and die continuously (a steady shower) rather than
    /// jittering randomly each frame. Position integrates the launch velocity + gravity over the age; opacity
    /// fades over the life; the hot white tip shows early in the age and gives way to red.
    private var sparkShowers: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let cx = size.width / 2
                let cy = size.height / 2 + beamYLocal
                let intensity = min(max(feed, 0), 1)
                let centres = dotCentres(cx: cx)
                let per = max(sparkShowerPerDot, 0)
                let life = max(sparkShowerLife, 0.0001)
                for (d, x) in centres.enumerated() {
                    for s in 0..<per {
                        // Stable launch direction + speed + a lifecycle phase, all per-(dot, spark). The fan
                        // spreads upward-and-out (a trimmer throws sparks up off the cut), each spark its own
                        // angle within the spread and its own speed jitter — deterministic, never random.
                        let seed = Double(d) * 1.37 + Double(s) * 0.61
                        let spread = (Double(s) / Double(max(per - 1, 1))) - 0.5     // -0.5…0.5 across the fan
                        let angle = -.pi / 2 + spread * 1.1                          // up, fanned ~±31°
                        let speed = sparkShowerSpeed * CGFloat(0.7 + 0.3 * sin(seed * 2.3))
                        // Sawtooth age 0…life, offset per spark so the shower is staggered, not synchronised.
                        let phase = seed.truncatingRemainder(dividingBy: life)
                        let age = (t + phase).truncatingRemainder(dividingBy: life)
                        let a = CGFloat(age)
                        // Integrate the launch velocity + gravity: x drifts at constant vx, y rises then falls.
                        let vx = speed * CGFloat(cos(angle))
                        let vy = speed * CGFloat(sin(angle))                         // negative = up
                        let px = x + vx * a
                        let py = cy + vy * a + 0.5 * sparkShowerGravity * a * a
                        // Fade over the life; the tip is white-hot for the first third of the age, then red.
                        let ageFraction = age / life
                        let fade = CGFloat(1 - ageFraction)
                        let alpha = fade * CGFloat(intensity)
                        let r: CGFloat = 1.4 * fade + 0.4                            // sparks shrink as they cool
                        let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
                        let hot = ageFraction < 0.33
                        ctx.fill(Path(ellipseIn: rect),
                                 with: .color((hot ? Color.white : laserRed).opacity(Double(alpha))))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
