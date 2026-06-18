// MyClick/Review/DiscardShatter.swift
import SwiftUI

/// The DISCARD effect in the sorting-table model (issue #38), reworked for build-65 feedback to be
/// DRAG-PROGRESSIVE rather than fire-on-commit, then re-grounded as an OVERHEAD TABLETOP in issue #153.
/// The bare photo's strips progressively TEAR apart and begin to RISE toward the top dock (the shredder)
/// as the finger drags up; on release past the commit threshold they finish rising straight up and
/// VANISH EXACTLY AT THE TABLE EDGE — the top dock's hard edge line (`dockBottomY`) — never above it;
/// below threshold they reverse back to a whole photo. The strips are CLIPPED to the tabletop (the region
/// BELOW the top edge line), the mirror of the save plate's clip at the bottom edge, so nothing the
/// shred moves ever renders north of the table edge (issue #153).
///
/// Two continuous drivers, BOTH supplied by ReviewView (no internal `.onAppear` timer any more):
///   - `engage` (0...1): the live DRAG ENGAGEMENT (`clamp(|dy| / commitThreshold, 0...1)`). Drives the
///     TEAR — how far the strips separate and lift under the finger. Reverses to 0 if the finger lets go
///     below threshold.
///   - `commit` (0...1): the COMMIT completion. Stays 0 during the drag; on release PAST threshold
///     ReviewView animates it 0 -> 1, carrying the strips the rest of the way up through the dock slot
///     where they fade out. (On a button tap, ReviewView animates BOTH 0 -> 1.)
///   - `dragOffset` (points, vertical): the live finger translation, so the whole strip stack tracks
///     the finger 1:1 like sliding paper. VERTICAL ONLY — there is no horizontal drift on a discard.
///
/// The whole stack is clipped to the tabletop (below the top dock's edge line) so strips that rise to
/// the line vanish off the table — never above it. There is NO frame anywhere in discard — the frame is
/// the keep tell (it appears only on SAVE). The strips are masked copies of the already-rendered obscured
/// `image`; pure SwiftUI transform animation off the hot path.
struct DiscardShatter: View {
    let image: CGImage
    /// The size the photo occupied in the review card.
    let displaySize: CGSize
    /// The live finger translation (vertical only). The strip stack rides this 1:1.
    let dragOffset: CGSize
    /// Live drag engagement, 0...1 — drives the strip tear + initial lift.
    let engage: CGFloat
    /// Commit completion, 0...1 — carries the strips the rest of the way up through the dock. 0 until
    /// release past threshold (or a button tap), then animated to 1 by ReviewView.
    let commit: CGFloat
    /// The y, in full-screen (ignoresSafeArea) coordinates, of the top dock's INNER (bottom) edge — the
    /// table edge line. The strips are CLIPPED to the tabletop (everything BELOW this line) so a risen
    /// strip vanishes exactly here, off the table, never above it (issue #153).
    let dockBottomY: CGFloat

    /// Number of vertical strips the photo shreds into (prototype: 16).
    static let strips = 16
    /// How far each strip lifts during the DRAG, as a fraction of its full travel (at engage == 1,
    /// finger at threshold): a partial tear/lift under the finger; the remainder lands on the commit
    /// ease-to-1 so the strips clear the dock.
    static let liftOnset: CGFloat = 0.55
    /// Peak per-strip differential rise during the DRAG, in points: the amount by which a "high" strip
    /// out-rises a "low" strip at full engage. THIS is what makes the cut VISIBLE — without it all 16
    /// strips lift by the same amount and reassemble into the whole photo (the build-66 bug: "moves
    /// straight up, no cutting"). Matches the prototype's variant-A ripple (per-strip stagger that
    /// separates the columns as they tear).
    static let tearSpread: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
            let photoW = displaySize.width
            let photoH = min(displaySize.height, photoW / aspect)
            let slot = dockBottomY > 0 ? dockBottomY : 80
            let photoTopAtRest = restCenter.y + dragOffset.height - photoH / 2
            // How far each strip must travel up to clear the dock slot once fully committed: from where
            // the photo currently sits up through the slot and off the top, plus the photo height so the
            // bottom of the longest strip also clears.
            let fullTravel = max(0, photoTopAtRest - slot) + photoH + 60

            ZStack {
                ForEach(0..<Self.strips, id: \.self) { i in
                    strip(i: i, photoW: photoW, fullTravel: fullTravel)
                }
            }
            .frame(width: displaySize.width, height: displaySize.height)
            // The whole stack rides the live finger translation (vertical only).
            .offset(x: 0, y: dragOffset.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // TABLETOP CLIP (issue #153): mask the whole effect to the region BELOW the top table edge so a
        // risen strip vanishes EXACTLY at the edge line, off the table — never above it. The mirror of the
        // save plate's clip at the bottom edge.
        .mask(alignment: .bottom) {
            GeometryReader { geo in
                let tableEdgeY = dockBottomY > 0 ? dockBottomY : 0
                Rectangle()
                    .frame(height: max(0, geo.size.height - tableEdgeY))
            }
            .ignoresSafeArea()
        }
        .allowsHitTesting(false)
    }

    /// One vertical strip: a full-width copy of the photo masked to column `i`, then translated up by its
    /// share of the rise. The KEY to a visible cut (build-66 fix) is that strips do NOT rise uniformly:
    /// during the DRAG each strip lifts by a DIFFERENT amount (`tearSpread` ripple) so the columns
    /// visibly separate and the photo tears into 16 pieces under the finger, instead of sliding up as one
    /// slab. The COMMIT phase then carries every strip the rest of the way up through the dock with a
    /// per-strip stagger so the shred ripples across as it's consumed.
    private func strip(i: Int, photoW: CGFloat, fullTravel: CGFloat) -> some View {
        let n = CGFloat(Self.strips)
        let stripW = photoW / n
        let columnCentre = (CGFloat(i) + 0.5) * stripW
        let dx = columnCentre - displaySize.width / 2

        // --- VISIBLE TEAR under the finger (driven by `engage`). ---
        // A per-strip ripple factor in 0...1 so adjacent columns lift by different amounts the moment the
        // drag starts — this is the "cutting". A smooth wave across the columns plus an odd/even split
        // gives a jagged shredded edge rather than a clean diagonal.
        let wave = (1 - cos(CGFloat(i) / max(1, n - 1) * .pi * 2)) / 2     // 0..1..0 across the width
        let oddEven: CGFloat = (i % 2 == 0) ? 0.0 : 1.0
        let rippleFactor = 0.35 + 0.45 * wave + 0.20 * oddEven            // each column a distinct lift
        // Base tear lift (uniform part) + the differential (what separates the columns).
        let tearBase = engage * Self.liftOnset * min(fullTravel, Self.tearSpread * 3)
        let tearDiff = engage * Self.tearSpread * rippleFactor
        // A small horizontal drift so the columns also fan apart sideways as they tear (prototype jitter).
        let tearX = engage * ((i % 2 == 0 ? -1 : 1) * 3 + (wave - 0.5) * 6)

        // --- COMMIT carry: each strip finishes rising up through the dock, staggered so it ripples. ---
        let phase = CGFloat(i) / n * 0.18
        let c = min(1, max(0, (commit - phase) / max(0.0001, 1 - phase)))
        // The drag has already lifted the strip by (tearBase + tearDiff); the commit carries it the
        // REMAINING distance up to fullTravel. Blend so there is no jump from drag to commit.
        let dragRise = tearBase + tearDiff
        let rise = dragRise + c * max(0, fullTravel - dragRise)

        // Fade only as the strip nears the top of its travel (so the tear stays fully visible during the
        // drag and only the final climb into the shredder dims out).
        let fadeProgress = fullTravel > 0 ? min(1, rise / fullTravel) : 0
        let opacity = 1 - max(0, (fadeProgress - 0.55) / 0.45)   // opaque until 55% up, then fades out

        return Image(decorative: image, scale: 1, orientation: .up)
            .resizable()
            .scaledToFit()
            .frame(width: displaySize.width, height: displaySize.height)
            // Mask to this column only -> a vertical strip of the photo.
            .mask(
                Rectangle()
                    .frame(width: stripW, height: displaySize.height)
                    .offset(x: dx)
            )
            // Tear + rise up toward / through the dock — per-strip so the columns visibly separate.
            .offset(x: tearX, y: -rise)
            .opacity(Double(opacity))
    }
}
