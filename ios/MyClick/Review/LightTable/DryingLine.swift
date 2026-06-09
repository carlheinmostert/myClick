import SwiftUI

/// The darkroom DRYING LINE: a clothesline pinned along the bottom holding the KEPT prints as small,
/// pegged thumbnails. Replaces the grease-pencil "keep" scribble — a kept negative shrinks, flies down
/// off its plate, and hangs here. Scrubbing is a horizontal `ScrollView`; the line stacks up as more
/// prints are kept.
///
/// Each thumbnail uses the cheap cached `frame.render` (NOT the heavier `NegativeTrimFrame`) — these are
/// small and there can be many. A take-back is a vertical DRAG up off the line (never a tap: the targets
/// are too small to tap reliably); released with enough upward travel it calls `onTakeBack`, otherwise it
/// springs back down. While dragging, the print visibly lifts off the line.
struct DryingLine: View {
    /// The hung prints (`session.keptFrames`). The line is only shown by the host when this is non-empty.
    let frames: [LightTableFrame]
    /// The matched-geometry namespace shared with the centred plate, so a kept print interpolates from its
    /// plate position/size down to its slot here. Each thumbnail is the DESTINATION (`isSource: false`).
    let namespace: Namespace.ID
    /// Reduce Motion: the lift / spring-back uses a quick ease instead of a spring.
    let reduceMotion: Bool
    /// Take the print back to the negatives strip as undecided (the host wires this to `session.unkeep`
    /// + recentre). Fired only on a sufficient upward drag release.
    let onTakeBack: (UUID) -> Void

    private let thumbSize = CGSize(width: 64, height: 84)
    /// How far up the print must travel before release counts as a take-back.
    private let takeBackThreshold: CGFloat = 50

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(frames) { frame in
                    HungPrint(frame: frame,
                              size: thumbSize,
                              namespace: namespace,
                              reduceMotion: reduceMotion,
                              takeBackThreshold: takeBackThreshold,
                              onTakeBack: onTakeBack)
                }
            }
            .padding(.horizontal, 18)
            // Headroom above the line so a lifted print isn't clipped by the scroll view bounds as it
            // drags up toward the negatives strip.
            .padding(.top, 56)
            .padding(.bottom, 6)
        }
        // The clothesline itself: a thin rule the pegs clip onto, set just below the pegs.
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.25))
                .frame(height: 1)
                .padding(.top, 52)
        }
    }
}

/// One pegged print on the line: the cached render clipped to a small rounded rect, a chinagraph peg at
/// the top-centre, and a vertical take-back drag. The drag offset is clamped to upward travel only so the
/// print lifts toward the strip but never droops below the line.
private struct HungPrint: View {
    let frame: LightTableFrame
    let size: CGSize
    let namespace: Namespace.ID
    let reduceMotion: Bool
    let takeBackThreshold: CGFloat
    let onTakeBack: (UUID) -> Void

    /// The live upward lift while dragging (<= 0). Springs back to 0 on an insufficient release.
    @State private var lift: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            // The chinagraph peg/clip — a small rounded bar in the wax-pencil red, the only accent the
            // hung print carries (the keep scribble it replaces was the same colour).
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.chinagraph)
                .frame(width: 16, height: 8)
                .offset(y: 4)
                .zIndex(1)

            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
                .cornerRadius(4)
                // Destination of the keep-and-hang fly: SwiftUI interpolates the centred plate's render
                // down to this slot when the frame moves negatives -> kept in one transaction.
                .matchedGeometryEffect(id: frame.id, in: namespace, isSource: false)
                .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
        }
        .offset(y: lift)
        .gesture(
            DragGesture()
                .onChanged { value in
                    // Lift only — clamp downward drag to 0 so the print rises toward the strip, never sags.
                    lift = min(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height < -takeBackThreshold {
                        onTakeBack(frame.id)   // enough upward travel: back to the negatives strip
                    } else {
                        // Not far enough — settle back onto the line.
                        withAnimation(reduceMotion ? .easeOut(duration: 0.18)
                                                   : .spring(response: 0.3, dampingFraction: 0.7)) {
                            lift = 0
                        }
                    }
                }
        )
    }
}
