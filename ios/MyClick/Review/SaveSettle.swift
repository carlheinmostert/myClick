// MyClick/Review/SaveSettle.swift
import SwiftUI

/// Which SAVE commit beat plays in Fancy mode (build 60). Runtime-tunable via the debug panel,
/// backed by `@AppStorage("reviewSaveBeat")`. Both beats are the deliberate OPPOSITE of the discard:
/// the photo stays SHARP (pointedly NOT pixelated — pixelation is the obscure/discard verb), shrinks
/// to a READABLE card, plays a clearly-legible treatment at that size, and only then tucks cleanly
/// into the folder glyph. They differ in the treatment that plays at the readable size:
/// - `.settle` (DEFAULT) — "consolidate / keep clear": the sharp photo rounds into a clean, BORDERLESS
///                          solid photo-card (clear corner rounding + a soft shadow, NO frame). The read
///                          is "filed, kept, clear". (Build 61: the settle-bounce was removed — discard
///                          has no bounce, and save is now its exact mirror.)
/// - `.frame`  — "matting a keeper": the sharp photo gets a clearly-visible MAT/FRAME drawn around it
///               (a legible white mat border, NOT a hairline). The read is "matted".
enum ReviewSaveBeat: String, CaseIterable, Identifiable {
    case settle, frame
    var id: String { rawValue }
    var label: String { self == .settle ? "Settle" : "Frame" }
}

/// The SAVE exit beat (build 60). The save mirror of `DiscardShatter`, redesigned into TWO legible
/// phases so the Settle/Frame treatment actually reads (build 59 buried it inside a 15% fast-moving
/// card flying into the folder over the whole duration, so the two beats looked identical — Carl
/// correctly reported "no difference"). The discard already has this two-phase legibility (drag-end
/// pixels visibly coarsen, THEN the pour). Save now matches:
///
/// It continues SEAMLESSLY from the live card the user just released. The live review card already
/// shrinks progressively as it is dragged DOWN (`saveDragShrink`), so by release the photo is sitting
/// at some drag offset (`initialOffset`) and drag-end scale (`initialScale`) already partly pulled in.
/// SaveSettle is handed the SAME obscured image at that SAME offset and scale, so the swap from the
/// live card to this view is invisible — no jump in position or size.
///
/// **Phase 1 — the treatment (owns ~72% of the duration).** The sharp photo shrinks only from
/// `initialScale` to a clearly-READABLE card size (`Self.readableScale`, ~half size — visible, NOT a
/// dot) and STAYS PUT at the drag offset (no flight yet). The treatment CONTINUES from whatever the
/// live down-drag already drew (`initialTreatment`) up to full, so there is no "slap" on release — it
/// finishes the on-screen treatment. At the readable size the distinguishing beat reads clearly:
///   - Settle: corners round into a clean borderless photo-card with a soft shadow.
///   - Frame:  a clearly-visible white mat draws around the sharp photo (legible width).
/// A viewer can instantly tell the two apart at this size. (Build 61: no settle-bounce — discard has
/// none, and save is its mirror.)
///
/// **Phase 2 — the file (fast tail, ~28%).** The small readable card flies from the drag offset into
/// the folder glyph's real on-screen centre (`folderCenter`), shrinking the rest of the way to the
/// small filed size and fading as it lands. This phase is IDENTICAL for both beats — it's just the
/// "filed" punctuation.
///
/// The photo NEVER pixelates — sharpness is the whole point (it is the opposite verb to discard's
/// dissolve).
///
/// CRITICAL: there is NO Core Image / heavy render here — it draws the already-rendered obscured
/// `image` directly, so the whole beat is pure SwiftUI transform animation off the hot path (mirrors
/// DiscardShatter, which pre-renders its pixel levels in ReviewView).
struct SaveSettle: View {
    let image: CGImage
    /// The size the photo occupied in the review card. The beat renders at this size so it shrinks
    /// and files away from exactly where the photo was.
    let displaySize: CGSize
    /// The folder glyph's on-screen centre in full-screen (ignoresSafeArea) coordinates. In phase 2
    /// the readable card flies here and is filed into it, so the landing coincides with the real Save
    /// control. Falls back to a downward slide if it hasn't resolved yet (mirrors DiscardShatter).
    let folderCenter: CGPoint
    /// The card's drag translation at the moment of the save commit. The photo starts here so the
    /// swap from the live (dragged, pre-shrunk) card to this beat is seamless. `.zero` on a button tap.
    let initialOffset: CGSize
    /// The card's SCALE at the moment of the save commit. On a TAP this is 1 (the card was at full
    /// size); on a DRAG it is the drag-end scale the live card had already shrunk to (`saveDragShrink`,
    /// ~0.55 at a full drag). Phase 1 CONTINUES the shrink from here down to `readableScale`, so the
    /// hand-off has no scale jump. Defaults to 1 (tap behaviour).
    var initialScale: CGFloat = 1
    /// How long the whole beat runs. ReviewView passes the runtime `exitDuration` so Save completes in
    /// the same time as Discard, Skip, and Undo. The completion fires after exactly this duration so
    /// the queue mutates in step.
    var duration: Double = ReviewActionTiming.defaultTotal
    /// Which treatment plays at the readable size (Settle = borderless card; Frame = mat).
    var beat: ReviewSaveBeat = .settle
    /// 0...1 treatment progress the live DOWN-drag already built on-screen before release (build 61).
    /// The live save pre-treatment overlay in ReviewView draws the SAME beat treatment (corner-round +
    /// shadow for Settle, mat for Frame) proportional to the drag distance, so by release it is already
    /// partly drawn. SaveSettle CONTINUES phase 1 from this seed up to 1 rather than restarting at 0 —
    /// so there is no "slap on the frame" moment; the treatment that's already on-screen simply finishes.
    /// On a button TAP this is 0 (no drag) and phase 1 plays its full span from scratch.
    var initialTreatment: CGFloat = 0
    let onComplete: () -> Void

    /// Fraction of the total duration the TREATMENT phase (phase 1) owns. The treatment is the point,
    /// so it gets the bulk of the time at the readable size; the file tuck is a fast tail. Device-tunable.
    static let treatmentFraction: Double = 0.72

    /// The READABLE card scale phase 1 settles at — roughly half size, clearly visible (NOT a dot).
    /// Both the tap path (starts at scale 1) and the drag path (starts at the pre-shrunk
    /// `initialScale`, ~0.55) end phase 1 here, so the treatment always plays at the same readable size.
    static let readableScale: CGFloat = 0.52

    /// The small filed-card scale phase 2 tucks the readable card down to as it lands in the folder.
    /// Small, but still a little card (not a dissolved nothing — that's the discard verb). Device-tunable.
    static let filedScale: CGFloat = 0.16

    /// 0 -> 1 progress of PHASE 1 (the treatment): drives the shrink to the readable size + the
    /// corner-rounding / mat-draw of the chosen beat. Stays centred at the drag offset (no flight).
    /// Seeded at `initialTreatment` (what the live drag already drew) so the treatment CONTINUES rather
    /// than restarting from 0.
    @State private var treatment: CGFloat = 0
    /// 0 -> 1 progress of PHASE 2 (the file tuck): drives the flight to the folder + the rest of the
    /// shrink to the filed size + the fade. Only animates after phase 1 completes.
    @State private var filed: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            // The flight vector (phase 2 only): from the card's resting centre PLUS the release offset
            // (where the user let go, where phase 1 sat) to the folder glyph's real on-screen centre.
            // The group rests centred, so the resting centre is geo.size/2; the start point is that
            // centre + initialOffset. Falls back to a downward constant if the folder centre hasn't
            // resolved yet (Save sits at the bottom — swipe down = save).
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let startPoint = CGPoint(x: restCenter.x + initialOffset.width,
                                     y: restCenter.y + initialOffset.height)
            let endPoint = (folderCenter.x > 0 || folderCenter.y > 0)
                ? folderCenter
                : CGPoint(x: restCenter.x, y: min(geo.size.height, restCenter.y + geo.size.height / 2 - 120))
            let flyDX = endPoint.x - startPoint.x
            let flyDY = endPoint.y - startPoint.y

            // PHASE 1 scale: continue the shrink from initialScale down to the readable size.
            // PHASE 2 scale: continue from the readable size down to the small filed size.
            let phase1Scale = initialScale + (Self.readableScale - initialScale) * treatment
            let scale = phase1Scale + (Self.filedScale - phase1Scale) * filed

            // Corner radius grows with the TREATMENT (phase 1) so the photo rounds into a readable card
            // at the readable size — clearly visible rounding, not a hint. Holds through the tuck.
            // `readableCornerRadius` equals `Self.liveCornerRadius`, so at the seeded `initialTreatment`
            // this matches exactly what the live drag drew (no jump on the hand-off).
            let cornerRadius = readableCornerRadius * treatment

            ZStack {
                // The SHARP photo — never pixelated. Clipped to a rounded rect that rounds into a
                // readable photo-card during phase 1.
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(width: displaySize.width, height: displaySize.height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        // Frame beat: a clearly-VISIBLE white mat draws around the photo as the
                        // treatment advances (legible width, not a hairline) — the "matting a keeper"
                        // read. Settle beat: NO border at all (a clean borderless card). Neutral white,
                        // no colour-coding.
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(.white.opacity(beat == .frame ? 0.98 : 0),
                                    lineWidth: beat == .frame ? matWidth * treatment : 0)
                    )
                    // Settle beat: a soft shadow fades in with the treatment so the borderless card
                    // reads as a solid kept card. Frame beat carries its read via the mat, so it gets a
                    // lighter shadow.
                    .shadow(color: .black.opacity((beat == .settle ? 0.4 : 0.22) * treatment),
                            radius: (beat == .settle ? 14 : 8) * treatment,
                            y: (beat == .settle ? 6 : 3) * treatment)
            }
            .frame(width: displaySize.width, height: displaySize.height)
            // Transforms. Phase 1: shrink to readable, stay at the drag offset (flyD * filed == 0).
            // Phase 2: continue shrink to filed AND fly onto the folder (filed ramps 0 -> 1).
            // Build 61: no settle-bounce — discard has none, and save is its mirror.
            .scaleEffect(scale)
            .offset(x: initialOffset.width + flyDX * filed,
                    y: initialOffset.height + flyDY * filed)
            // The photo stays fully visible through the treatment and only fades during the file tuck
            // (it does NOT dissolve — that's the discard verb).
            .opacity(1 - filed * 0.85)
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // centre the card-sized group
        }
        .onAppear {
            let treatmentTime = duration * Self.treatmentFraction
            let fileTime = duration - treatmentTime

            // CONTINUE the treatment from what the live drag already drew (build 61): seed `treatment`
            // at the drag-end progress WITHOUT animation, so the corner-round / mat that's already
            // on-screen doesn't pop back to 0 and "slap" in again. On a button TAP this is 0.
            var seed = Transaction(); seed.disablesAnimations = true
            withTransaction(seed) { treatment = max(0, min(1, initialTreatment)) }

            // PHASE 1 — the treatment. Shrink to the readable size while the beat's distinguishing
            // flourish FINISHES drawing (corner-rounding for both; the mat draws for Frame). Held at the
            // drag offset (no flight) so the treatment is legible at the readable size. No bounce —
            // discard has none, save is its mirror (build 61).
            withAnimation(.easeOut(duration: treatmentTime)) { treatment = 1 }

            // PHASE 2 — the file tuck. After the treatment lands, fly the small readable card into the
            // folder, shrinking the rest of the way and fading as it lands. Same for both beats.
            DispatchQueue.main.asyncAfter(deadline: .now() + treatmentTime) {
                withAnimation(.easeIn(duration: fileTime)) { filed = 1 }
            }

            // Notify the caller once the whole beat lands (same total `duration` so the queue mutates
            // in step with the other actions).
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { onComplete() }
        }
        .allowsHitTesting(false)
    }

    /// The corner radius the readable card rounds to at FULL treatment. Clearly visible rounding —
    /// reads as a card, not a hint. Equals `Self.liveCornerRadius` so the live down-drag overlay and
    /// this beat share one endpoint and hand off with no jump. Device-tunable.
    private var readableCornerRadius: CGFloat { Self.liveCornerRadius }

    /// The mat thickness for the Frame beat at FULL treatment. A clearly-LEGIBLE mat (not a hairline)
    /// so Frame is obviously distinct from Settle's borderless card. Equals `Self.liveMatWidth` so the
    /// live down-drag overlay and this beat share one endpoint. Device-tunable.
    private var matWidth: CGFloat { Self.liveMatWidth }

    /// The full-treatment corner radius, shared with the LIVE save pre-treatment overlay in ReviewView
    /// (build 61) so what the drag draws and what the beat finishes are the same scale of rounding —
    /// the live overlay shows `liveCornerRadius * saveDragProgress`, and SaveSettle continues that same
    /// curve up to full. One source of truth for both surfaces.
    static let liveCornerRadius: CGFloat = 22
    /// The full-treatment Frame mat width, shared with the LIVE save pre-treatment overlay in ReviewView
    /// (build 61): the live overlay draws `liveMatWidth * saveDragProgress` so the mat builds in with the
    /// drag, and SaveSettle continues to this full width. One source of truth for both surfaces.
    static let liveMatWidth: CGFloat = 14
}
