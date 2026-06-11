import SwiftUI

/// The LASER-CURTAIN CUT composition (issue #153 item 4, build 361 — Carl: "the room has a laser trimmer").
/// The cut is no longer an in-the-air tear; the negative is FED UP through a horizontal row of white laser
/// beams (drawn by the sibling `LaserCurtain`) that slice the picture by GEOGRAPHY:
///   - BELOW the beam: the plate is INTACT — the part of the negative that hasn't fed through yet.
///   - ABOVE the beam: the picture is the existing 16 vertical `ShredStrips` columns, progressively
///     separating, lifting, and flying off the screen top.
/// The dividing line is the laser beam, FIXED in the strip's local frame at `beamYLocal`. As `progress` (the
/// fed-through fraction — 0 at first contact, 1 once the whole plate has passed) advances, the plate slides
/// UP behind the beam: the intact-below part shrinks as its bottom edge rises toward the beam, and more of
/// the picture emerges above as flying strips. The whole plate ends destroyed — at `progress == 1` the plate
/// has fully fed through and every strip has lifted off — so there is never a blank frame and nothing intact
/// is left behind (the parent also hides the live plate while a cut is mounted).
///
/// MAGIC-REVERSIBLE: during the drag `progress` IS the geometric `feedFraction`, so pulling the plate back
/// down below the beam reverses it — the strips slide back down and rejoin the intact plate (the geometry
/// reverses naturally, no special-casing). The release leg animates `progress` to 1.
///
/// REDUCE MOTION: no per-strip physics and no feed slide — the whole plate snapshot simply cross-fades out
/// in place (matching the long-standing RM cut fallback), since the geographic feed is itself motion.
struct LaserCurtainCut: View {
    /// The 16 precomputed column crops of the whole-plate snapshot (cropped ONCE by the parent — see
    /// `ShredStrips.columns`). These are the FULL-plate columns (rebates + holes + photo), so the strips
    /// carry the film frame, not just the bare picture.
    let strips: [CGImage?]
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

    private let stripCount = 16
    /// Extra per-strip lift past the feed itself, so the strips accelerate up and clear the screen as they
    /// finish. Sized to leave the visible area from the beam; the strips fade as they go, so over-travel is
    /// invisible. Tunable on device.
    private let extraLift: CGFloat = 520

    private var stripWidth: CGFloat { plateSize.width / CGFloat(stripCount) }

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

    // MARK: above the beam — the lifting strips

    /// The 16 columns at the plate's feed position, masked to show only what is ABOVE the beam, each lifting
    /// off with a deterministic per-strip rotation/stagger and fading as it leaves. The mask is what makes the
    /// strips appear to PEEL off the picture exactly at the beam line: only the fed-through portion shows here,
    /// the rest is still the intact plate below.
    private var stripsAboveBeam: some View {
        HStack(spacing: 0) {
            ForEach(0..<stripCount, id: \.self) { i in
                stripView(i)
            }
        }
        .frame(width: plateSize.width, height: plateSize.height)
        .offset(y: plateCentreY)
        .mask(halfPlane(below: false))
    }

    @ViewBuilder
    private func stripView(_ i: Int) -> some View {
        let staggered = staggeredProgress(i)
        // Lift off PAST the feed itself (the feed already raised them with the plate); accelerate and fade.
        let lift = -staggered * extraLift
        let rot = rotation(i) * staggered
        if i < strips.count, let column = strips[i] {
            Image(decorative: column, scale: 1, orientation: .up)
                .resizable()
                .frame(width: stripWidth, height: plateSize.height)
                .rotationEffect(.degrees(rot), anchor: .center)
                .offset(y: lift)
                .opacity(1 - staggered)
        } else {
            Color.clear.frame(width: stripWidth, height: plateSize.height)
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

    /// Per-strip rotation — DETERMINISTIC by index (a stable hash), NOT a fresh RNG: SwiftUI re-inits this view
    /// on every animated frame (progress drives the redraw), so a random roll would jitter the strips each
    /// tick. Mirrors `ShredStrips.rotation(_:)`.
    private func rotation(_ i: Int) -> Double {
        let h = (Double((i &* 2654435761) % 1000) / 1000.0)   // 0..<1, stable per i
        return (h * 8) - 4
    }
    private func delay(_ i: Int) -> Double { Double(i) * 0.012 }

    /// Per-strip stagger applied to the global progress, clamped 0…1, so the strips don't all leave at once
    /// and the last still completes by `progress == 1`.
    private func staggeredProgress(_ i: Int) -> Double {
        let span = 1.0 - 0.18
        let p = (progress - delay(i)) / span
        return min(max(p, 0), 1)
    }
}
