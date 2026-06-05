// MyClick/Review/SaveSettle.swift
import SwiftUI

/// The SAVE effect in the sorting-table model (issue #38), reworked for build-65 feedback to be
/// DRAG-PROGRESSIVE rather than fire-on-commit. As the finger drags DOWN toward the bottom dock (the
/// filing cabinet), a keep-frame DRAWS ON around the photo (the "I'm keeping this" tell) AND the bottom
/// edge begins to TIP — the fold starts — continuously, the whole time the finger moves. On release past
/// the commit threshold the frame completes and the photo folds the rest of the way over the lip into the
/// cabinet, sliding straight down; below threshold it reverses back to a bare, un-folded photo.
///
/// Two continuous drivers, BOTH supplied by ReviewView (no internal `.onAppear` timer any more):
///   - `engage` (0...1): the live DRAG ENGAGEMENT (`clamp(|dy| / commitThreshold, 0...1)`). Drives the
///     keep-frame draw-on and the fold ONSET — a gentle tip that begins under the finger. Reverses to 0
///     if the finger lets go below threshold.
///   - `commit` (0...1): the COMMIT completion. Stays 0 during the drag; on release PAST threshold
///     ReviewView animates it 0 -> 1, which completes the fold over the lip and slides the framed photo
///     the rest of the way down to the cabinet. (On a button tap, ReviewView animates BOTH 0 -> 1.)
///   - `dragOffset` (points, vertical): the live finger translation, so the framed photo tracks the
///     finger 1:1 like sliding paper. VERTICAL ONLY — there is no horizontal drift on a save.
///
/// The photo NEVER pixelates and never resizes — sharpness + rigidity are the point (the opposite verb
/// to discard's shred). No Core Image / heavy render; it draws the already-rendered obscured `image`
/// directly, so the beat is pure SwiftUI transform animation.
struct SaveSettle: View {
    let image: CGImage
    /// The size the photo occupied in the review card.
    let displaySize: CGSize
    /// The live finger translation (vertical only). The framed photo rides this 1:1.
    let dragOffset: CGSize
    /// Live drag engagement, 0...1 — drives the frame draw-on + fold onset.
    let engage: CGFloat
    /// Commit completion, 0...1 — drives the final fold + slide to the lip. 0 until release past
    /// threshold (or a button tap), then animated to 1 by ReviewView.
    let commit: CGFloat
    /// The y, in full-screen (ignoresSafeArea) coordinates, of the bottom dock's INNER (top) edge — the
    /// filing lip the photo folds over.
    let dockTopY: CGFloat

    /// The fold angle at full commit: a rotation around the bottom edge, tipping into the cabinet.
    static let foldAngle: Double = -100
    /// The light keep-frame border width at full draw-on. Neutral white, no colour-coding.
    static let frameWidth: CGFloat = 6
    /// The keep-frame corner radius.
    static let frameCorner: CGFloat = 6
    /// Perspective for the fold so the tip-over reads as 3D depth, not a flat squash.
    static let foldPerspective: CGFloat = 0.55
    /// How far the fold tips during the DRAG (at engage == 1, finger at threshold): a gentle onset; the
    /// remaining fold lands on the commit ease-to-1.
    static let foldOnset: Double = 0.30

    var body: some View {
        GeometryReader { geo in
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
            let photoW = displaySize.width
            let photoH = min(displaySize.height, photoW / aspect)
            let lipY = dockTopY > 0 ? dockTopY : (geo.size.height - 80)
            let photoBottomAtRest = restCenter.y + dragOffset.height + photoH / 2
            // The slide still needed to carry the bottom edge down to the lip once committed; supplied by
            // the commit driver (the live drag already moved the photo partway under the finger).
            let remainingSlide = max(0, lipY - photoBottomAtRest)
            // The keep-frame strength: drawn on by the drag, held full through the commit.
            let frame = max(engage, commit)
            // The fold: a gentle onset under the finger (engage * foldOnset), then the remaining fold on
            // commit so it completes exactly at commit == 1.
            let fold = min(1, Double(engage) * Self.foldOnset + Double(commit) * (1 - Self.foldOnset))

            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
                .frame(width: displaySize.width, height: displaySize.height)
                // PHASE 1 — the keep-frame draws on (fades + scales in with engagement). Corners round
                // in with it. Absent at rest / on discard.
                .clipShape(RoundedRectangle(cornerRadius: Self.frameCorner * frame, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.frameCorner * frame, style: .continuous)
                        .stroke(.white.opacity(0.95), lineWidth: Self.frameWidth * frame)
                )
                .shadow(color: .black.opacity(0.30 * Double(frame)), radius: 10 * frame, y: 4 * frame)
                .frame(width: displaySize.width, height: displaySize.height)
                // PHASE 2 — fold over the bottom edge. Begins under the finger (onset) and completes on
                // commit.
                .rotation3DEffect(.degrees(Self.foldAngle * fold),
                                  axis: (x: 1, y: 0, z: 0),
                                  anchor: .bottom,
                                  perspective: Self.foldPerspective)
                // The framed photo rides the live finger translation (vertical only), plus the remaining
                // slide to the lip applied by the commit driver so it reaches the lip exactly as it folds.
                .offset(x: 0,
                        y: dragOffset.height + remainingSlide * Double(commit))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }
}
