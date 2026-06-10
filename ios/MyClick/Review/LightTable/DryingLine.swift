import SwiftUI

/// The darkroom DRYING LINE: a clothesline pinned along the bottom holding the KEPT prints as small,
/// pegged thumbnails. Replaces the grease-pencil "keep" scribble — a kept negative shrinks, flies down
/// off its plate, and hangs here. Scrubbing is a horizontal `ScrollView`; the line stacks up as more
/// prints are kept.
///
/// The line is FURNITURE (issue #153 item 3): it is always present while the table is lit, not just while
/// prints exist. When the line is EMPTY exactly one DASHED PLACEHOLDER hangs at the first peg — a
/// dashed-outline empty frame in the film-neutral vocabulary (no colour, no fill, no text) quietly saying
/// "prints develop here". The placeholder is the DROP TARGET: a kept negative's keep-and-hang fly settles
/// into the first slot the placeholder occupies, so the descending print visibly lands where the dashed
/// frame was. It RETIRES (fades out) the instant a real print hangs and RETURNS when the line empties
/// again. It is never interactive — no peg, no take-back, no tap target.
///
/// Each hung thumbnail uses the cheap cached `frame.render` (NOT the heavier `NegativeTrimFrame`) — these
/// are small and there can be many. A take-back is a vertical DRAG up off the line (never a tap: the
/// targets are too small to tap reliably); released with enough upward travel it calls `onTakeBack`,
/// otherwise it springs back down. While dragging, the print visibly lifts off the line.
struct DryingLine: View {
    /// The hung prints (`session.keptFrames`). The line itself is shown by the host whenever the table is
    /// lit; this array may be empty, in which case the dashed placeholder stands in.
    let frames: [LightTableFrame]
    /// The matched-geometry namespace shared with the centred plate, so a kept print interpolates from its
    /// plate position/size down to its slot here. Each thumbnail is the DESTINATION (`isSource: false`).
    let namespace: Namespace.ID
    /// Reduce Motion: the lift / spring-back uses a quick ease instead of a spring.
    let reduceMotion: Bool
    /// SWITCH-OFF teardown (issue #153 item 6, beat 1). While true the real prints PLUCK off the line
    /// left-to-right (a short staggered upward lift + fade) as develop begins, and the dashed placeholder is
    /// suppressed so it can't flash in behind the leaving prints. False at rest and during a switch-on.
    var pluckingAway: Bool = false
    /// Per-print stagger for the switch-off pluck (issue #153 item 6 — named; Carl tunes on device). Each
    /// print lifts off `pluckStagger` after the one to its left, so the line empties as a left-to-right ripple.
    var pluckStagger: Double = 0.08
    /// Take the print back to the negatives strip as undecided (the host wires this to `session.unkeep`
    /// + recentre). Fired only on a sufficient upward drag release.
    let onTakeBack: (UUID) -> Void

    private let thumbSize = CGSize(width: 64, height: 84)
    /// How far up the print must travel before release counts as a take-back.
    private let takeBackThreshold: CGFloat = 50
    /// How far a print lifts off the top of the line as it plucks away on switch-off (issue #153 item 6).
    private let pluckLift: CGFloat = 72

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if frames.isEmpty {
                    // EMPTY LINE: the dashed placeholder occupies the first peg as the keep-and-hang drop
                    // target. Suppressed during the switch-off teardown so it never flashes in behind the
                    // prints plucking away.
                    if !pluckingAway {
                        EmptyPrintPlaceholder(size: thumbSize)
                    }
                } else {
                    ForEach(Array(frames.enumerated()), id: \.element.id) { index, frame in
                        HungPrint(frame: frame,
                                  size: thumbSize,
                                  namespace: namespace,
                                  reduceMotion: reduceMotion,
                                  takeBackThreshold: takeBackThreshold,
                                  // Switch-off pluck: lift this print up off the line and fade it, staggered
                                  // by its position so the line clears left-to-right.
                                  plucking: pluckingAway,
                                  pluckLift: pluckLift,
                                  pluckDelay: Double(index) * pluckStagger,
                                  onTakeBack: onTakeBack)
                    }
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

/// The DASHED PLACEHOLDER that hangs at the first peg when the line is empty (issue #153 item 3). A
/// dashed-outline empty frame in the film-neutral vocabulary — no chinagraph peg, no fill, no text, no
/// colour — sized to a hung thumbnail so the keep-and-hang fly settles into exactly its slot. It carries a
/// soft cross-fade so it retires gracefully as the first real print arrives and returns when the line
/// empties. Non-interactive (`.allowsHitTesting(false)`): it is furniture, never a target.
private struct EmptyPrintPlaceholder: View {
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(
                .white.opacity(0.28),
                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
            )
            .frame(width: size.width, height: size.height)
            // Drop the placeholder to where a hung print's thumbnail sits (the prints carry an 8pt peg
            // above them via the VStack), so the dashed frame lines up with the real first slot.
            .padding(.top, 12)
            .allowsHitTesting(false)
            .transition(.opacity)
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
    /// SWITCH-OFF pluck (issue #153 item 6, beat 1): when true this print lifts off the line and fades,
    /// after `pluckDelay`, so the develop reads as the prints leaving the clothesline left-to-right.
    var plucking: Bool = false
    var pluckLift: CGFloat = 72
    var pluckDelay: Double = 0
    let onTakeBack: (UUID) -> Void

    /// The live upward lift while dragging (<= 0). Springs back to 0 on an insufficient release.
    @State private var lift: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            // The peg/clip — a small rounded bar, plain WHITE like the lasers (Carl 2026-06-10: no red
            // anywhere on this surface; the accent colour waits for the brand sprint).
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(.white.opacity(0.9))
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
        // Resting lift is the drag; on switch-off the pluck lifts it clear of the line and fades it. The
        // pluck delay staggers each print so the line empties as a left-to-right ripple.
        .offset(y: plucking ? -pluckLift : lift)
        .opacity(plucking ? 0 : 1)
        .animation(reduceMotion ? .easeInOut(duration: 0.18)
                                : .easeIn(duration: 0.22).delay(pluckDelay),
                   value: plucking)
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
