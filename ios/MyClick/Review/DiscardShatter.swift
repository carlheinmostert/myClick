// MyClick/Review/DiscardShatter.swift
import SwiftUI

/// The DISCARD exit in the sorting-table model (issue #38): the bare photo slides UP rigidly at full
/// size until its top reaches the top dock (the shredder), then SHREDS into `Self.strips` vertical
/// strips that continue up into / through the dock and are clipped + fade out (prototype variant A).
///
/// Two phases, ported from the prototype:
///   1. **Rigid rise** (~`riseFraction` of the duration): the WHOLE photo translates straight up at
///      exact size — NO scale, NO pixelation, NO fade — like sliding paper across a table, until its
///      top edge reaches the bottom of the top dock.
///   2. **Shred** (the remainder): the photo is replaced by N vertical strips (each a masked copy of
///      the same image, so they line up pixel-for-pixel) that continue up through the dock line. The
///      whole strip stack is clipped to the screen so the strips disappear into the shredder, and they
///      fade as they cross.
///
/// There is NO frame anywhere in discard — the frame is the keep tell (it appears only on SAVE). The
/// photo is full screen WIDTH and the rise is pure translation.
///
/// The strips are masked copies of the already-rendered obscured `image`; there is NO Core Image / heavy
/// render here, so the whole beat is pure SwiftUI transform animation off the hot path.
struct DiscardShatter: View {
    let image: CGImage
    /// The size the photo occupied in the review card. The animation renders the photo at this size so
    /// it rises from exactly where the photo was.
    let displaySize: CGSize
    /// The card's drag translation at the moment of the discard commit. The photo starts here so the
    /// hand-off from the live (dragged) card to the shred is seamless. `.zero` on a button tap.
    let initialOffset: CGSize
    /// The y, in full-screen (ignoresSafeArea) coordinates, of the top dock's INNER (bottom) edge — the
    /// shredder slot the photo's top edge rises to meet, and the line the strips are clipped at. Resolved
    /// from the discard dock's anchor in ReviewView.
    let dockBottomY: CGFloat
    /// How long the whole beat runs. The completion fires after exactly this duration so the queue
    /// mutates in step with the other actions.
    var duration: Double = ReviewActionTiming.total
    /// Fired the instant the rigid rise lands at the dock and the shred begins, so the dock can deepen
    /// its cast shadow (armed) as the photo goes over the edge.
    var onArmed: () -> Void = {}
    let onComplete: () -> Void

    /// Number of vertical strips the photo shreds into (prototype: 16).
    static let strips = 16
    /// Fraction of the total duration the rigid rise owns; the rest is the shred. Prototype variant A:
    /// rise 220ms then shred 500ms -> rise is ~30.5% of the 720ms total. Kept as a fraction so the beat
    /// scales with `duration`.
    static let riseFraction: Double = 0.305

    @State private var rise: CGFloat = 0       // 0 -> 1: the rigid rise to the dock
    @State private var shred: CGFloat = 0       // 0 -> 1: the strips travelling up through the dock

    var body: some View {
        GeometryReader { geo in
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            // The fitted photo rect inside the card-sized box (scaledToFit, full width): the box is
            // displaySize and the image fits to width, so the photo height is width / aspect.
            let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
            let photoW = displaySize.width
            let photoH = min(displaySize.height, photoW / aspect)
            // The photo's resting top-edge y on screen: it sits centred in the card box, which is
            // centred on screen, plus the release offset.
            let photoTopAtRest = restCenter.y + initialOffset.height - photoH / 2
            // Rigid rise distance: carry the photo's TOP edge up to the dock's inner edge.
            let riseDistance = max(0, photoTopAtRest - (dockBottomY > 0 ? dockBottomY : 80))
            // The strips travel the rest of the way up: from the dock line off the top of the screen.
            let shredTravel = (dockBottomY > 0 ? dockBottomY : 80) + photoH + 60

            ZStack {
                if shred == 0 {
                    // PHASE 1 — the whole bare photo, rigid. Pure translation; no scale, no fade.
                    Image(decorative: image, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displaySize.width, height: displaySize.height)
                } else {
                    // PHASE 2 — the photo as N vertical strips, each a masked copy of the same image so
                    // they line up exactly. Each strip continues up through the dock and fades.
                    ForEach(0..<Self.strips, id: \.self) { i in
                        strip(i: i, photoW: photoW, travel: shredTravel)
                    }
                    .frame(width: displaySize.width, height: displaySize.height)
                }
            }
            .frame(width: displaySize.width, height: displaySize.height)
            // The rigid rise applies to BOTH phases' resting position: phase 1 animates `rise` 0 -> 1
            // (the photo climbs to the dock), then phase 2's strips start from that risen position and
            // add their own `shred` travel on top (handled per-strip below).
            .offset(x: initialOffset.width,
                    y: initialOffset.height - riseDistance * rise)
            // Clip the whole thing to the screen so strips that pass the top dock line vanish into the
            // shredder rather than floating above it.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            let riseTime = duration * Self.riseFraction
            let shredTime = duration - riseTime
            // PHASE 1 — rigid rise to the dock. Linear-ish ease so it reads as a controlled slide.
            withAnimation(.easeInOut(duration: riseTime)) { rise = 1 }
            // PHASE 2 — at the dock, arm the lip (deepen its shadow) and shred the strips up through it.
            DispatchQueue.main.asyncAfter(deadline: .now() + riseTime) {
                onArmed()
                withAnimation(.easeIn(duration: shredTime)) { shred = 1 }
            }
            // Notify the caller once the whole beat lands (same total `duration`).
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { onComplete() }
        }
        .allowsHitTesting(false)
    }

    /// One vertical strip: a full-width copy of the photo masked to column `i`, offset to its column x,
    /// then translated up by its share of the shred travel (with a small per-strip stagger) and faded as
    /// it crosses into the dock.
    private func strip(i: Int, photoW: CGFloat, travel: CGFloat) -> some View {
        let stripW = photoW / CGFloat(Self.strips)
        // The strip's x within the card box (origin centred): column centre minus box centre.
        let columnCentre = (CGFloat(i) + 0.5) * stripW
        let dx = columnCentre - displaySize.width / 2
        // Small stagger so the shred doesn't read as one rigid block (prototype variant A: i*8ms-ish,
        // here folded into the eased travel via a per-strip phase offset).
        let phase = CGFloat(i) / CGFloat(Self.strips) * 0.15
        let p = min(1, max(0, (shred - phase) / (1 - phase)))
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
            // Continue up through the dock by this strip's share of the travel.
            .offset(y: -travel * p)
            .opacity(1 - p)
    }
}
