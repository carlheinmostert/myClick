import SwiftUI

/// The grease-pencil "keep" scribble as an animatable `Shape`. It traces a hand-drawn oval loop with a
/// checkmark inside — the same gesture as the mockup's SVG path (`M30 70 C … M64 72 l14 16 l30 -40`) —
/// normalised into a 170×140 box and scaled to the view. Animating `.trim(from:0, to:1)` draws the
/// stroke on; the mockup's `stroke-dashoffset` reveal, in SwiftUI terms.
struct KeepScribble: Shape {
    func path(in rect: CGRect) -> Path {
        // Author the path in the mockup's 170×140 coordinate space, then scale to `rect`.
        let sx = rect.width / 170
        let sy = rect.height / 140
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        // The oval loop: two cubic curves closing back near the start (a quick scribbled ring).
        path.move(to: p(30, 70))
        path.addCurve(to: p(140, 70), control1: p(30, 28), control2: p(140, 24))
        path.addCurve(to: p(30, 74), control1: p(140, 116), control2: p(32, 118))

        // The checkmark inside the loop (move + two line segments).
        path.move(to: p(64, 72))
        path.addLine(to: p(78, 88))      // l14 16
        path.addLine(to: p(108, 48))     // l30 -40
        return path
    }
}

/// The full grease-pencil keep mark: the drawn-on scribble plus the "keep" word that fades in after the
/// stroke completes. `progress` 0 → 1 drives the draw; the word fades in over the back third.
struct KeepMark: View {
    /// 0 = nothing drawn, 1 = scribble complete + word shown.
    let progress: Double
    /// Reduce Motion: skip the trim draw, just show the finished mark.
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            KeepScribble()
                .trim(from: 0, to: reduceMotion ? 1 : min(progress, 1))
                .stroke(Color.chinagraph,
                        style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                .frame(width: 170, height: 140)
                .shadow(color: .black.opacity(0.2), radius: 0, y: 1)

            Text("keep")
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(Color.chinagraph)
                .offset(y: 44)
                .opacity(reduceMotion ? 1 : max(0, (progress - 0.7) / 0.3))
        }
        .rotationEffect(.degrees(-7))
        .allowsHitTesting(false)
    }
}
