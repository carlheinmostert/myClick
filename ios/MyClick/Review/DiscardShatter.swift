// MyClick/Review/DiscardShatter.swift
import SwiftUI

/// The DISCARD effect in the sorting-table model (issue #38), reworked for build-65 feedback to be
/// DRAG-PROGRESSIVE rather than fire-on-commit. The bare photo's strips progressively TEAR apart and
/// begin to RISE toward the top dock (the shredder) as the finger drags up; on release past the commit
/// threshold they finish rising straight up through the dock and fade; below threshold they reverse back
/// to a whole photo.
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
/// The whole stack is clipped to the screen so strips that pass the top dock line vanish into the
/// shredder. There is NO frame anywhere in discard — the frame is the keep tell (it appears only on
/// SAVE). The strips are masked copies of the already-rendered obscured `image`; pure SwiftUI transform
/// animation off the hot path.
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
    /// shredder slot the strips rise to meet and are clipped at.
    let dockBottomY: CGFloat

    /// Number of vertical strips the photo shreds into (prototype: 16).
    static let strips = 16
    /// How far each strip lifts during the DRAG, as a fraction of its full travel (at engage == 1,
    /// finger at threshold): a partial tear/lift under the finger; the remainder lands on the commit
    /// ease-to-1 so the strips clear the dock.
    static let liftOnset: CGFloat = 0.28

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
            // Clip to the screen so risen strips vanish into the shredder rather than floating above it.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }

    /// One vertical strip: a full-width copy of the photo masked to column `i`, then translated up by its
    /// share of the rise (a tear onset from `engage`, completed by `commit`, with a small per-strip
    /// stagger so it ripples) and faded as it climbs into the dock.
    private func strip(i: Int, photoW: CGFloat, fullTravel: CGFloat) -> some View {
        let stripW = photoW / CGFloat(Self.strips)
        let columnCentre = (CGFloat(i) + 0.5) * stripW
        let dx = columnCentre - displaySize.width / 2
        // Per-strip stagger so the tear ripples across the photo rather than lifting as a slab. Applied
        // to the COMMIT phase so the finger-drag tear stays uniform and only the final shred staggers.
        let phase = CGFloat(i) / CGFloat(Self.strips) * 0.18
        let c = min(1, max(0, (commit - phase) / max(0.0001, 1 - phase)))
        // Rise = a tear onset under the finger (engage * liftOnset of full travel) + the remaining travel
        // on commit. At engage 0 / commit 0 the strip sits whole; at commit 1 it has fully cleared.
        let p = min(1, engage * Self.liftOnset + c * (1 - Self.liftOnset))
        let rise = fullTravel * p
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
            // Tear + rise up toward / through the dock.
            .offset(y: -rise)
            // Fade as it climbs (fully gone at full rise).
            .opacity(Double(1 - p))
    }
}
