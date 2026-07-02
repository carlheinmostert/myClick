import SwiftUI

// MARK: - MatrixFlowView — horizontal "Matrix rain" for armed / streaming surfaces
//
// A horizontal "Matrix rain": ~6 rows of monospace katakana/hex glyphs scrolling LEFT→RIGHT across the
// FULL width, monochrome white-on-dark. Each row has a HEAD advancing at `matrixSpeed` pt/s with a trailing
// tail (the lead glyph brightest, each trailing glyph dimmer). Distinct from the per-photo upload glyph,
// which rides on top. Drawn in a single SwiftUI `Canvas`; when `now` is supplied the caller's shared clock
// drives the rain (Light Table's ONE `TimelineView` on the streaming line), otherwise this view owns its own
// clock. Frozen to a static frame when Reduce Motion is on. Extracted from PublishBandRack (build 893) for
// reuse on Light Table armed lanes and streaming Clicks rows.

struct MatrixFlowView: View {
    /// An external animation clock (e.g. Light Table's shared `TimelineView`). When `nil`, this view hosts
    /// its own `TimelineView(.animation)`.
    var now: TimeInterval? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                MatrixFlowCanvas(now: 0)
            } else if let now {
                MatrixFlowCanvas(now: now)
            } else {
                TimelineView(.animation) { timeline in
                    MatrixFlowCanvas(now: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Wraps a Clicks Hub / list row with the Matrix rain when `streamingEnabled` is on (ADR-0033 §2.4).
/// Text content carries a dark glow so labels stay legible over the moving glyphs; family rows never
/// stream, so they pass `streamingEnabled: false`.
struct StreamingClickRowBackdrop<Content: View>: View {
    let streamingEnabled: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .leading) {
            if streamingEnabled {
                MatrixFlowView()
            }
            content()
                .shadow(color: streamingEnabled ? .black.opacity(0.9) : .clear,
                        radius: 3, x: 0, y: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(streamingEnabled ? Color.white.opacity(0.025) : Color.clear)
        .clipped()
    }
}

/// The pure Canvas draw for one frame of the horizontal Matrix rain. Parameterised by wall-clock `now` so
/// callers can share a single animation driver (MED-2 on the Light Table streaming line).
struct MatrixFlowCanvas: View {
    let now: TimeInterval

    /// Head advance speed (points per second). Tunable feel.
    private static let matrixSpeed: Double = 64
    /// Rows spaced across the lane height. Tunable density.
    private static let rows = 6
    /// Trailing glyphs behind the head (the comet tail length).
    private static let tail = 9
    /// Horizontal spacing between glyph cells (points).
    private static let cell: CGFloat = 13
    /// The glyph alphabet: katakana + digits/hex.
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        Canvas { ctx, size in
            // Pre-resolve each glyph ONCE per frame at full white; per-cell brightness is applied via
            // `ctx.opacity` (cheap) rather than re-resolving Text per cell — keeps 60fps.
            let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                ctx.resolve(Text(String($0)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white))
            }
            let rowH = size.height / CGFloat(Self.rows)
            let cols = Int(size.width / Self.cell) + Self.tail + 2

            for r in 0..<Self.rows {
                // A per-row phase + speed jitter so the rows don't march in lock-step.
                let speed = Self.matrixSpeed * (0.8 + 0.4 * Double((r * 7) % 5) / 4.0)
                let phase = Double(r) * 11.3
                let headPx = ((now * speed) + phase * Double(Self.cell)).truncatingRemainder(dividingBy: Double(cols) * Double(Self.cell))
                let headCol = Int(headPx / Double(Self.cell))
                let y = rowH * (CGFloat(r) + 0.5)

                for k in 0...Self.tail {
                    let col = headCol - k
                    if col < 0 { continue }
                    let x = CGFloat(col) * Self.cell + Self.cell / 2
                    if x > size.width { continue }
                    // Brightness: lead brightest, each trailing glyph dimmer, floored at 0.
                    let alpha = max(0, 0.95 - Double(k) * 0.10)
                    if alpha <= 0 { continue }
                    // Occasional mutation: pick the glyph from a slowly-changing index per cell.
                    let mutate = Int(now * 6) + r * 13 + col * 3
                    let sym = resolved[abs(mutate) % resolved.count]
                    ctx.opacity = alpha
                    ctx.draw(sym, at: CGPoint(x: x, y: y), anchor: .center)
                }
            }
        }
    }
}
