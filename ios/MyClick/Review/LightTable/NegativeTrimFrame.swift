import SwiftUI

/// THE SINGLE SOURCE of the 35mm plate aperture geometry (DUPC-3). These three numbers define where a
/// plate's PICTURE area sits inside its plate: the rebate band height, the sprocket-hole size, and the
/// horizontal gutter. `NegativeTrimFrame` draws from them, and every other holder of the numbers —
/// `LightTableView.plateRebate`/`plateGutter`, `LightTableInspectEditor.frameHoleHeight`, and the
/// `LightTableLayoutTests` mirrors — forwards to these symbols rather than re-typing the literals, so the
/// geometry can never drift between the strip render, the laser cut, the tap un-projection, the loupe's
/// inter-frame band, and the tests. (`holePitch` stays private to `NegativeTrimFrame`: nothing outside
/// the view depends on it.)
enum NegativeTrimGeometry {
    /// Height of each black rebate band (top + bottom). The perforation row lives inside it.
    static let rebate: CGFloat = 26
    /// One sprocket hole, sized to read like 35mm perforations: small rounded rectangles, taller than wide.
    static let holeSize = CGSize(width: 11, height: 14)
    /// The horizontal inset of the negative image inside its plate — the black GUTTER on each side. Two
    /// butted plates show 2x this as the black frame-line between pictures: a real negative is NOT edge-to-
    /// edge, there is film between frames (Carl). The perforation rebates stay full-width, so the holes run
    /// continuous across the strip while only the IMAGES are separated. Device-tunable.
    static let gutter: CGFloat = 6
}

/// One film frame on the continuous 35mm strip: the negative IMAGE area, with a black film rebate band
/// above and below, each band carrying a continuous row of TRANSPARENT sprocket perforations running the
/// full width of the frame. The image is inset horizontally by a black GUTTER — the frame-line a real
/// negative has between pictures (they are not edge-to-edge) — and its frame number rides the photo's
/// TOP-RIGHT corner. No corner radius — the plate butts flush against its neighbours so the three plates
/// in `LightTableView` read as ONE strip: the perforations run continuous across the flush boundaries,
/// and only the IMAGES are separated, by the black gutters meeting between butted plates.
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
    /// The text of the single corner chip. As of wave-lt-count this carries the plain `index / total`
    /// numbering (the old non-unique `3B · NN` film code was removed). Pass "" to draw no chip.
    let frameNumber: String
    /// DEPRECATED / unrendered (wave-lt-count): the old design plumbed a second `index / total` here but
    /// nothing ever drew it — the one visible chip is `frameNumber`. Kept on the API so existing call sites
    /// and harnesses compile unchanged; callers now pass "".
    let positionLabel: String
    /// Media-type shutter glyph beside the counter (X28). Same `ShutterModeIcon` / `CaptureMode` family as
    /// the camera shutter and Capture L2 miniatures. Defaults to `.photo` so harnesses stay unchanged.
    var captureMode: CaptureMode = .photo
    var trimHidden: Bool = false
    /// Where the frame-number chip rides on the picture. Defaults to TOP-TRAILING — the strip's external look,
    /// which is Carl-passed and must not move. The full-screen loupe ALSO rides TOP-TRAILING (issue #153 item 25
    /// — "the photo number is top right in the strip mode"; the loupe must match), differing only by a positive
    /// `chipTopInset` that drops the chip below the loupe's persistent top-right exit disc (issue #153, rig S1).
    var chipAlignment: Alignment = .topTrailing
    /// Extra inset between the chip and the picture's top edge, ON TOP OF the chip's own 6pt margin. 0 in the
    /// strip (no change). The loupe passes a positive value so the top-trailing chip drops below the loupe's 46pt
    /// top chrome row, clearing the persistent exit disc it would otherwise sit directly under.
    var chipTopInset: CGFloat = 0
    @ViewBuilder var content: () -> Content

    /// Height of each black rebate band (top + bottom) — `NegativeTrimGeometry.rebate`, the single source.
    private let rebate: CGFloat = NegativeTrimGeometry.rebate
    /// One sprocket hole — `NegativeTrimGeometry.holeSize`, the single source.
    private let holeSize = NegativeTrimGeometry.holeSize
    /// Centre-to-centre spacing of the perforations. Chosen so a whole number of holes tiles the plate
    /// width edge-to-edge and — crucially — so the pitch is identical on every plate, letting the rows line
    /// up seamlessly across the flush plate boundaries (one continuous run of holes across the whole strip).
    /// Private to this view (not in `NegativeTrimGeometry`): nothing outside the render depends on it.
    private let holePitch: CGFloat = 22
    /// The horizontal image inset (the black GUTTER) — `NegativeTrimGeometry.gutter`, the single source.
    private let gutter: CGFloat = NegativeTrimGeometry.gutter

    var body: some View {
        if trimHidden {
            // Inspect mode: full-bleed photo, no film trim. Keep the slight rounding from the old design so
            // the zoomed plate still reads as a card rather than a hard rectangle. The media+counter chip still
            // rides the picture (X28 / item 25) — same top-trailing seat as the strip, with loupe `chipTopInset`.
            content()
                .overlay(alignment: chipAlignment) { if !frameNumber.isEmpty { numberChip } }
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                // The black film behind the image band — it shows through the horizontal GUTTERS as the
                // frame-line between butted frames. Opaque, but confined BETWEEN the rebates, so it is never
                // behind a transparent perforation hole (which would then reveal black, not the backdrop).
                Color(white: 0.04)
                    .padding(.vertical, rebate)
                // The negative image: inset vertically (between the rebates) AND horizontally (the gutter =
                // the black frame-line between pictures). Its frame number rides the photo's TOP-RIGHT corner.
                content()
                    // The single number chip. `frameNumber` now carries the plain `index / total` label
                    // (wave-lt-count repurposed it; the non-unique `3B · NN` film code is gone and
                    // `positionLabel` is no longer rendered). Suppressed when empty so a blank string draws
                    // no chip at all.
                    .overlay(alignment: chipAlignment) { if !frameNumber.isEmpty { numberChip } }
                    .padding(.vertical, rebate)
                    .padding(.horizontal, gutter)
                // The two black rebate bands with their punched-through perforations.
                // VISUAL ONLY — must not steal hits from the picture content underneath. The filmstrip
                // brush (#676 / build 1570) mounts inside `content()`; without this, the rebate VStack
                // (drawn later in the ZStack, full-plate) ate every drag and the brush never painted.
                VStack(spacing: 0) {
                    rebateBand()
                    Spacer(minLength: 0)
                    rebateBand()
                }
                .allowsHitTesting(false)
            }
            // No corner radius and no clip: the plate is a flush rectangle that butts against its neighbours
            // so the strip reads continuous. Only the inset image (with its gutters) sits between the rebates.
        }
    }

    /// Media-type shutter + frame counter on the photo's top corner — TOP-RIGHT in BOTH the strip and the loupe
    /// (Carl: off the film top, onto the picture; item 25 keeps the loupe matching the strip), the loupe merely
    /// dropping it below the exit disc via `chipTopInset` (see `chipAlignment`). Shutter glyph matches camera UI
    /// (`ShutterModeIcon`); counter is small light monospaced text. Dark translucent chip so both stay legible
    /// over any photo. UI-only — never written to the encrypted pocket.
    private var numberChip: some View {
        HStack(spacing: 5) {
            // Idle video shutter (red square, not recording disc) — Light Table never shows a live recording.
            ShutterModeIcon(mode: captureMode, size: 14, isRecording: false)
                .accessibilityHidden(true)
            Text(frameNumber)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .accessibilityHidden(true)
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        // 6pt margin off the picture corner everywhere; the loupe adds `chipTopInset` to the TOP so the
        // top-trailing chip drops clear of the loupe's exit disc (the strip passes 0, so it is unchanged).
        .padding(.top, 6 + chipTopInset)
        .padding([.leading, .trailing, .bottom], 6)
        // Label only — never steal hits from the picture (filmstrip brush / face taps).
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            CaptureMode.lightTableChipAccessibilityLabel(mode: captureMode, frameNumber: frameNumber)
        )
        // DEVICE-TRUTH DUMP (issue #153 item 25). Report the chip's resolved on-screen frame up to the loupe
        // when the diagnostic is enabled, so the dump records where the chip actually seated. No-op in normal
        // builds (gated inside `reportLoupeChromeFrame`); only meaningful in the loupe, where the chip rides
        // the named loupe coordinate space — in the strip it reports into a space nobody collects, harmlessly.
        .modifier(LoupeChipFrameReporter())
    }

    /// A single black rebate band: a continuous, full-width row of TRANSPARENT sprocket holes punched out
    /// of the black.
    ///
    /// The holes are drawn with `Canvas` (one transparent path per hole) so the perforation pitch is exact
    /// and width-independent — every plate uses the same `holePitch`, so the rows align across butted plate
    /// edges. The `.blendMode(.destinationOut)` + `.compositingGroup()` is what makes the holes real
    /// transparency (see the type comment): the group is the black bar, the canvas erases the holes from it.
    private func rebateBand() -> some View {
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
            .frame(height: rebate)
    }
}

/// Reports the frame-number chip's resolved on-screen frame up to the loupe's diagnostic dump (issue #153 item
/// 25). DEBUG-only and launch-arg gated inside `reportLoupeChromeFrame`; a plain identity modifier in release, so
/// `NegativeTrimFrame` carries zero overhead and no new dependency in shipping builds.
private struct LoupeChipFrameReporter: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        content.reportLoupeChromeFrame(.chip, in: LoupeDiagnostic.loupeSpace)
        #else
        content
        #endif
    }
}
