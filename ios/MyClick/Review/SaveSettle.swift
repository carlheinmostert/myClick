// MyClick/Review/SaveSettle.swift
import SwiftUI

/// The SAVE exit in the sorting-table model (issue #38): a frame draws ON around the photo (the "I'm
/// keeping this" tell), then the framed photo slides DOWN rigidly to the bottom dock (the filing cabinet
/// lip) and FOLDS off the bottom edge — a 3D rotation around the bottom edge — filing into the cabinet.
///
/// Three phases, ported from the prototype:
///   1. **Frame-on** (a fast lead-in): a light border draws on around the photo. This is NEW — in the
///      prototype the frame was always-on; here it must APPEAR on save (it is ABSENT on discard / at
///      rest). The frame is the entire keep-vs-destroy tell. No colour-coding — neutral white.
///   2. **Rigid slide** (~`slideFraction` of the remaining time): the framed photo translates straight
///      down to the bottom lip at exact size — NO scale, NO distortion — like sliding paper on a table.
///   3. **Fold** (the rest): the framed photo rotates around its BOTTOM edge (rotation3DEffect, axis x,
///      anchor .bottom, with perspective; ~`foldAngle`), tipping over the lip into the cabinet. The
///      frame stays visible through the fold.
///
/// The photo NEVER pixelates and never resizes during travel — sharpness + rigidity are the point (the
/// opposite verb to discard's shred). There is NO Core Image / heavy render here; it draws the
/// already-rendered obscured `image` directly, so the beat is pure SwiftUI transform animation.
struct SaveSettle: View {
    let image: CGImage
    /// The size the photo occupied in the review card. The beat renders at this size so it slides and
    /// folds away from exactly where the photo was.
    let displaySize: CGSize
    /// The card's drag translation at the moment of the save commit. The photo starts here so the swap
    /// from the live (dragged) card to this beat is seamless. `.zero` on a button tap.
    let initialOffset: CGSize
    /// The y, in full-screen (ignoresSafeArea) coordinates, of the bottom dock's INNER (top) edge — the
    /// filing lip the photo's bottom edge slides down to meet and folds over. Resolved from the save
    /// dock's anchor in ReviewView.
    let dockTopY: CGFloat
    /// How long the whole beat runs. The completion fires after exactly this duration so the queue
    /// mutates in step with the other actions.
    var duration: Double = ReviewActionTiming.total
    /// Fired the instant the rigid slide lands at the lip and the fold begins, so the dock can deepen its
    /// cast shadow (armed) as the photo folds over the edge.
    var onArmed: () -> Void = {}
    let onComplete: () -> Void

    /// Fraction of the whole beat the frame-on lead-in owns. A quick draw-on so the keep tell registers
    /// before the slide. Prototype save = 600ms; the slide owns ~42% and the fold ~58% of the
    /// slide+fold span, with a short frame-on lead-in carved off the front.
    static let frameFraction: Double = 0.18
    /// Of the time AFTER the frame-on, the share the rigid slide owns; the fold owns the rest. Prototype
    /// variant A: ~42% slide, ~58% fold.
    static let slideFraction: Double = 0.42
    /// The fold angle: a rotation around the bottom edge, tipping the document into the cabinet
    /// (prototype: -100 degrees).
    static let foldAngle: Double = -100
    /// The light keep-frame border width at full draw-on. Neutral white, no colour-coding.
    static let frameWidth: CGFloat = 6
    /// The keep-frame corner radius.
    static let frameCorner: CGFloat = 6
    /// Perspective for the fold so the tip-over reads as 3D depth, not a flat squash.
    static let foldPerspective: CGFloat = 0.55

    @State private var frame: CGFloat = 0   // 0 -> 1: the keep-frame draws on
    @State private var slide: CGFloat = 0   // 0 -> 1: the rigid slide down to the lip
    @State private var fold: CGFloat = 0    // 0 -> 1: the 3D fold over the bottom edge

    var body: some View {
        GeometryReader { geo in
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
            let photoW = displaySize.width
            let photoH = min(displaySize.height, photoW / aspect)
            // The photo's resting bottom-edge y on screen, plus the release offset.
            let photoBottomAtRest = restCenter.y + initialOffset.height + photoH / 2
            // Rigid slide distance: carry the photo's BOTTOM edge down to the dock's inner (top) edge.
            let lipY = dockTopY > 0 ? dockTopY : (geo.size.height - 80)
            let slideDistance = max(0, lipY - photoBottomAtRest)

            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
                .frame(width: displaySize.width, height: displaySize.height)
                // PHASE 1 — the keep-frame draws on. A light neutral-white border (the keep tell),
                // absent at rest / on discard. Clipped corners round in with it.
                .clipShape(RoundedRectangle(cornerRadius: Self.frameCorner * frame, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.frameCorner * frame, style: .continuous)
                        .stroke(.white.opacity(0.95), lineWidth: Self.frameWidth * frame)
                )
                .shadow(color: .black.opacity(0.30 * frame), radius: 10 * frame, y: 4 * frame)
                .frame(width: displaySize.width, height: displaySize.height)
                // PHASE 3 — fold over the bottom edge. Rotation around the south edge, anchored .bottom,
                // with perspective so it tips into the cabinet rather than flattening. The frame stays
                // visible through the fold.
                .rotation3DEffect(.degrees(Self.foldAngle * Double(fold)),
                                  axis: (x: 1, y: 0, z: 0),
                                  anchor: .bottom,
                                  perspective: Self.foldPerspective)
                // PHASE 2 — rigid slide down to the lip. Pure translation, no scale.
                .offset(x: initialOffset.width,
                        y: initialOffset.height + slideDistance * slide)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            let frameTime = duration * Self.frameFraction
            let rest = duration - frameTime
            let slideTime = rest * Self.slideFraction
            let foldTime = rest - slideTime

            // PHASE 1 — draw the keep-frame on.
            withAnimation(.easeOut(duration: frameTime)) { frame = 1 }
            // PHASE 2 — rigid slide down to the lip.
            DispatchQueue.main.asyncAfter(deadline: .now() + frameTime) {
                withAnimation(.easeIn(duration: slideTime)) { slide = 1 }
            }
            // PHASE 3 — at the lip, arm the dock and fold over the edge into the cabinet.
            DispatchQueue.main.asyncAfter(deadline: .now() + frameTime + slideTime) {
                onArmed()
                withAnimation(.easeIn(duration: foldTime)) { fold = 1 }
            }
            // Notify the caller once the whole beat lands (same total `duration`).
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { onComplete() }
        }
        .allowsHitTesting(false)
    }
}
