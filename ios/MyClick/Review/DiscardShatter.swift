// MyClick/Review/DiscardShatter.swift
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// The discard exit continues SEAMLESSLY from the live card the user just released (CHANGE 2).
///
/// The live review card already pixelates progressively as it is dragged down (the drag-preview
/// overlay in ReviewView, using the FINEST pre-rendered level), so by the time the user releases
/// past the discard threshold the card is sitting at some drag offset showing that finest level.
/// DiscardShatter is handed the SAME pre-rendered fine->coarse `pixLevels` set, so it starts at the
/// identical finest pixels at the identical offset (`initialOffset`) -> the swap from live card to
/// shatter is invisible and there is NO density pop at the start.
///
/// It then plays a single beat (~0.28 s): the mosaic pours from `initialOffset` down to the trash
/// glyph's real on-screen centre (`trashCenter`), shrinking and fading as it lands, while
/// cross-fading from the finest level through to the COARSEST level so the image visibly gets
/// chunkier the closer it gets to the bin (progressive coarsening). Because the drag-preview and the
/// pour start from the SAME pixels (DiscardShatter.pixelated), the hand-off has no visible reset to
/// full-size centre and no pixelation restart.
///
/// CRITICAL (CHANGE 2): all pixelation levels are pre-rendered ONCE per item in ReviewView, off the
/// hot path, and passed in via `pixLevels`. NO Core Image work happens here on appear or per-frame,
/// which kills the "awkward pause right after the vibration fires" that the old per-appear
/// Self.pixelated() render caused.
///
/// SIMPLIFICATION (CHANGE 2): the previous per-tile mosaic-drift funnel has been dropped in favour
/// of a whole-group pour (now UPWARD — swipe up = trash) plus a multi-level cross-fade. Combining
/// 3-level cross-fade was fiddly and the cross-fade carries the "gets chunkier into the bin" read on
/// its own; the dominant motion (group sliding/shrinking down into the trash) is preserved.
struct DiscardShatter: View {
    let image: CGImage
    /// The size the photo occupied in the review card. The animation renders at this size so it
    /// pours away from exactly where the photo was.
    let displaySize: CGSize
    /// The trash glyph's on-screen centre in full-screen (ignoresSafeArea) coordinates. The pour
    /// ends here so the blocks land exactly on the trash at the bottom edge (CHANGE 2).
    let trashCenter: CGPoint
    /// The card's drag translation at the moment of the discard commit. The group starts here so
    /// the swap from the live (dragged, pixelated) card to the shatter is seamless (CHANGE 2).
    let initialOffset: CGSize
    /// Ordered FINE -> COARSE pre-rendered pixelations of `image`, rendered once in ReviewView off
    /// the hot path. The FULL fine->coarse set is passed in; the pour consumes only the
    /// standard-and-coarser TAIL (from `standardLevel`), starting at the standard block size to match
    /// the released drag exactly (seamless, no pop), then cross-fading through to the coarsest level
    /// as it nears the bin. No Core Image work happens here.
    let pixLevels: [CGImage]
    /// Index into `pixLevels` of the "standard" block size where the released drag ended and the
    /// pour begins (CHANGE 2). The pour ignores the finer levels below this and ramps from here
    /// (w/24) through the coarser tail (w/13 -> w/7).
    let standardLevel: Int
    /// The card's SCALE at the moment of the discard commit (FIX 2). On a TAP this is 1 (the card was
    /// at full size); on a DRAG it is the drag-end scale the live card had already shrunk to
    /// (`discardDragShrink`). The pour CONTINUES the shrink from here down to the deep in-bin scale, so
    /// the hand-off from the live card to the shatter has no scale jump and the total shrink reads the
    /// same on both paths. Defaults to 1 (tap behaviour) for any caller that doesn't pass it.
    var initialScale: CGFloat = 1
    /// How long the pour runs (FIX 3). ReviewView passes the runtime `exitDuration` (the debug-panel
    /// value) so Discard completes in the same time as Save, Skip, and Undo. The default is the seed
    /// `ReviewActionTiming.defaultTotal` for any caller that doesn't pass it. The completion callback
    /// fires after exactly this duration, so the queue mutates in step with the other actions.
    var duration: Double = ReviewActionTiming.defaultTotal
    let onComplete: () -> Void

    /// How far the pouring group shrinks INTO the bin (FIX 2). At 0.9 the deep in-bin scale is ~0.1, so
    /// the group ends much smaller the closer it gets to the trash — the discard mirror of the save
    /// folding small into the folder. Device-tunable.
    static let shrinkDepth: CGFloat = 0.9

    /// The deep in-bin scale the pour ALWAYS ends at, regardless of where it started (FIX 2). Both the
    /// tap path (starts at scale 1) and the drag path (starts at the pre-shrunk `initialScale`) end
    /// here, so the photo always lands in the bin at the same deep shrink.
    static var finalScale: CGFloat { 1 - shrinkDepth }

    // The pour: from the release offset down to the trash, shrinking + fading, coarsening.
    @State private var dissolveProgress: CGFloat = 0

    /// The standard-and-coarser tail of `pixLevels` the pour cross-fades through (CHANGE 2). The
    /// finer drag-only levels below `standardLevel` are ignored. Clamped so an out-of-range
    /// `standardLevel` (or a short set) degrades safely to the whole set.
    private var pourLevels: [CGImage] {
        guard !pixLevels.isEmpty else { return [] }
        let start = min(max(0, standardLevel), pixLevels.count - 1)
        return Array(pixLevels[start...])
    }

    var body: some View {
        GeometryReader { geo in
            // The pour vector: from the card's resting centre PLUS the release offset (where the
            // user let go) to the trash glyph's real on-screen centre. The group rests
            // centred (maxWidth/maxHeight: .infinity), so the resting centre is geo.size/2; the
            // start point is that centre + initialOffset. Falls back to an upward constant if the
            // trash centre hasn't resolved yet (trash is now at the TOP — swipe up = discard).
            let restCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let startPoint = CGPoint(x: restCenter.x + initialOffset.width,
                                     y: restCenter.y + initialOffset.height)
            let endPoint = (trashCenter.x > 0 || trashCenter.y > 0)
                ? trashCenter
                : CGPoint(x: restCenter.x, y: max(0, restCenter.y - geo.size.height / 2 + 120))
            // Group offset relative to its resting (centred) position: starts at initialOffset
            // (dissolveProgress 0), ends so the group centre sits on the trash (dissolveProgress 1).
            let pourDX = (endPoint.x - startPoint.x)
            let pourDY = (endPoint.y - startPoint.y)
            ZStack {
                // Progressive coarsening (CHANGE 2): the pour consumes only the standard-and-coarser
                // TAIL of the full fine->coarse set (from `standardLevel`). Stack that tail and
                // cross-fade UP through it as the pour advances. At dissolveProgress 0 only the
                // standard level (the drag-end block size) is visible — matching the released drag
                // preview exactly, so there is NO density pop; as it nears the bin the coarser levels
                // fade in over it, so the image gets chunkier the closer it gets to the trash. Each
                // higher level renders OPAQUE on top once its window opens, so the coarsest wins as it
                // lands.
                ForEach(Array(pourLevels.enumerated()), id: \.offset) { idx, level in
                    Image(decorative: level, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displaySize.width, height: displaySize.height)
                        .opacity(levelOpacity(idx, count: pourLevels.count))
                }
            }
            .frame(width: displaySize.width, height: displaySize.height)
            // Pour group transforms. At dissolveProgress 0 the group sits at initialOffset AND
            // initialScale (exactly matching the released card — no offset jump, no scale jump); at 1
            // it has slid onto the trash, shrunk to the deep in-bin scale, and faded. The scale
            // CONTINUES from `initialScale` (1 on a tap; the drag-end shrink on a drag) down to
            // `finalScale` (~0.1), so the total shrink reads the same on both paths and the live
            // card -> shatter hand-off has no scale pop (FIX 2). Device-tunable via `shrinkDepth`.
            .scaleEffect(initialScale + (Self.finalScale - initialScale) * dissolveProgress)
            .offset(x: initialOffset.width + pourDX * dissolveProgress,
                    y: initialOffset.height + pourDY * dissolveProgress)
            .opacity(1 - dissolveProgress * 0.9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // centre the card-sized group
        }
        .onAppear {
            // No render here (CHANGE 2): all pixelation levels were pre-rendered in ReviewView off
            // the hot path and handed over via `pixLevels`. Pour straight away (over `duration`) from
            // the release offset down into the trash, coarsening as it goes. Starting the animation in
            // the same frame the view appears (no Core Image crunch first) is what removes the pause.
            // `duration` is the runtime exit duration ReviewView passes in (build 58) so Discard paces
            // with the other actions (FIX 3) at whatever speed the debug panel is set to.
            withAnimation(.easeIn(duration: duration)) { dissolveProgress = 1 }

            // Notify caller once the pour lands (same `duration` so the queue mutates in step).
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { onComplete() }
        }
        .allowsHitTesting(false)
    }

    /// Opacity for pixelation level `idx` (0 = finest) as the pour advances. Level 0 is fully opaque
    /// at the start (seamless hand-off from the drag preview) and the coarser levels fade in over it
    /// across staggered windows so the visible blockiness ramps up toward the bin. The last
    /// (coarsest) level reaches full opacity as it lands.
    private func levelOpacity(_ idx: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 1 }                       // single level: always visible
        if idx == 0 { return 1 }                                // finest: base layer, never hidden
        // Higher levels open one after another. Level i fades in over [start_i, start_i + window].
        let start = CGFloat(idx) / CGFloat(count)               // staggered onset toward the bin
        let window = 1 / CGFloat(count)
        return min(1, max(0, (dissolveProgress - start) / window))
    }

    /// Chunky-pixelate `image` at `scale` block size, using the shared CIContext. Exposed (not
    /// private) so ReviewView pre-renders the fine->coarse levels with the SAME routine the drag
    /// preview and the pour consume, which is what makes the live-card -> pour hand-off invisible
    /// and keeps all Core Image work off the hot path (CHANGE 2).
    static func pixelated(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let ci = CIImage(cgImage: image)
        let f = CIFilter.pixellate()
        f.inputImage = ci
        f.scale = Float(scale)
        f.center = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
        guard let out = f.outputImage else { return nil }
        return ctx.createCGImage(out, from: ci.extent)
    }

    /// One shared context for the whole app — building a fresh CIContext per call is expensive.
    private static let ctx = CIContext()
}
