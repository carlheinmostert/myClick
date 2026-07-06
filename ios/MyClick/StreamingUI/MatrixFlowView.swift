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
    /// Per-surface seed so independent cards (e.g. Clicks hub rows) desync their rain. Light Table's single
    /// shared lane leaves this at 0.
    var seed: Int = 0
    /// Caps the brightest glyph alpha. Hub rows use a lower value so labels stay legible.
    var maxOpacity: Double = 0.95

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                MatrixFlowCanvas(now: 0, seed: seed, maxOpacity: maxOpacity)
            } else if let now {
                MatrixFlowCanvas(now: now, seed: seed, maxOpacity: maxOpacity)
            } else {
                TimelineView(.animation) { timeline in
                    MatrixFlowCanvas(now: timeline.date.timeIntervalSinceReferenceDate,
                                     seed: seed,
                                     maxOpacity: maxOpacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Stable per-Click seed for hub/list row backdrops — deterministic from the Click id, never randomised.
    static func clickSeed(for clickID: UUID) -> Int {
        let u = clickID.uuid
        var h = UInt64(0xcbf29ce484222325)
        for byte in [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15] {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        return Int(truncatingIfNeeded: h)
    }
}

/// Hub/list rows sit over readable labels — keep the rain ambient, not competing.
private enum StreamingClickRowBackdropStyle {
    static let hubRainMaxOpacity: Double = 0.36
}

/// Wraps a Clicks Hub / list row with the Matrix rain when `streamingEnabled` is on (ADR-0033 §2.4).
/// Text content carries a dark glow so labels stay legible over the moving glyphs; family rows never
/// stream, so they pass `streamingEnabled: false`.
struct StreamingClickRowBackdrop<Content: View>: View {
    let streamingEnabled: Bool
    /// Per-Click seed so each row's rain falls on its own phase/speed (not lock-step across the list).
    var seed: Int = 0
    /// Shared animation clock (e.g. the hub's ONE `TimelineView`) — one driver for every row's rain instead
    /// of N independent `TimelineView`s while scrolling. When `nil`, `MatrixFlowView` owns its own clock.
    var rainNow: TimeInterval? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .leading) {
            if streamingEnabled {
                MatrixFlowView(now: rainNow, seed: seed,
                               maxOpacity: StreamingClickRowBackdropStyle.hubRainMaxOpacity)
            }
            content()
                .shadow(color: streamingEnabled ? .black.opacity(0.75) : .clear,
                        radius: 2, x: 0, y: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(streamingEnabled ? Color.white.opacity(0.015) : Color.clear)
        .clipped()
    }
}

/// The pure Canvas draw for one frame of the horizontal Matrix rain. Parameterised by wall-clock `now` so
/// callers can share a single animation driver (MED-2 on the Light Table streaming line).
struct MatrixFlowCanvas: View {
    let now: TimeInterval
    var seed: Int = 0
    var maxOpacity: Double = 0.95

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

            let surface = MatrixField.hash(seed: seed, index: 0)
            // Per-surface time offset + speed scale so hub cards don't pulse in lock-step.
            let timeOffset = Double(surface % 10000) / 37.0
            let speedScale = 0.65 + Double((surface >> 12) % 70) / 100.0
            let rowCount = Self.rows + Int((surface >> 20) % 3)
            let effectiveNow = now + timeOffset

            let rowH = size.height / CGFloat(rowCount)
            let cols = Int(size.width / Self.cell) + Self.tail + 2

            for r in 0..<rowCount {
                let rowHash = MatrixField.hash(seed: seed, index: r + 1)
                let speed = Self.matrixSpeed * speedScale * (0.75 + Double(rowHash % 500) / 1000.0)
                let phase = Double(rowHash % 10000) / 10.0 + Double(r) * 7.1
                let headPx = ((effectiveNow * speed) + phase * Double(Self.cell))
                    .truncatingRemainder(dividingBy: Double(cols) * Double(Self.cell))
                let headCol = Int(headPx / Double(Self.cell))
                let y = rowH * (CGFloat(r) + 0.5)

                for k in 0...Self.tail {
                    let col = headCol - k
                    if col < 0 { continue }
                    let x = CGFloat(col) * Self.cell + Self.cell / 2
                    if x > size.width { continue }
                    // Brightness: lead brightest, each trailing glyph dimmer, floored at 0.
                    let alpha = max(0, (0.95 - Double(k) * 0.10) * maxOpacity)
                    if alpha <= 0 { continue }
                    // Occasional mutation: pick the glyph from a slowly-changing index per cell.
                    let mutate = Int(effectiveNow * 6) + r * 13 + col * 3 + Int(rowHash % 97)
                    let sym = resolved[abs(mutate) % resolved.count]
                    ctx.opacity = alpha
                    ctx.draw(sym, at: CGPoint(x: x, y: y), anchor: .center)
                }
            }
        }
    }
}
