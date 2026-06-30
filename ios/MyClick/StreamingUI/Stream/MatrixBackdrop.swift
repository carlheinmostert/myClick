import SwiftUI

// MARK: - MatrixBackdrop — a subtle top-to-bottom "streaming" glyph rain behind the Stream feed
//
// The Stream is the LIVE surface — photos rain down from Now (top) into the past (bottom). To signify
// that a stream is live, a faint column of drifting monochrome glyphs falls behind the photos, visible
// only in the dark gaps between them. It is the VERTICAL cousin of the Light Table's PublishView
// "flowing-river band" (PublishView.swift) — that surface flows glyphs HORIZONTALLY across a band; the
// Stream is vertical (Now at top), so the same glyph idiom is re-oriented to fall DOWNWARD.
//
// SHARED LOOK: it reuses the streaming design-system tokens — `StreamingTheme.Palette.inkFaint` /
// `.lit` ink on the near-black `bg`, the system font — so the two surfaces read as one system. The
// "character set" is the same neutral, monochrome alphabet the rest of the streaming UI uses (digits +
// a few latin/box glyphs), never coloured, never competing with the actual photos (low opacity).
//
// CHEAP + PAUSABLE: it is ALWAYS-ON animation, so it is deliberately light — a fixed, small column
// count, a single `Canvas` draw (no per-glyph SwiftUI view), and a `TimelineView(.animation)` clock
// that is only mounted while `active` is true. `StreamView` ties `active` to the SAME on-screen /
// scene-active lifecycle the feed already uses (setStreamOnScreen / scenePhase), so the rain pauses the
// instant the Stream leaves the screen or the app backgrounds — it never animates off-screen, never
// tanks the battery.

// MARK: The pure column model (deterministic, testable — no SwiftUI, no clock)

/// One falling column of glyphs. Pure value type: given a seed and a column index it derives a stable
/// fall speed, a stable starting phase, and a stable glyph sequence, so the same column always animates
/// identically across redraws (no per-frame allocation, no randomness drift). The view asks it, for a
/// wall-clock time, WHERE the column's leading "head" sits (0…1 down the column's travel) and WHICH
/// glyph each cell shows. All maths is unit-tested.
struct MatrixColumn: Equatable {
    /// This column's index (0-based, left to right).
    let index: Int
    /// Normalised horizontal position of the column centre across the width (0 = left edge, 1 = right).
    let x: CGFloat
    /// Fall period in seconds — how long the head takes to travel the full height once. A longer period
    /// = a slower column. Derived from the seed so columns fall at varied (but stable) rates.
    let period: Double
    /// Phase offset (0…1) so columns don't all start their fall together — staggered, stable per seed.
    let phase: Double
    /// The number of lit glyph cells trailing the head (the comet tail). The head is brightest; the tail
    /// fades to nothing. Stable per column so the rain reads as steady, not flickering.
    let tail: Int
    /// The fixed glyph row each cell shows — indices into `MatrixGlyphs.set`. Stable per column so a
    /// given cell shows a steady character (the rain falls; the glyphs don't strobe).
    let glyphRows: [Int]

    /// The head's normalised vertical position at wall-clock `t` (0 = top, 1 = bottom). Wraps every
    /// `period`, offset by `phase`, so the head falls top→bottom forever. Pure — no state.
    func headProgress(at t: Double) -> Double {
        guard period > 0 else { return 0 }
        let cycles = t / period + phase
        return cycles - cycles.rounded(.down)   // fractional part in [0, 1)
    }

    /// The 0…1 brightness of the cell `cellsBehind` rows behind the head (0 = the head itself). The head
    /// is full brightness; each trailing cell fades linearly; beyond `tail` it is dark (0). Pure.
    func brightness(cellsBehind: Int) -> Double {
        guard cellsBehind >= 0, tail > 0 else { return cellsBehind == 0 ? 1 : 0 }
        if cellsBehind > tail { return 0 }
        return 1.0 - Double(cellsBehind) / Double(tail + 1)
    }
}

/// The neutral monochrome "alphabet" the rain falls in — digits, a few uppercase latin, and box/operator
/// glyphs that read as a data stream without any colour or pictorial meaning. Same restrained, system
/// character vocabulary the rest of the streaming UI uses. Pure static data.
enum MatrixGlyphs {
    static let set: [String] = [
        "0", "1", "7", "4", "9", "3", "5", "8",
        "A", "C", "F", "H", "K", "X", "Z", "M",
        "/", "\\", "|", "·", "+", ":", "=", "<",
    ]
    static func glyph(_ row: Int) -> String {
        guard !set.isEmpty else { return "" }
        let i = ((row % set.count) + set.count) % set.count
        return set[i]
    }
}

/// The pure layout/model factory for the whole field of columns. Deterministic from a single integer
/// seed so the rain is identical run-to-run (no randomness to make the look non-reproducible) and so the
/// model can be built once and reused across redraws. Lightweight: a FIXED small column count regardless
/// of width (the always-on cost cap), spread evenly across the width.
struct MatrixField {
    /// The fixed number of falling columns. Deliberately small — this is an always-on backdrop, so it
    /// must stay cheap. ~14 columns reads as a field without a per-frame cost worth measuring.
    static let columnCount = 14

    /// Build the deterministic column set for a seed. Each column's period / phase / tail / glyph rows
    /// are derived from a stable hash of (seed, index), so columns vary but never drift between redraws.
    static func columns(seed: Int = 20260630, count: Int = columnCount) -> [MatrixColumn] {
        guard count > 0 else { return [] }
        return (0..<count).map { i in
            let h = hash(seed: seed, index: i)
            // Periods spread ~4…10s so columns fall at varied, gentle rates (slow enough to be calm).
            let period = 4.0 + Double(h % 600) / 100.0
            // Phases spread across the whole cycle so columns are staggered, not synchronised.
            let phase = Double((h >> 8) % 1000) / 1000.0
            // Tails 3…7 cells — a short comet so the rain is sparse, never a solid wall.
            let tail = 3 + Int((h >> 16) % 5)
            // A stable glyph sequence (one per potential cell row); 28 rows comfortably covers a column.
            let rows = (0..<28).map { r in Int(hash(seed: seed ^ 0x5bd1, index: i &* 97 &+ r) % UInt64(MatrixGlyphs.set.count)) }
            let x = (Double(i) + 0.5) / Double(count)
            return MatrixColumn(index: i, x: CGFloat(x), period: period, phase: phase, tail: tail, glyphRows: rows)
        }
    }

    /// A tiny deterministic hash (splitmix-style) of (seed, index) → stable per-column variation, with no
    /// dependency on `Hashable`'s per-process randomised seed (which would make the look non-reproducible).
    static func hash(seed: Int, index: Int) -> UInt64 {
        var z = UInt64(bitPattern: Int64(seed)) &+ (UInt64(bitPattern: Int64(index)) &* 0x9E3779B97F4A7C15)
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: The view — a single Canvas, clocked only while active

/// Which ink family the rain falls in. The Stream's near-black ground and the full-screen Focus scrim are
/// both DARK surfaces, so the rain there is LIGHT (the white `lit` head + grey `inkFaint` tail — the original
/// grid look). The PEEK popup floats a LIGHT frosted `.ultraThinMaterial` over the grid, so light rain would
/// wash out; there the rain is DARK (near-black glyphs) so it reads as digital rain THROUGH the sanded glass.
/// Same component, same fall law, same opacity ceiling — only the head/tail colours swap, so we never
/// duplicate the rain (framework-first: parameterise, don't fork).
enum MatrixInk {
    /// White head, grey tail — for dark surfaces (the grid ground, the Focus full-screen scrim).
    case light
    /// Near-black head + tail — for the light frosted peek backdrop, so the rain reads as dark glyphs.
    case dark

    /// The head ink (the brightest leading cell).
    var head: Color {
        switch self {
        case .light: return StreamingTheme.Palette.lit          // white @ 0.95
        case .dark:  return Color.black
        }
    }

    /// The trailing-cell ink (the fading comet tail).
    var tail: Color {
        switch self {
        case .light: return StreamingTheme.Palette.inkFaint     // neutral grey
        case .dark:  return Color.black.opacity(0.8)
        }
    }
}

/// The subtle falling-glyph backdrop. Renders the whole field in ONE `Canvas` pass (cheap — no per-glyph
/// SwiftUI views), driven by a single shared `TimelineView(.animation)` clock — exactly the shared-clock
/// pattern PublishView's flowing bands use. The clock (and thus every redraw) is mounted ONLY while
/// `active` is true; when the Stream is off-screen or the app is backgrounded `StreamView` flips `active`
/// false and the whole `TimelineView` is torn down, so nothing animates and no battery is spent.
struct MatrixBackdrop: View {
    /// Whether the rain should animate. Tie this to the Stream's on-screen + scene-active lifecycle so it
    /// pauses the moment the surface leaves the screen.
    var active: Bool
    /// The ink family. `.light` (default) is the grid/Focus look (white head, grey tail on a dark ground);
    /// `.dark` is the peek look (near-black glyphs that read through the light frosted Material).
    var ink: MatrixInk = .light
    /// Overall opacity ceiling — kept low so it never competes with the actual photos. The per-cell
    /// brightness fades further beneath this. (Doubled from ~0.16 to ~0.32 — the rain read too subtle on
    /// device, so the ceiling is lifted while the rest of the fade law is unchanged.)
    var maxOpacity: Double = 0.32

    /// The deterministic field, built once (the columns never change; only the clock advances).
    private let columns = MatrixField.columns()

    /// The glyph cell pitch in points — the vertical gap between successive glyphs in a column. A larger
    /// pitch = sparser rain.
    private let cellPitch: CGFloat = 22
    private let fontSize: CGFloat = 13

    var body: some View {
        // When inactive we render a single STATIC frame (no TimelineView, no clock) so the layer still
        // occupies the same space but does zero per-frame work. When active the TimelineView drives it.
        Group {
            if active {
                TimelineView(.animation) { timeline in
                    canvas(now: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                // A still frame at t = 0 — present but frozen; costs one draw, then nothing.
                canvas(now: 0)
            }
        }
        .drawingGroup()                 // composite the rain off the main render tree (GPU, cheap)
        .allowsHitTesting(false)        // purely decorative — never intercepts a tap/scroll
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    private func canvas(now: Double) -> some View {
        Canvas { context, size in
            guard size.height > 0, size.width > 0 else { return }
            let font = Font.system(size: fontSize, weight: .medium, design: .monospaced)
            // The head travels from above the top edge to below the bottom edge so cells enter/leave
            // cleanly. Total travel = height + a tail's worth of lead-in/out.
            let travel = size.height + cellPitch * 8
            for col in columns {
                let head = CGFloat(col.headProgress(at: now)) * travel - cellPitch * 4
                let cx = col.x * size.width
                // Draw the head and its trailing cells (only the lit ones — bounded by `tail`).
                for behind in 0...(col.tail) {
                    let b = col.brightness(cellsBehind: behind)
                    if b <= 0 { continue }
                    let y = head - CGFloat(behind) * cellPitch
                    if y < -cellPitch || y > size.height + cellPitch { continue }
                    let rowIndex = (col.index &* 7 &+ behind)   // stable per (column, cell)
                    let glyph = MatrixGlyphs.glyph(col.glyphRows[((behind % col.glyphRows.count) + col.glyphRows.count) % col.glyphRows.count] &+ rowIndex)
                    // The head uses the brighter head ink; the tail uses the faint trailing ink — both come
                    // from the selected `ink` family (light for dark surfaces, dark for the frosted peek),
                    // just dimmed by `maxOpacity * b`.
                    let baseColor = behind == 0 ? ink.head : ink.tail
                    let resolved = context.resolve(
                        Text(glyph).font(font)
                            .foregroundColor(baseColor.opacity(maxOpacity * b))
                    )
                    context.draw(resolved, at: CGPoint(x: cx, y: y), anchor: .center)
                }
            }
        }
    }
}
