import SwiftUI

/// One film frame on the continuous 35mm strip: the negative IMAGE area, with a black film rebate band
/// above and below, each band carrying a continuous row of TRANSPARENT sprocket perforations running the
/// full width of the frame. A small gray frame-number chip sits on each rebate. No corner radius — the
/// plate butts flush against its neighbours so the three plates in `LightTableView` read as ONE strip.
///
/// `trimHidden` drops the rebates entirely and renders the content full-bleed — the zoom-inspect mode,
/// where the film trim gets out of the way so the photo can fill the plate.
///
/// THE TRANSPARENT-PERFORATION TRICK. Real 35mm film has punched holes you can see through; here the
/// holes must reveal the frosted live viewfinder (`FrostedViewfinderBackdrop`) that sits BEHIND the whole
/// filmstrip in the parent ZStack. We can't just draw light-gray rectangles — that reads as plastic, not
/// a hole. Instead each rebate is a black bar with the sprocket holes PUNCHED OUT of it: the holes are
/// rounded rectangles drawn in `.blendMode(.destinationOut)`, which erases the band's pixels where they
/// land, leaving genuine transparency. The punch is wrapped in `.compositingGroup()` so destinationOut is
/// scoped to JUST that band (band = destination, holes = source) and does not erase the photo or anything
/// else on the plate. Because the band is now actually transparent there, the parent ZStack composites
/// the backdrop straight through the holes. The negative image in the centre is fully opaque and never
/// touched by the punch — only the two rebate bands carry holes.
///
/// (The parent must NOT paint an opaque black background behind the strip, or the holes would reveal that
/// black instead of the backdrop. The black the strip needs comes from the rebate bands themselves and
/// the thin frame-line the parent draws between butted plates.)
struct NegativeTrimFrame<Content: View>: View {
    let frameNumber: String
    let positionLabel: String
    var trimHidden: Bool = false
    @ViewBuilder var content: () -> Content

    /// Height of each black rebate band (top + bottom). The perforation row lives inside it.
    private let rebate: CGFloat = 26
    /// One sprocket hole, sized to read like 35mm perforations: small rounded rectangles, taller than wide.
    private let holeSize = CGSize(width: 11, height: 14)
    /// Centre-to-centre spacing of the perforations. Chosen so a whole number of holes tiles the plate
    /// width edge-to-edge and — crucially — so the pitch is identical on every plate, letting the rows line
    /// up seamlessly across the flush plate boundaries (one continuous run of holes across the whole strip).
    private let holePitch: CGFloat = 22

    var body: some View {
        if trimHidden {
            // Inspect mode: full-bleed photo, no film trim. Keep the slight rounding from the old design so
            // the zoomed plate still reads as a card rather than a hard rectangle.
            content().clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                // The negative image, inset so it lives BETWEEN the two rebate bands (never under the holes).
                content()
                    .padding(.vertical, rebate)
                // The two black rebate bands with their punched-through perforations and number chips.
                VStack(spacing: 0) {
                    rebateBand(label: frameNumber, alignChipTrailing: true)
                    Spacer(minLength: 0)
                    rebateBand(label: positionLabel, alignChipTrailing: false)
                }
            }
            // No corner radius and no clip: the plate is a flush rectangle that butts against its
            // neighbours so the strip reads continuous. The image content already fills its inset box.
        }
    }

    /// A single black rebate band: a continuous, full-width row of TRANSPARENT sprocket holes punched out
    /// of the black, plus the gray frame-number chip resting on top.
    ///
    /// The holes are drawn with `Canvas` (one transparent path per hole) so the perforation pitch is exact
    /// and width-independent — every plate uses the same `holePitch`, so the rows align across butted plate
    /// edges. The `.blendMode(.destinationOut)` + `.compositingGroup()` is what makes the holes real
    /// transparency (see the type comment): the group is the black bar, the canvas erases the holes from it.
    private func rebateBand(label: String, alignChipTrailing: Bool) -> some View {
        ZStack {
            // The black bar with holes punched clean through it. Composited as its own group so the
            // destinationOut erase is confined to this band and reveals the backdrop behind the strip.
            Rectangle()
                .fill(Color(white: 0.04))
                .overlay {
                    Canvas { ctx, size in
                        // Tile the holes from the left edge across the full width, centred vertically in the
                        // band. A small left margin keeps the first hole off the very edge; the constant
                        // pitch (not a width-derived spacing) is what makes neighbouring plates line up.
                        let margin = holePitch / 2
                        var x = margin
                        while x <= size.width - margin + 0.5 {
                            let rect = CGRect(x: x - holeSize.width / 2,
                                              y: (size.height - holeSize.height) / 2,
                                              width: holeSize.width,
                                              height: holeSize.height)
                            ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.black))
                            x += holePitch
                        }
                    }
                    // `.destinationOut` erases the band wherever the canvas painted a hole; the canvas colour
                    // is irrelevant (only its coverage matters), so opaque black gives a clean full erase.
                    .blendMode(.destinationOut)
                }
                // Confine destinationOut to the bar + its hole overlay: the bar is the destination, the holes
                // the source. Without this group the erase would punch through the whole plate, not just here.
                .compositingGroup()

            // The frame-number chip rides on the rebate: a gray rounded chip with black monospaced text.
            // The continuous perforations now own the spot the bare number used to sit in, so the number
            // moves onto its own legible chip.
            HStack(spacing: 0) {
                if alignChipTrailing { Spacer(minLength: 0) }
                Text(label)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(white: 0.08))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(white: 0.78),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                if !alignChipTrailing { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: rebate)
    }
}
