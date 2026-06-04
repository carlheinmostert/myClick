// MyClick/Review/SaveSettle.swift
import SwiftUI

/// Which SAVE commit beat plays in Fancy mode (build 59). Runtime-tunable via the debug panel,
/// backed by `@AppStorage("reviewSaveBeat")`. Both beats are the deliberate OPPOSITE of the discard:
/// the photo stays SHARP (pointedly NOT pixelated — pixelation is the obscure/discard verb), shrinks
/// small, and is filed cleanly into the folder glyph. They differ only in the commit flourish.
/// - `.settle` (DEFAULT) — "consolidate / keep clear": the sharp photo's corners round into a small
///                          solid photo-card (hairline border + subtle shadow) and it drops/flies into
///                          the folder with a small settle-bounce on landing. The read is "filed, kept,
///                          clear" — the opposite of discard's dissolve-and-scatter.
/// - `.frame`  — "matting a keeper": same sharp drag-shrink, but on commit a thin mat/frame draws
///               around the shrunk photo, then it tucks into the folder.
enum ReviewSaveBeat: String, CaseIterable, Identifiable {
    case settle, frame
    var id: String { rawValue }
    var label: String { self == .settle ? "Settle" : "Frame" }
}

/// The SAVE exit beat (build 59). The save mirror of `DiscardShatter`: it continues SEAMLESSLY from
/// the live card the user just released. The live review card now shrinks progressively as it is
/// dragged DOWN (`saveDragShrink`, the mirror of the discard's drag-shrink), so by release the photo
/// is sitting at some drag offset already partly pulled in. SaveSettle is handed the SAME obscured
/// image at the SAME drag offset (`initialOffset`) and the SAME drag-end scale (`initialScale`), so
/// the swap from live card to this view is invisible — no jump in position or size.
///
/// It then plays a single beat over `duration`: the SHARP photo flies from `initialOffset` to the
/// folder glyph's real on-screen centre (`folderCenter`), continuing the shrink down to a small
/// filed-card size, its corners rounding into a solid photo-card. On a small settle-bounce it lands
/// in the folder. The photo NEVER pixelates — sharpness is the whole point (it is the opposite verb to
/// discard's dissolve). The `beat` picks the commit flourish (Settle vs Frame).
///
/// CRITICAL: there is NO Core Image / heavy render here — it draws the already-rendered obscured
/// `image` directly, so the whole beat is pure SwiftUI transform animation off the hot path (mirrors
/// DiscardShatter, which pre-renders its pixel levels in ReviewView).
struct SaveSettle: View {
    let image: CGImage
    /// The size the photo occupied in the review card. The beat renders at this size so it flies away
    /// from exactly where the photo was.
    let displaySize: CGSize
    /// The folder glyph's on-screen centre in full-screen (ignoresSafeArea) coordinates. The photo
    /// flies here and is filed into it, so the landing coincides with the real Save control. Falls
    /// back to a downward slide if it hasn't resolved yet (mirrors DiscardShatter's fallback).
    let folderCenter: CGPoint
    /// The card's drag translation at the moment of the save commit. The photo starts here so the
    /// swap from the live (dragged, pre-shrunk) card to this beat is seamless. `.zero` on a button tap.
    let initialOffset: CGSize
    /// The card's SCALE at the moment of the save commit. On a TAP this is 1 (the card was at full
    /// size); on a DRAG it is the drag-end scale the live card had already shrunk to (`saveDragShrink`).
    /// The beat CONTINUES the shrink from here down to `finalScale`, so the hand-off has no scale jump
    /// and the total shrink reads the same on both paths. Defaults to 1 (tap behaviour).
    var initialScale: CGFloat = 1
    /// How long the beat runs. ReviewView passes the runtime `exitDuration` so Save completes in the
    /// same time as Discard, Skip, and Undo. The completion fires after exactly this duration so the
    /// queue mutates in step.
    var duration: Double = ReviewActionTiming.defaultTotal
    /// Which commit flourish to play (Settle = bounce-into-folder, Frame = mat-then-tuck).
    var beat: ReviewSaveBeat = .settle
    let onComplete: () -> Void

    /// How small the photo flies into the folder — the small filed-card size (the save analogue of the
    /// discard's deep in-bin scale). At 0.85 the photo ends at ~0.15 of full size: small, but still a
    /// readable little card, not a dissolved nothing. Device-tunable.
    static let shrinkDepth: CGFloat = 0.85
    /// The small filed-card scale the beat ALWAYS ends at, regardless of where it started. Both the tap
    /// path (starts at scale 1) and the drag path (starts at the pre-shrunk `initialScale`) end here, so
    /// the photo always files at the same small size.
    static var finalScale: CGFloat { 1 - shrinkDepth }

    /// 0 -> 1 progress of the flight into the folder (drives offset + shrink + corner-rounding + frame).
    @State private var progress: CGFloat = 0
    /// The settle-bounce on landing (Settle beat): nudged after the flight so the card gives a small
    /// acknowledging bounce as it lands in the folder. Spring-animated independently of `progress`.
    @State private var landed = false

    var body: some View {
        GeometryReader { geo in
            // The flight vector: from the card's resting centre PLUS the release offset (where the user
            // let go) to the folder glyph's real on-screen centre. The group rests centred, so the
            // resting centre is geo.size/2; the start point is that centre + initialOffset. Falls back
            // to a downward constant if the folder centre hasn't resolved yet (Save sits at the bottom —
            // swipe down = save).
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let startPoint = CGPoint(x: restCenter.x + initialOffset.width,
                                     y: restCenter.y + initialOffset.height)
            let endPoint = (folderCenter.x > 0 || folderCenter.y > 0)
                ? folderCenter
                : CGPoint(x: restCenter.x, y: min(geo.size.height, restCenter.y + geo.size.height / 2 - 120))
            let flyDX = endPoint.x - startPoint.x
            let flyDY = endPoint.y - startPoint.y

            // The corner radius grows with the flight so the photo rounds into a small solid card as it
            // files (both beats). Scaled by the live size so it reads as a fixed card radius, not a huge
            // sweep at full size.
            let liveScale = initialScale + (Self.finalScale - initialScale) * progress
            let cornerRadius = 18 * progress
            // The settle-bounce scale multiplier (Settle beat only): a small drop-in dip-and-settle as
            // it lands, layered on top of the flight scale via the `landed` spring. Before landing the
            // card flies in fractionally larger (1.12x); on landing it springs to 1.0, and the
            // under-damped spring gives the small acknowledging bounce. Frame beat has no bounce (1.0).
            let bounce: CGFloat = beat == .settle ? (landed ? 1.0 : 1.12) : 1.0

            ZStack {
                // The SHARP photo — never pixelated. Clipped to a rounded rect that rounds into a small
                // photo-card as it files, with a hairline border + subtle shadow so it reads as a solid
                // kept card (the opposite of the discard's dissolve).
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(width: displaySize.width, height: displaySize.height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        // Settle: a hairline border that fades in as it rounds into a card.
                        // Frame: a thicker MAT that draws around the shrunk photo on commit — the
                        // "matting a keeper" read. Both are neutral white (no colour-coding).
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(.white.opacity(beat == .frame ? 0.95 : 0.7),
                                    lineWidth: beat == .frame ? matWidth * progress : 1)
                    )
                    .shadow(color: .black.opacity(0.35 * progress), radius: 10 * progress, y: 4 * progress)
            }
            .frame(width: displaySize.width, height: displaySize.height)
            // Flight transforms. At progress 0 the group sits at initialOffset AND initialScale
            // (exactly matching the released card — no jump); at 1 it has flown onto the folder and
            // shrunk to the small filed-card size. The scale CONTINUES from `initialScale` down to
            // `finalScale`, layered with the settle-bounce.
            .scaleEffect(liveScale * bounce)
            .offset(x: initialOffset.width + flyDX * progress,
                    y: initialOffset.height + flyDY * progress)
            // The photo stays mostly visible through the flight and only just fades at the very end as
            // it tucks into the folder (it does NOT dissolve — that's the discard verb).
            .opacity(1 - progress * 0.15)
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // centre the card-sized group
        }
        .onAppear {
            switch beat {
            case .settle:
                // Settle: fly + shrink + round into the folder over the bulk of the duration, then a
                // small settle-bounce on landing. The bounce is a short spring layered after the flight.
                withAnimation(.easeIn(duration: duration)) { progress = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.78) {
                    withAnimation(.spring(response: max(0.12, duration * 0.35), dampingFraction: 0.45)) {
                        landed = true
                    }
                }
            case .frame:
                // Frame: the mat draws around the photo as it shrinks (the stroke width ramps with
                // `progress`), then it tucks into the folder over the same duration — no bounce.
                withAnimation(.easeInOut(duration: duration)) { progress = 1 }
            }
            // Notify the caller once the beat lands (same `duration` so the queue mutates in step with
            // the other actions). The settle-bounce tail overlaps this; the card-card is small by now.
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { onComplete() }
        }
        .allowsHitTesting(false)
    }

    /// The mat thickness for the Frame beat at full progress. A thin mat reads as "matting a keeper"
    /// without overwhelming the small filed card. Device-tunable.
    private var matWidth: CGFloat { 6 }
}
