// MyClick/Review/SaveSettle.swift
import SwiftUI

/// The SAVE effect in the sorting-table model (issue #38), reworked for build-68 to GLAZE instead of
/// fold. There is NO keep-frame and NO 3D fold any more. As the finger drags DOWN toward the bottom dock
/// (the filing cabinet), a progressive frosted "glaze" sweeps over the WHOLE photo — the same face-obscure
/// treatment applied to the entire image, reading as "sealed / safe / saved" — and the rigid sheet slides
/// straight down 1:1 with the finger. On release past the commit threshold the glaze holds full and the
/// photo slides FULLY off the bottom of the screen; below threshold it reverses back to a bare, un-glazed
/// photo. The photo never resizes or pixelates from a transform — sharpness + rigidity is the point; the
/// only "blur" is the glaze filter.
///
/// Two continuous drivers, BOTH supplied by ReviewView (no internal `.onAppear` timer any more):
///   - `engage` (0...1): the live DRAG ENGAGEMENT (`clamp(|dy| / commitThreshold, 0...1)`). Ramps the
///     glaze in under the finger. Reverses to 0 if the finger lets go below threshold.
///   - `commit` (0...1): the COMMIT completion. Stays 0 during the drag; on release PAST threshold
///     ReviewView animates it 0 -> 1, which holds the glaze full and slides the photo fully off the
///     bottom of the screen. (On a button tap, ReviewView animates BOTH 0 -> 1.)
///   - `dragOffset` (points, vertical): the live finger translation, so the photo tracks the finger 1:1
///     like sliding paper. VERTICAL ONLY — there is no horizontal drift on a save.
///
/// The glaze is keyed to the ACTUAL drag DISTANCE (`dragOffset.height / frostDistance`, where
/// `frostDistance` is 3x ReviewView's 90pt commit threshold) rather than to `engage` (which saturates at
/// that 90pt threshold, so the frost used to hit full within a short pull). It builds gradually over a
/// long pull and is SEALED to full by `commit` on release. This matches the web prototype's SAVE: a
/// `blur(13px) brightness(1.06) saturate(.92)` filter on the photo plus a ~135deg frosted sheen (cool
/// blue-white, screen blend) fading in over the image. The SLIDE timing is driven by the raw drivers and
/// is unaffected by the frost keying.
struct SaveSettle: View {
    let image: CGImage
    /// The size the photo occupied in the review card.
    let displaySize: CGSize
    /// The live finger translation (vertical only). The photo rides this 1:1.
    let dragOffset: CGSize
    /// Live drag engagement, 0...1 — ramps the glaze in under the finger.
    let engage: CGFloat
    /// Commit completion, 0...1 — holds the glaze full and slides the photo off the bottom. 0 until
    /// release past threshold (or a button tap), then animated to 1 by ReviewView.
    let commit: CGFloat
    /// The y, in full-screen (ignoresSafeArea) coordinates, of the bottom dock's INNER (top) edge — the
    /// filing lip. Retained in the public init for the call site; the committed slide now carries the
    /// photo PAST this lip and fully off the bottom of the screen.
    let dockTopY: CGFloat

    /// The frosted glaze radius at full glaze, matching the prototype's `blur(13px)`.
    static let glazeBlur: CGFloat = 13
    /// The additive brightness lift at full glaze (SwiftUI brightness is additive; ~the 1.06 multiply).
    static let glazeBrightness: Double = 0.06
    /// The desaturation amount at full glaze (1 -> 0.92, matching `saturate(.92)`).
    static let glazeDesaturate: Double = 0.08
    /// The drag distance (points) over which the frost builds to full by pulling alone — 3x ReviewView's
    /// 90pt commit threshold, so the frost is spread over a much longer pull than the save trigger. A
    /// normal quick save only reaches a partial frost here and the `commit` driver seals it the rest of
    /// the way as the photo slides off the bottom; a deliberate long pull builds it fully by hand. Bump
    /// this to slow the frost further. Carl device feedback (build 68/69).
    static let frostDistance: CGFloat = 270

    var body: some View {
        GeometryReader { geo in
            let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
            let photoW = displaySize.width
            let photoH = min(displaySize.height, photoW / aspect)
            // Frost keyed to ACTUAL drag distance, not `engage` (which saturates at ReviewView's 90pt
            // commit threshold ~1.6cm, so the frost was hitting full within a short pull). It builds over
            // `frostDistance` (3x that threshold); a normal quick save reaches only a partial frost by the
            // commit point and the `commit` driver SEALS it to full as the photo files off the bottom. A
            // save drag is downward, so dragOffset.height is positive. Carl device feedback (build 68/69).
            let dragFrost = max(0, min(1, dragOffset.height / Self.frostDistance))
            let frost = max(dragFrost, commit)
            // The committed slide carries the photo FULLY off the bottom of the screen — from its rest
            // centre, past the bottom edge by its own half-height plus a margin (the prototype adds ~320pt
            // beyond the lip). Travel from rest centre to fully-exited = (screen height / 2 + photoH / 2)
            // plus the margin; applied on the commit driver (the live drag already moved it partway).
            let exitTravel = geo.size.height / 2 + photoH / 2 + 320

            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
                .frame(width: displaySize.width, height: displaySize.height)
                // The glaze filter — the face-obscure treatment applied to the WHOLE image
                // (blur(13px) brightness(1.06) saturate(.92)), ramped by the glaze driver.
                .blur(radius: Self.glazeBlur * frost)
                .brightness(Self.glazeBrightness * Double(frost))
                .saturation(1 - Self.glazeDesaturate * Double(frost))
                // The frosted sheen — a ~135deg cool blue-white sweep, screen-blended, fading in with the
                // glaze. Matches the prototype `.glaze` rule.
                .overlay(glazeSheen(glaze: frost))
                .frame(width: displaySize.width, height: displaySize.height)
                // The photo rides the live finger translation (vertical only), plus the committed slide
                // that carries it fully off the bottom of the screen. No resize, no fold, no horizontal
                // drift — a rigid sheet sliding straight down.
                .offset(x: 0,
                        y: dragOffset.height + exitTravel * Double(commit))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }

    /// The frosted "sealed / safe / saved" sheen, clipped to the photo. A ~135deg (topLeading ->
    /// bottomTrailing) cool blue-white linear sweep plus a soft inner glow + 1pt inner stroke, screen
    /// blended, the whole thing faded in by `glaze`. Matches the prototype `.glaze` CSS.
    @ViewBuilder
    private func glazeSheen(glaze: CGFloat) -> some View {
        let cool = Color(red: 0.83, green: 0.886, blue: 0.94)   // rgba(212,226,240) — the cool blue-white
        Rectangle()
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.32), location: 0.0),
                        .init(color: cool.opacity(0.42), location: 0.55),
                        .init(color: Color.white.opacity(0.30), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            // Inner glow approximating `inset 0 0 48px rgba(255,255,255,.30)` + the 1pt inner edge
            // `inset 0 0 0 1px rgba(255,255,255,.22)`: a soft white-blur fill plus a thin white stroke.
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .stroke(Color.white.opacity(0.30), lineWidth: 6)
                    .blur(radius: 10)
                    .mask(RoundedRectangle(cornerRadius: 2, style: .continuous))
            )
            .blendMode(.screen)
            .opacity(Double(glaze))
            .allowsHitTesting(false)
    }
}
