import SwiftUI

/// The cut + 16-strip shred overlay (slice 2 choreography). Two quick white "cut" snips at the left and
/// right film edges, then the current render is sliced into 16 vertical strips (via `CGImage.cropping`)
/// that tear UPWARD with a small per-strip random rotation and stagger.
///
/// CRITICAL — the shred is clipped to the PLATE frame, not the screen. This view is sized to the plate
/// (`plateSize`) and applies `.clipped()`, so each strip vanishes exactly at the plate's top edge and
/// never animates off-screen. This is the build-291 bug the mockup fixes (its `.negative` has
/// `overflow:hidden`); here the clip shape is the plate's own bounds.
struct ShredStrips: View {
    /// The 16 precomputed column crops (length `stripCount`). Cropping is a pure function of the fixed
    /// source render, so the parent crops ONCE when the shred starts via `columns(of:count:)` — not per
    /// SwiftUI animation tick (this view re-inits on every frame as `progress` drives the redraw).
    let strips: [CGImage?]
    /// The intact render — used only by the Reduce-Motion cross-fade fallback, which needs the whole image.
    let image: CGImage
    let plateSize: CGSize
    /// 0 = at rest (strips home), 1 = fully torn up and faded.
    let progress: Double
    /// Reduce Motion: skip the per-strip physics, cross-fade the whole render out instead.
    let reduceMotion: Bool

    private let stripCount = 16
    private let rebate: CGFloat = 26   // matches NegativeTrimFrame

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
            // First-pass Reduce Motion fallback: no strip physics — fade the whole render out in place.
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: plateSize.width, height: plateSize.height - rebate * 2)
                .opacity(1 - progress)
                .frame(width: plateSize.width, height: plateSize.height)
                .clipped()
                .allowsHitTesting(false)
        } else {
            ZStack {
                stripsLayer
                cuts
            }
            // Clip everything to the plate's own bounds: strips disappear at the table edge, not the
            // screen edge.
            .frame(width: plateSize.width, height: plateSize.height)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    // MARK: strips

    private var contentHeight: CGFloat { plateSize.height - rebate * 2 }
    private var stripWidth: CGFloat { plateSize.width / CGFloat(stripCount) }

    private var stripsLayer: some View {
        HStack(spacing: 0) {
            ForEach(0..<stripCount, id: \.self) { i in
                stripView(i)
            }
        }
        // Inset between the two rebates, like the photo in NegativeTrimFrame.
        .frame(width: plateSize.width, height: contentHeight)
        .frame(width: plateSize.width, height: plateSize.height)
    }

    @ViewBuilder
    private func stripView(_ i: Int) -> some View {
        // Stagger: each strip starts a little after the previous, so they don't all leave at once.
        let staggered = staggeredProgress(i)
        let lift = -staggered * plateSize.height * 1.15   // translateY(-115%) of plate height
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
        .frame(width: plateSize.width, height: contentHeight)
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
