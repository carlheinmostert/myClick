import SwiftUI
import UIKit

// MARK: - MatrixFlowView — horizontal "Matrix rain" for armed / streaming surfaces
//
// A horizontal "Matrix rain": ~6 rows of monospace katakana/hex glyphs scrolling LEFT→RIGHT across the
// FULL width, monochrome white-on-dark. Each row has a HEAD advancing at `matrixSpeed` pt/s with a trailing
// tail (the lead glyph brightest, each trailing glyph dimmer). Distinct from the per-photo upload glyph,
// which rides on top. Drawn in a single SwiftUI `Canvas`; when `now` is supplied the caller's shared clock
// drives the rain (Light Table's ONE `TimelineView` on the streaming line), otherwise this view owns its own
// clock. Frozen to a static frame when Reduce Motion is on. Extracted from PublishBandRack (build 893) for
// reuse on Light Table armed lanes and streaming Clicks rows.
//
// Hub scroll (X12): scrollable hub rows MUST NOT host `TimelineView(.animation)` or a live `Canvas` per
// row — both starve UITableView scrolling on device. Frozen hub rain is a cached UIImage (drawn once per
// seed/size bucket) so List recycling only composites bitmaps.

/// Controls whether a Matrix surface owns animation work or renders one stable frame.
///
/// Scrollable surfaces can choose `.frozen` without removing the streaming affordance: the seeded glyph
/// field remains visible, but there is no `TimelineView` invalidating and redrawing every visible row.
enum MatrixFlowMotion: Equatable {
    case animated
    case frozen(at: TimeInterval)

    var requiresAnimationClock: Bool {
        if case .animated = self { return true }
        return false
    }

    func resolvedTime(animationTime: TimeInterval) -> TimeInterval {
        switch self {
        case .animated:
            return animationTime
        case .frozen(let time):
            return time
        }
    }
}

struct MatrixFlowView: View {
    /// An external animation clock (e.g. Light Table's shared `TimelineView`). When `nil`, this view hosts
    /// its own `TimelineView(.animation)` only when `motion` is `.animated`.
    var now: TimeInterval? = nil
    /// Per-surface seed so independent cards (e.g. Clicks hub rows) desync their rain. Light Table's single
    /// shared lane leaves this at 0.
    var seed: Int = 0
    /// Caps the brightest glyph alpha. Hub rows use a lower value so labels stay legible.
    var maxOpacity: Double = 0.95
    /// Animated by default for existing non-Hub surfaces. The Hub explicitly freezes this decorative layer
    /// so list scrolling never competes with one animation-rate Canvas redraw per streaming row.
    var motion: MatrixFlowMotion = .animated

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                MatrixFlowCachedImage(now: 0, seed: seed, maxOpacity: maxOpacity)
            } else if !motion.requiresAnimationClock {
                MatrixFlowCachedImage(now: motion.resolvedTime(animationTime: 0),
                                      seed: seed,
                                      maxOpacity: maxOpacity)
            } else if let now {
                MatrixFlowCanvas(now: motion.resolvedTime(animationTime: now),
                                 seed: seed,
                                 maxOpacity: maxOpacity)
            } else {
                TimelineView(.animation) { timeline in
                    MatrixFlowCanvas(now: motion.resolvedTime(
                                        animationTime: timeline.date.timeIntervalSinceReferenceDate),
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

/// Scroll-surface decoration policy for the Clicks Hub — testable without SwiftUI hosting.
///
/// Device Fail on build 1595: a `DragGesture` "hide rain while dragging" never fired reliably on `List`
/// (UIScrollView owns the pan), so rain stayed mounted AND the competing gesture hurt scroll feel.
/// Hub rain is now a cached bitmap under `.frozen` motion — always visible, never animation-clocked.
enum HubScrollDecorationPolicy {
    /// Hub streaming rows always keep the static glyph field. Scroll smoothness comes from the raster
    /// cache + frozen motion, not from tearing the decoration down mid-drag.
    static func showsMatrixRain(streamingEnabled: Bool, isScrolling: Bool) -> Bool {
        _ = isScrolling
        return streamingEnabled
    }
}

/// Wraps a Clicks Hub / list row with the Matrix rain when `streamingEnabled` is on (ADR-0033 §2.4).
/// Text content carries a dark glow so labels stay legible over the moving glyphs; family rows never
/// stream, so they pass `streamingEnabled: false`.
struct StreamingClickRowBackdrop<Content: View>: View {
    let streamingEnabled: Bool
    /// When `nil`, rain follows `streamingEnabled`. Hub may pass an explicit value for tests / policy.
    var showMatrixRain: Bool? = nil
    /// Per-Click seed so each row's rain falls on its own phase/speed (not lock-step across the list).
    var seed: Int = 0
    /// Optional shared animation clock — one driver can feed many surfaces instead of each owning a
    /// `TimelineView`. When `nil`, an animated `MatrixFlowView` owns its own clock.
    var rainNow: TimeInterval? = nil
    /// Whether this row's decorative Matrix field moves. Defaults to animated for existing call sites.
    var motion: MatrixFlowMotion = .animated
    @ViewBuilder let content: () -> Content

    private var matrixVisible: Bool {
        guard streamingEnabled else { return false }
        return showMatrixRain ?? true
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if matrixVisible {
                MatrixFlowView(now: rainNow, seed: seed,
                               maxOpacity: StreamingClickRowBackdropStyle.hubRainMaxOpacity,
                               motion: motion)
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

// MARK: - Frozen / Reduce-Motion path — cached bitmap (List-safe)

/// Renders one frozen Matrix frame as a resizable `UIImage`.
///
/// X12 hardening: **no `GeometryReader`**. Measuring every hub cell on each List recycle forced layout
/// work during the scroll, and first-miss rasters ran synchronously on the main thread mid-flick.
/// All hub/list frozen rain shares one canonical pixel size and stretches to fill — List only
/// composites bitmaps.
struct MatrixFlowCachedImage: View {
    let now: TimeInterval
    var seed: Int = 0
    var maxOpacity: Double = 0.95

    var body: some View {
        // Fill the row's proposed size (from the ZStack sibling content) without measuring via
        // GeometryReader — List recycle must not re-enter layout for decoration.
        if let image = MatrixFlowRasterCache.image(seed: seed,
                                                   size: MatrixFlowRasterCache.canonicalSize,
                                                   maxOpacity: maxOpacity,
                                                   time: now) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.low)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
    }
}

/// Process-wide cache of frozen Matrix frames. Hub rows share one canonical size so recycle never
/// re-rasters for slightly different cell widths.
enum MatrixFlowRasterCache {
    private static let cache = NSCache<NSString, UIImage>()

    /// Fixed draw size for hub/list frozen rain. Wide enough for modern phones; height matches a
    /// typical hub card content band. Stretched via `.scaledToFill` in `MatrixFlowCachedImage`.
    static let canonicalSize = CGSize(width: 400, height: 72)

    /// Round to 8pt so callers that still pass measured sizes can share nearby buckets (tests / legacy).
    static func bucketedSize(_ size: CGSize) -> CGSize {
        let w = max(8, (size.width / 8).rounded(.up) * 8)
        let h = max(8, (size.height / 8).rounded(.up) * 8)
        return CGSize(width: w, height: h)
    }

    static func image(seed: Int, size: CGSize, maxOpacity: Double, time: TimeInterval) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let key = cacheKey(seed: seed, size: size, maxOpacity: maxOpacity, time: time)
        if let hit = cache.object(forKey: key) { return hit }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            MatrixFlowPainter.draw(in: ctx.cgContext,
                                   size: size,
                                   now: time,
                                   seed: seed,
                                   maxOpacity: maxOpacity)
        }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Warm the canonical hub bitmaps for the given Click seeds **before** the user scrolls.
    /// Call from Hub `onAppear` / after reload so the first flick never pays UIGraphicsImageRenderer.
    static func prewarmHubRain(seeds: [Int],
                               maxOpacity: Double = 0.36,
                               time: TimeInterval = 0) {
        let size = canonicalSize
        for seed in seeds {
            _ = image(seed: seed, size: size, maxOpacity: maxOpacity, time: time)
        }
    }

    static func cacheKey(seed: Int, size: CGSize, maxOpacity: Double, time: TimeInterval) -> NSString {
        "\(seed)|\(Int(size.width))x\(Int(size.height))|\(String(format: "%.3f", maxOpacity))|\(String(format: "%.3f", time))" as NSString
    }

    /// Test seam — drop cached frames between cases.
    static func removeAllCachedImages() {
        cache.removeAllObjects()
    }
}

// MARK: - Animated path — live Canvas

/// The pure Canvas draw for one frame of the horizontal Matrix rain. Parameterised by wall-clock `now` so
/// callers can share a single animation driver (MED-2 on the Light Table streaming line).
struct MatrixFlowCanvas: View {
    let now: TimeInterval
    var seed: Int = 0
    var maxOpacity: Double = 0.95

    var body: some View {
        Canvas { ctx, size in
            // Pre-resolve each glyph ONCE per frame at full white; per-cell brightness is applied via
            // `ctx.opacity` (cheap) rather than re-resolving Text per cell — keeps 60fps on animated lanes.
            let resolved: [GraphicsContext.ResolvedText] = MatrixFlowPainter.alphabet.map {
                ctx.resolve(Text(String($0)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white))
            }

            MatrixFlowPainter.enumerateGlyphs(size: size, now: now, seed: seed, maxOpacity: maxOpacity) { x, y, alpha, symbolIndex in
                ctx.opacity = alpha
                ctx.draw(resolved[symbolIndex], at: CGPoint(x: x, y: y), anchor: .center)
            }
        }
    }
}

/// Shared glyph-field math for Canvas (animated) and UIKit raster (frozen hub) paths.
enum MatrixFlowPainter {
    /// Head advance speed (points per second). Tunable feel.
    static let matrixSpeed: Double = 64
    /// Rows spaced across the lane height. Tunable density.
    static let rows = 6
    /// Trailing glyphs behind the head (the comet tail length).
    static let tail = 9
    /// Horizontal spacing between glyph cells (points).
    static let cell: CGFloat = 13
    /// The glyph alphabet: katakana + digits/hex.
    static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    static func enumerateGlyphs(size: CGSize,
                                now: TimeInterval,
                                seed: Int,
                                maxOpacity: Double,
                                body: (_ x: CGFloat, _ y: CGFloat, _ alpha: Double, _ symbolIndex: Int) -> Void) {
        let surface = MatrixField.hash(seed: seed, index: 0)
        let timeOffset = Double(surface % 10000) / 37.0
        let speedScale = 0.65 + Double((surface >> 12) % 70) / 100.0
        let rowCount = rows + Int((surface >> 20) % 3)
        let effectiveNow = now + timeOffset

        let rowH = size.height / CGFloat(rowCount)
        let cols = Int(size.width / cell) + tail + 2

        for r in 0..<rowCount {
            let rowHash = MatrixField.hash(seed: seed, index: r + 1)
            let speed = matrixSpeed * speedScale * (0.75 + Double(rowHash % 500) / 1000.0)
            let phase = Double(rowHash % 10000) / 10.0 + Double(r) * 7.1
            let headPx = ((effectiveNow * speed) + phase * Double(cell))
                .truncatingRemainder(dividingBy: Double(cols) * Double(cell))
            let headCol = Int(headPx / Double(cell))
            let y = rowH * (CGFloat(r) + 0.5)

            for k in 0...tail {
                let col = headCol - k
                if col < 0 { continue }
                let x = CGFloat(col) * cell + cell / 2
                if x > size.width { continue }
                let alpha = max(0, (0.95 - Double(k) * 0.10) * maxOpacity)
                if alpha <= 0 { continue }
                let mutate = Int(effectiveNow * 6) + r * 13 + col * 3 + Int(rowHash % 97)
                let symbolIndex = abs(mutate) % alphabet.count
                body(x, y, alpha, symbolIndex)
            }
        }
    }

    static func draw(in cg: CGContext,
                     size: CGSize,
                     now: TimeInterval,
                     seed: Int,
                     maxOpacity: Double) {
        let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let attrsBase: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        // Pre-build one NSAttributedString per glyph; alpha applied via CGContext.
        let strings: [NSAttributedString] = alphabet.map {
            NSAttributedString(string: String($0), attributes: attrsBase)
        }

        // UIGraphicsImageRenderer already installed `cg` as the current UIKit context.
        enumerateGlyphs(size: size, now: now, seed: seed, maxOpacity: maxOpacity) { x, y, alpha, symbolIndex in
            cg.saveGState()
            cg.setAlpha(CGFloat(alpha))
            let str = strings[symbolIndex]
            let glyphSize = str.size()
            let origin = CGPoint(x: x - glyphSize.width / 2, y: y - glyphSize.height / 2)
            str.draw(at: origin)
            cg.restoreGState()
        }
    }
}
