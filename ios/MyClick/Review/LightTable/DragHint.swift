import SwiftUI

/// The hand-driven drag HINT for the Light Table's vertical gestures (issue #153, item 8). While a
/// vertical drag is live the centred plate is being pulled toward a verdict — KEEP (down) or CUT (up) —
/// and this floating word names the outcome BEFORE the finger commits, growing in as the drag approaches
/// the commit threshold. It is text-driven on purpose: the WORD carries the meaning, never colour (the
/// no-colour-coding rule, #135 / memory) — both words are plain white on the same dark backing with a plain
/// white ring (no accent colour; Carl 2026-06-10: white everywhere until the brand sprint), and the only
/// thing that distinguishes "Keep" from "Cut" is the word itself plus WHERE it sits
/// (Keep low, in the direction a down-drag travels; Cut high, where an up-drag is heading).
///
/// `progress` is the live |drag.height| normalised toward the commit threshold (0 at rest, ~1 at the
/// commit point), driven directly off the gesture's `onChanged` — nothing here animates on its own, so the
/// hint tracks the hand 1:1 and simply vanishes when the gesture ends and `progress` returns to 0.
struct DragHint: View {
    /// "Keep" (down-drag) or "Cut" (up-drag).
    let text: String
    /// Which way the finger is travelling, so the hint sits in the direction of travel: `.bottom` for a
    /// down/keep drag, `.top` for an up/cut drag.
    let edge: VerticalEdge
    /// 0 at rest, ~1 at the commit threshold. Drives both opacity and a small grow-in scale.
    let progress: Double
    /// How far up from the bottom edge the KEEP ("save") hint floats — only used for the `.bottom` edge (issue
    /// #153 item 23). The host passes a named inset that lands the word in the clear band BETWEEN the film strip
    /// and the washing line, so it is never occluded by the line, its pegs, or hung prints. Ignored for `.top`
    /// (the cut hint keeps its approved high placement via the symmetric vertical padding).
    var bottomInset: CGFloat = 70

    var body: some View {
        VStack {
            if edge == .top { hint } else { Spacer() }
            if edge == .top { Spacer() } else { hint }
        }
        // The CUT hint (up/`.top`) keeps its approved high placement — generous top padding floats the word
        // clear of the plate's top edge. The KEEP hint (down/`.bottom`) is lifted into the clear band between
        // the strip and the line by `bottomInset` (issue #153 item 23 — it used to sit at the screen bottom,
        // BEHIND the washing line). The Spacer above pushes it down; the bottom padding sets exactly how far up
        // off the bottom edge it lands.
        .padding(.top, edge == .top ? 70 : 0)
        .padding(.bottom, edge == .top ? 70 : bottomInset)
        .allowsHitTesting(false)
    }

    private var hint: some View {
        // Ease the bare linear progress so the word firms up as it nears the commit point rather than
        // appearing instantly. Opacity tracks |drag|; the slight scale grow reinforces "almost there".
        let p = min(max(progress, 0), 1)
        return Text(text)
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .tracking(2)
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            // A subtle dark backing with a plain white ring so the word reads against the bright frosted
            // glass — NOT a green/red verdict colour, and no invented accent (Carl 2026-06-10: white
            // everywhere until the brand sprint picks the signature colour).
            .background(
                Capsule(style: .continuous)
                    .fill(.black.opacity(0.45))
                    .overlay(Capsule(style: .continuous).stroke(.white.opacity(0.35), lineWidth: 1))
            )
            .scaleEffect(0.8 + 0.2 * p)
            .opacity(p)
    }
}
