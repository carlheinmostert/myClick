import SwiftUI

/// The cut + 16-strip shred overlay (slice 2 choreography; reworked for the hand-driven cut, #153 item 11).
/// Two quick white "cut" snips at the left and right film edges, then the current render is sliced into 16
/// vertical strips (via `CGImage.cropping`) that tear UPWARD with a small per-strip deterministic rotation
/// and stagger.
///
/// WHOLE-NEGATIVE SHRED (issue #153 item 2). The source `image` is now a snapshot of the ENTIRE plate —
/// the `NegativeTrimFrame` (black rebate bands + punched sprocket perforations + the gutter frame-line) AND
/// the photo — rasterised by the parent (`wholePlateRender`). So the strips carry the film frame, not just
/// the bare picture: the WHOLE negative disintegrates upward and NOTHING intact is left behind (the parent
/// also hides the live plate while shredding, so there is no leftover blank frame). The strips therefore
/// span the FULL plate height (no rebate inset) — they ARE the plate.
///
/// TEAR IN THE AIR — the strips fly up and OFF the SCREEN top, NOT clipped to the plate. The hand lifts the
/// negative out of its slot first (the parent floats the centred plate on top), then on release this tear
/// plays ABOVE the strip: the negative must visibly come APART in the air and leave the top of the screen,
/// rather than vanishing INTO the film (the old, wrong reading where strips clipped at the plate's top
/// edge). So this view no longer applies `.clipped()` to the plate bounds, and the per-strip lift is sized
/// to clear the screen (`liftTravel`) regardless of where the plate was let go. The per-strip deterministic
/// rotation/stagger is preserved (a stable per-index tilt; see `rotation(_:)`).
struct ShredStrips: View {
    /// The 16 precomputed column crops (length `stripCount`). Cropping is a pure function of the fixed
    /// source render, so the parent crops ONCE when the shred starts via `columns(of:count:)` — not per
    /// SwiftUI animation tick (this view re-inits on every frame as `progress` drives the redraw).
    let strips: [CGImage?]
    /// The intact render — the WHOLE-PLATE snapshot. Used by the Reduce-Motion cross-fade fallback, which
    /// fades the entire plate out in place.
    let image: CGImage
    let plateSize: CGSize
    /// 0 = at rest (strips home), 1 = fully torn up and faded.
    let progress: Double
    /// Reduce Motion: skip the per-strip physics, cross-fade the whole render out instead.
    let reduceMotion: Bool

    private let stripCount = 16
    /// How far each strip travels up at full progress. Sized to clear the screen top from the plate's
    /// resting position (the plate is ~444pt and sits mid-screen, and on a cut the hand has already lifted
    /// it further), so the torn strips leave the visible area rather than stalling at the plate edge. Ample
    /// on purpose — the strips also fade out, so over-travel is invisible. Tunable on device.
    private let liftTravel: CGFloat = 1100

    /// Per-strip rotation + stagger. DETERMINISTIC by strip index, NOT `SystemRandomNumberGenerator`:
    /// SwiftUI re-inits this view on every animated frame (progress drives the redraw), so a fresh RNG
    /// would re-roll the rotations each tick and the strips would visibly jitter. A stable hash keeps
    /// each strip's tilt fixed for the whole tear.
    private func rotation(_ i: Int) -> Double {
        // Cheap stable pseudo-random in -4...4 from the strip index.
        let h = (Double((i &* 2654435761) % 1000) / 1000.0)   // 0..<1, stable per i
        return (h * 8) - 4
    }
    private func delay(_ i: Int) -> Double { Double(i) * 0.012 }

    var body: some View {
        if reduceMotion {
            // First-pass Reduce Motion fallback: no strip physics — fade the WHOLE plate snapshot out in
            // place (it already includes the film frame, so it fills the full plate).
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: plateSize.width, height: plateSize.height)
                .opacity(1 - progress)
                .allowsHitTesting(false)
        } else {
            ZStack {
                stripsLayer
                cuts
            }
            // Sized to the plate, but NOT clipped — the torn strips must animate up and OFF the screen top
            // (the tear happens in the air above the strip), so clipping to the plate bounds is exactly the
            // wrong reading. The strips fade as they leave, so the over-travel past the screen edge is
            // invisible.
            .frame(width: plateSize.width, height: plateSize.height)
            .allowsHitTesting(false)
        }
    }

    // MARK: strips

    /// The strips span the FULL plate height now — the source snapshot is the whole plate (rebates + holes +
    /// photo), so the columns are the full negative, not the inset photo (issue #153 item 2).
    private var contentHeight: CGFloat { plateSize.height }
    private var stripWidth: CGFloat { plateSize.width / CGFloat(stripCount) }

    private var stripsLayer: some View {
        HStack(spacing: 0) {
            ForEach(0..<stripCount, id: \.self) { i in
                stripView(i)
            }
        }
        // The strips ARE the plate (full height): no rebate inset.
        .frame(width: plateSize.width, height: plateSize.height)
    }

    @ViewBuilder
    private func stripView(_ i: Int) -> some View {
        // Stagger: each strip starts a little after the previous, so they don't all leave at once.
        let staggered = staggeredProgress(i)
        // Fly UP and OFF the screen top (no plate clip): the lift is sized to clear the screen, so the
        // negative comes apart in the air and leaves the visible area instead of stalling at the plate edge.
        let lift = -staggered * liftTravel
        let rot = rotation(i) * staggered

        if i < strips.count, let column = strips[i] {
            Image(decorative: column, scale: 1, orientation: .up)
                .resizable()
                .frame(width: stripWidth, height: contentHeight)
                .rotationEffect(.degrees(rot), anchor: .center)
                .offset(y: lift)
                .opacity(1 - staggered)
        } else {
            // Crop failed for this column — keep the layout intact with a clear slice.
            Color.clear.frame(width: stripWidth, height: contentHeight)
        }
    }

    /// Apply the per-strip stagger to the global progress and clamp to 0...1.
    private func staggeredProgress(_ i: Int) -> Double {
        // Compress the active window so the last strip still completes by progress == 1.
        let span = 1.0 - 0.18
        let p = (progress - delay(i)) / span
        return min(max(p, 0), 1)
    }

    /// Crop the source render into `count` vertical column images, ONCE per shred. The parent calls this
    /// when the tear starts and passes the result in as `strips`, so the crop math doesn't run per tick.
    static func columns(of image: CGImage, count: Int) -> [CGImage?] {
        let w = image.width
        let h = image.height
        let colW = w / count
        guard colW > 0 else { return Array(repeating: nil, count: count) }
        return (0..<count).map { i in
            let x = i * colW
            let cropW = (i == count - 1) ? (w - x) : colW   // last column takes the remainder
            return image.cropping(to: CGRect(x: x, y: 0, width: cropW, height: h))
        }
    }

    // MARK: cut snips

    /// Two thin white verticals at the film edges that flash during the first beat of the shred.
    private var cuts: some View {
        // The snip rides the first ~18% of progress: scale up, hold, then fade.
        let snip = min(progress / 0.18, 1)
        let snipOpacity = snip < 0.4 ? snip / 0.4 : (1 - (snip - 0.4) / 0.6)
        return HStack {
            cutBar(opacity: snipOpacity, scale: snip)
            Spacer()
            cutBar(opacity: snipOpacity, scale: snip)
        }
        .frame(width: plateSize.width, height: plateSize.height)
    }

    private func cutBar(opacity: Double, scale: Double) -> some View {
        Rectangle()
            .fill(Color.white)
            .frame(width: 3, height: contentHeight)
            .scaleEffect(y: max(scale, 0.001), anchor: .center)
            .shadow(color: .white.opacity(0.8), radius: 6)
            .opacity(opacity)
    }
}
