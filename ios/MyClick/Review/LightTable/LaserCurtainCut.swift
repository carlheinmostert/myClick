import SwiftUI

/// The LASER-CURTAIN CUT composition (issue #153 items 4/24, build 361 — Carl: "the room has a laser trimmer").
/// The cut is no longer an in-the-air tear; the negative is FED UP through a horizontal row of white laser
/// beams (drawn by the sibling `LaserCurtain`) that slice the picture by GEOGRAPHY:
///   - BELOW the beam: the plate is INTACT — the part of the negative that hasn't fed through yet.
///   - ABOVE the beam: the picture is the KERF SHRED crops (issue #153 item 24 — 12 edge-inset beams cut 13
///     physically-narrower shreds separated by kerf-wide vaporised channels), progressively separating,
///     lifting, and flying off the screen top.
/// The dividing line is the laser beam, FIXED in the strip's local frame at `beamYLocal`. As `progress` (the
/// fed-through fraction — 0 at first contact, 1 once the whole plate has passed) advances, the plate slides
/// UP behind the beam: the intact-below part shrinks as its bottom edge rises toward the beam, and more of
/// the picture emerges above as flying shreds. The whole plate ends destroyed — at `progress == 1` the plate
/// has fully fed through and every shred has lifted off — so there is never a blank frame and nothing intact
/// is left behind (the parent also hides the live plate while a cut is mounted).
///
/// THE KERF (issue #153 item 24, Carl 2026-06-11). The shreds are positioned at their ACTUAL kerf rects in
/// plate-point space (`shredRects`, from `Kerf.shredRects`), NOT butted flush in an HStack — so above the beam
/// they are separated by the kerf-wide channels the beams vaporised (the frosted backdrop shows through the
/// gaps), and each shred is narrower than a clean split. The two outermost shreds keep their uncut outer edges.
///
/// MAGIC-REVERSIBLE: during the drag `progress` IS the geometric `feedFraction`, so pulling the plate back
/// down below the beam reverses it — the shreds slide back down and rejoin the intact plate (the geometry
/// reverses naturally, no special-casing). The release leg animates `progress` to 1. The KNIT survives the
/// kerf: at `progress == 0` the shreds sit at their rest rects with zero lift, and the parent's pull-back heal
/// closes the strip whole (the intact-below render covers the channels at rest), so the heal is pixel-equal.
///
/// REDUCE MOTION: no per-shred physics and no feed slide — the whole plate snapshot simply cross-fades out
/// in place (matching the long-standing RM cut fallback), since the geographic feed is itself motion.
struct LaserCurtainCut: View {
    /// The precomputed KERF SHRED crops of the whole-plate snapshot (cropped ONCE by the parent — see
    /// `ShredStrips.shreds`). These are the FULL-plate shreds (rebates + holes + photo), so the slices carry
    /// the film frame, not just the bare picture. One per entry in `shredRects`.
    let strips: [CGImage?]
    /// The kerf SHRED rects in plate-POINT space (`Kerf.shredRects`) — each shred's x-origin and width, so the
    /// shreds render at their real kerf positions with the vaporised channels between them (issue #153 item 24).
    let shredRects: [CGRect]
    /// The intact whole-plate snapshot — the source the columns are cut from, drawn as the below-beam plate
    /// and used by the Reduce-Motion cross-fade.
    let render: CGImage
    let plateSize: CGSize
    /// The laser beam's y in this layer's LOCAL (centred) coordinate frame — the same frame the layer is
    /// centred in (shared with the strip via the parent's `centreOffset`). The geographic split happens here.
    let beamYLocal: CGFloat
    /// 0 = plate fully below the beam (nothing fed), 1 = the whole plate has fed up past the beam and the
    /// strips have flown off. Hand-driven during the drag (the geometric `feedFraction`); animated to 1 on
    /// release.
    let progress: Double
    /// The film rebate band height (top AND bottom) of the plate (`NegativeTrimFrame.rebate`), passed in so the
    /// cut knows where the PICTURE aperture ends and the bare black sprocket band begins. Drives the empty-band
    /// cutoff (issue #153 item 2). Constant-derived; the view owns the value.
    let rebate: CGFloat
    /// True only on the RELEASE LEG — after the finger has let go and the cut is feeding the remainder up on its
    /// own (issue #153 item 2). The empty-band cutoff applies ONLY here: during the LIVE drag the below-beam
    /// render must behave byte-identically to before (the hand-driven law), so the cutoff is gated on this.
    let releasing: Bool
    let reduceMotion: Bool

    /// How many shreds there are this cut (== `shredRects.count`, the 13 kerf shreds). They all feed through the
    /// beam together (issue #153 item 26 — rigid formation, no per-shred phase), so this only sizes the loop.
    private var shredCount: Int { shredRects.count }
    /// Extra lift past the feed itself — the SAME for every shred (issue #153 item 26), so the comb accelerates
    /// up and clears the screen in rigid formation. Sized to leave the visible area from the beam; the shreds
    /// fade as they go, so over-travel is invisible. Tunable on device.
    private let extraLift: CGFloat = 520

    /// The feed fraction at which the picture aperture's bottom edge has fully crossed up past the beam — past
    /// it the below-beam remainder is pure rebate (issue #153 item 2). A pure function of the plate geometry
    /// (`LaserFeed.aperturePassedFraction`); independent of the beam y.
    private var aperturePassed: Double {
        LaserFeed.aperturePassedFraction(plateHeight: plateSize.height, rebate: rebate)
    }

    /// Whether the intact-below-beam sliver should still render. During the LIVE drag (`!releasing`) it ALWAYS
    /// renders — byte-identical to before, so pulling the plate back down rejoins the strips as today. On the
    /// RELEASE LEG it clears the instant the picture aperture has fully fed past the beam: past `aperturePassed`
    /// only the bare bottom rebate band would show (the empty film band the rig caught parked at strip height),
    /// so we stop drawing it rather than leave a pictureless sprocket sliver hanging.
    private var showsIntactBelowBeam: Bool {
        guard releasing else { return true }
        return progress < aperturePassed
    }

    /// The plate's centre y as it feeds UP through the fixed beam. At `progress == 0` the plate TOP edge sits
    /// on the beam (`centre = beam + height/2`); at `progress == 1` the plate BOTTOM edge sits on the beam
    /// (`centre = beam - height/2`). Linear in progress — the plate is rigid as it feeds.
    private var plateCentreY: CGFloat {
        beamYLocal + plateSize.height / 2 - CGFloat(progress) * plateSize.height
    }

    var body: some View {
        if reduceMotion {
            // RM: no geographic feed — cross-fade the whole plate out in place (the long-standing RM cut
            // fallback). It already includes the film frame, so it fills the full plate.
            Image(decorative: render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: plateSize.width, height: plateSize.height)
                .opacity(1 - progress)
                .allowsHitTesting(false)
        } else {
            ZStack {
                // The intact-below-beam plate, until the picture aperture has fed clear of the beam on the
                // release leg — past which only a pictureless rebate band would show (issue #153 item 2, the
                // empty-band fix). The strips above the beam carry the rest of the destruction to completion.
                if showsIntactBelowBeam { intactBelowBeam }
                stripsAboveBeam
            }
            // NOT clipped to the plate — the strips fly up and OFF the screen top, above the beam. The layer is
            // plate-sized for positioning only; children are free to render outside it.
            .frame(width: plateSize.width, height: plateSize.height)
            .allowsHitTesting(false)
        }
    }

    // MARK: below the beam — the intact plate, still to be fed through

    /// The intact whole-plate render at its feed position, masked to show only what is still BELOW the beam.
    /// As the plate feeds up (`plateCentreY` rising) the visible intact part shrinks from the top down, its
    /// bottom edge rising toward the beam — the picture being consumed by the laser.
    private var intactBelowBeam: some View {
        Image(decorative: render, scale: 1, orientation: .up)
            .resizable()
            .scaledToFill()
            .frame(width: plateSize.width, height: plateSize.height)
            .offset(y: plateCentreY)
            .mask(halfPlane(below: true))
    }

    // MARK: above the beam — the lifting kerf shreds

    /// The kerf SHREDS at the plate's feed position, masked to show only what is ABOVE the beam, all lifting off
    /// TOGETHER in rigid formation — same lift, same height, same fade (issue #153 item 26 — the film feeds
    /// straight through; there is no per-shred wave stagger). Each shred is positioned at its REAL kerf rect
    /// (issue #153 item 24) so the vaporised channels sit between them and the slices are physically narrower
    /// than a clean split. The mask is what makes the shreds appear to PEEL off the picture exactly at the beam
    /// line: only the fed-through portion shows here, the rest is still the intact plate below. Positioned
    /// absolutely (a ZStack with per-shred `position`) rather than an HStack, because the kerf gaps mean the
    /// slices no longer butt edge-to-edge.
    private var stripsAboveBeam: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<shredCount, id: \.self) { i in
                stripView(i)
            }
        }
        .frame(width: plateSize.width, height: plateSize.height, alignment: .topLeading)
        .offset(y: plateCentreY)
        .mask(halfPlane(below: false))
    }

    @ViewBuilder
    private func stripView(_ i: Int) -> some View {
        let rect = shredRects[i]
        if i < strips.count, let shred = strips[i] {
            // RIGID FORMATION (issue #153 item 26). The lift and the fade are a pure function of the GLOBAL feed
            // `progress` (`ShredFormation`), the SAME for every shred — no per-index delay, no per-index rotation
            // tumble — so the whole comb crosses the beam together and emerges on the far side AT THE SAME HEIGHT,
            // like a strip of film fed straight up. The only horizontal structure is the kerf: `.frame` sizes the
            // shred to its kerf width and `.position` anchors it at its kerf-rect centre within the plate frame,
            // so the vaporised channels (item 24, unchanged) sit as gaps between the slices. The previous code
            // rotated each shred about its OWN centre by a staggered amount; with no rotation the position/frame
            // order no longer carries that subtlety, and the comb stays rigid.
            Image(decorative: shred, scale: 1, orientation: .up)
                .resizable()
                .frame(width: rect.width, height: plateSize.height)
                .offset(y: -ShredFormation.extraLift(progress: progress, extraLift: extraLift))
                .opacity(ShredFormation.opacity(progress: progress))
                // Anchor the shred at its kerf rect's centre within the plate frame.
                .position(x: rect.midX, y: plateSize.height / 2)
        }
    }

    // MARK: geometry helpers

    /// A half-plane mask split at the beam. The layer is centred, so the beam at `beamYLocal` is offset from
    /// the layer centre; a tall opaque rectangle whose inner edge sits on the beam reveals one side. `below`
    /// reveals everything at or below the beam (the intact plate), `!below` everything above it (the strips).
    /// The rectangle is screen-tall so it covers the whole travel either way.
    private func halfPlane(below: Bool) -> some View {
        let bigHeight = plateSize.height * 4   // ample cover past the plate in either direction
        return Rectangle()
            .frame(width: plateSize.width, height: bigHeight)
            // Place the rectangle so its INNER edge lands on the beam: for "below", the rect extends downward
            // from the beam (its centre is bigHeight/2 below the beam); for "above", upward.
            .offset(y: below ? beamYLocal + bigHeight / 2 : beamYLocal - bigHeight / 2)
    }

    // THE WAVE STAGGER IS RETIRED (issue #153 item 26, Carl 2026-06-11). This view used to carry three per-index
    // helpers that fanned the shreds into a diagonal wave:
    //   - `rotation(i)`   — a deterministic per-shred roll (±4°) so each slice tumbled on its own axis;
    //   - `delay(i)`      — a per-index departure delay of `i * 0.012`, so shred 0 led and shred 12 trailed;
    //   - `staggeredProgress(i)` — `(progress - delay(i)) / 0.82`, the per-shred phase that the lift/fade/rotation
    //                       all read, producing the wave.
    // The two feel constants that MADE the wave — the `0.012` per-index delay step and the `0.18` lead/trail span
    // (the `1.0 - 0.18` divisor) — are GONE, deliberately. The physics: a strip of film fed straight up through a
    // horizontal laser row is rigid; every shred crosses the beam at the same instant and rises by the same
    // amount, emerging on the far side at the SAME HEIGHT. A per-index phase would diagonalise that — not natural.
    // The lift and fade now come from `ShredFormation`, a pure function of the GLOBAL progress with no `i`, so the
    // comb stays rigid; the only horizontal structure left is the kerf (item 24, untouched). Nothing replaces the
    // rotation — a rigid comb does not tumble.
}
