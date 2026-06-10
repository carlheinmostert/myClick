import SwiftUI

/// The LASER CURTAIN (issue #153 item 4, build 361 — Carl: "the room has a laser trimmer"). A horizontal row
/// of small WHITE laser dots that idles at `beamYLocal` — halfway between the resting plate's top edge and
/// the screen top — and stays ALWAYS visible while the table is on (subtle at idle, brightening as the plate
/// feeds up to it). A thin beam runs vertically DOWNWARD from each dot. When a negative feeds UP through the
/// curtain (the parent's `LaserCurtainCut` slices the picture into lifting strips above the beam) a SPARKLE
/// of small white motes plays along the contact line where the plate meets the beam.
///
/// The whole curtain is the Light Table's only non-chinagraph accent and it is deliberately MONOCHROME WHITE
/// — no red, no invented accent colour (the no-colour-coding rule). Meaning is carried by the geography and
/// the motion, not by hue.
///
/// REDUCE MOTION: the dots + beams still show (they are static furniture, not motion), but the contact
/// sparkle — which is per-frame particle animation — is suppressed.
struct LaserCurtain: View {
    /// The beam row's y in the centred local frame the curtain shares with the strip (both offset by the
    /// parent's `centreOffset`). The dots sit on this line; the beams hang below it.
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

    /// How far the beam hangs below each dot. Short — it reads as the trimmer's cutting plane, not a full
    /// vertical line down the screen. Tunable.
    private let beamDrop: CGFloat = 26

    var body: some View {
        ZStack {
            beamComb
            if !reduceMotion, feed > 0 { sparkle }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: the beam comb — dots + downward beams, always on

    private var beamComb: some View {
        // Brighten as a plate approaches/feeds: idle → ~1 as `feed` rises. The dots never GROW (Carl: the
        // furniture stays put), only their glow firms up.
        let glow = idleOpacity + (1 - idleOpacity) * min(max(feed, 0), 1)
        return Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2 + beamYLocal      // beam line in the canvas's top-left coordinate space
            let count = max(dotCount, 1)
            // Span the plate width centred; first and last dots sit just inside the negative's edges.
            let usable = plateWidth
            let step = count > 1 ? usable / CGFloat(count - 1) : 0
            let startX = cx - usable / 2
            for i in 0..<count {
                let x = startX + CGFloat(i) * step
                // The downward beam — a thin white line fading as it drops (the cutting plane).
                var beam = Path()
                beam.move(to: CGPoint(x: x, y: cy))
                beam.addLine(to: CGPoint(x: x, y: cy + beamDrop))
                ctx.stroke(beam, with: .color(.white.opacity(glow * 0.5)), lineWidth: 1)
                // The dot itself.
                let dot = CGRect(x: x - dotRadius, y: cy - dotRadius,
                                 width: dotRadius * 2, height: dotRadius * 2)
                ctx.fill(Path(ellipseIn: dot), with: .color(.white.opacity(glow)))
            }
        }
        // A soft bloom on the whole comb so the dots read as light, not paint.
        .shadow(color: .white.opacity(glow * 0.6), radius: 4)
        .allowsHitTesting(false)
    }

    // MARK: the contact sparkle — small white motes along the slice line while feeding

    /// A cheap particle scatter along the beam line, animated by a `TimelineView` so it twinkles while the
    /// plate feeds through. Deterministic per-index phases (no per-frame RNG), each mote rising a little off
    /// the contact line and fading — reads as sparks off the cut. Intensity tracks `feed`.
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
                             with: .color(.white.opacity(cycle * intensity)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
