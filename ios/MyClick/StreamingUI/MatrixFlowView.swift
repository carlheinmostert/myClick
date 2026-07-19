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
// Hub scroll (X12): live per-row `TimelineView(.animation)` DURING scroll starves UITableView. Build 1598
// over-corrected by permanently `.frozen(at: 0)` (prewarm bitmap) — rain never resumed. Build 1602 paused
// via `onScrollPhaseChange`, which is silent on automatic `List` (FB15595530) — rain never froze. Correct
// pattern matches Stream X31: keep ONE TimelineView+Canvas identity and **pause the schedule** while
// scrolling (detect via `onScrollGeometryChange` / contentOffset); never swap Canvas ↔ CachedImage on
// scroll begin/end (that view-tree swap hitches the pan).
//
// Covered surfaces: scroll was long the ONLY pause signal, and a covered list is not a scrolling list —
// so every streaming row kept its 20 Hz Canvas + `.drawingGroup()` offscreen pass running underneath a
// pushed ClickDetailView. `\.surfaceIsCovered` (SurfaceCoverage.swift) is the second pause reason. It
// gates render work only; the camera queue is untouched.

/// Controls whether a Matrix surface owns animation work or renders one stable frame.
///
/// Scrollable surfaces that still want idle animation should keep `.animated` and flip `animates` false
/// while scrolling (paused TimelineView). Use `.frozen` only for permanently static surfaces (Reduce
/// Motion path, or lists that never animate).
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
    /// Cap for Matrix rain clocks — enough to read as rain, cheap enough that a few visible streaming
    /// surfaces don't fight the main thread when idle.
    ///
    /// Named for its original hub/list self-clock use; it is now the app-wide rain cap, also applied to
    /// the EXTERNAL clock in `UnifiedMatrixBackdrop` (PublishBandRack), which previously ran uncapped at
    /// full display rate.
    static let scrollSurfaceAnimationInterval: TimeInterval = 1.0 / 20.0

    /// An external animation clock (e.g. Light Table's shared `TimelineView`). When `nil`, this view hosts
    /// its own `TimelineView(.animation)` only when `motion` is `.animated`.
    var now: TimeInterval? = nil
    /// Per-surface seed so independent cards (e.g. Clicks hub rows) desync their rain. Light Table's single
    /// shared lane leaves this at 0.
    var seed: Int = 0
    /// Caps the brightest glyph alpha. Hub rows use a lower value so labels stay legible.
    var maxOpacity: Double = 0.95
    /// `.animated` by default. Hub keeps this animated and pauses via `animates` while scrolling.
    var motion: MatrixFlowMotion = .animated
    /// When false, a self-owned TimelineView keeps its last frame (paused schedule — no tick work, no
    /// view-tree swap). Ignored when `motion` is `.frozen` or Reduce Motion is on.
    ///
    /// This is the SCROLL pause. It is ANDed with `\.surfaceIsCovered` (the COVERED pause) in
    /// `clockRuns` — either reason alone stops the clock.
    var animates: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// True while this surface sits behind a pushed/presented screen (see `SurfaceCoverage.swift`). A
    /// covered list is not a SCROLLING list, so `animates` alone never catches this case.
    @Environment(\.surfaceIsCovered) private var surfaceIsCovered

    /// Whether the SELF-OWNED clock ticks. Pure so it can be tested without SwiftUI hosting.
    ///
    /// Only governs the self-clock branch below. When a caller supplies an external `now`, that caller
    /// owns its own pause — this cannot reach it (see `UnifiedMatrixBackdrop` in PublishBandRack).
    static func clockRuns(animates: Bool, surfaceIsCovered: Bool) -> Bool {
        animates && !surfaceIsCovered
    }

    private var clockRuns: Bool {
        Self.clockRuns(animates: animates, surfaceIsCovered: surfaceIsCovered)
    }

    var body: some View {
        Group {
            if reduceMotion {
                MatrixFlowCachedImage(now: 0, seed: seed, maxOpacity: maxOpacity)
            } else if !motion.requiresAnimationClock {
                MatrixFlowCachedImage(now: motion.resolvedTime(animationTime: 0),
                                      seed: seed,
                                      maxOpacity: maxOpacity)
            } else if let now {
                // External clock — caller freezes `now` while paused; Canvas stays mounted (X31).
                MatrixFlowCanvas(now: motion.resolvedTime(animationTime: now),
                                 seed: seed,
                                 maxOpacity: maxOpacity)
                    .drawingGroup()
            } else {
                // X12/X31: pause the schedule — do NOT branch to CachedImage when `animates` flips.
                // Two independent pause reasons feed one schedule: the list is scrolling (`animates`),
                // or the whole surface is covered by a pushed screen (`surfaceIsCovered`). Both merely
                // pause; the Canvas identity stays mounted, so uncovering resumes motion by itself.
                TimelineView(.animation(minimumInterval: Self.scrollSurfaceAnimationInterval,
                                        paused: !clockRuns)) { timeline in
                    MatrixFlowCanvas(now: motion.resolvedTime(
                                        animationTime: timeline.date.timeIntervalSinceReferenceDate),
                                     seed: seed,
                                     maxOpacity: maxOpacity)
                }
                .drawingGroup()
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
/// History: build 1595 `DragGesture` hide-while-drag never fired on `List` and fought the pan. Build
/// 1598 permanently froze rain to a prewarmed bitmap — scroll still hitchy, rain never resumed (Fail).
/// Build 1602 used `onScrollPhaseChange` — that API does **not** fire on `List` with `.automatic`
/// style (Apple Forums FB15595530); rain stayed animated mid-scroll. Policy now: rain stays visible;
/// clocks pause on real offset motion (`onScrollGeometryChange` + contentOffset KVO) and resume after
/// `rainResumeDelay`.
enum HubScrollDecorationPolicy {
    /// How long after the last scroll offset delta before Matrix clocks resume (~0.2s per X12).
    static let rainResumeDelay: TimeInterval = 0.2

    /// Streaming rows keep the glyph field visible while scrolling (freeze-in-place, don't tear down).
    static func showsMatrixRain(streamingEnabled: Bool, isScrolling: Bool) -> Bool {
        _ = isScrolling
        return streamingEnabled
    }

    /// Rain clocks run only when the Hub list is idle (Reduce Motion is handled inside `MatrixFlowView`).
    static func matrixAnimates(isScrolling: Bool) -> Bool {
        !isScrolling
    }
}

/// Reads Hub `List` scroll motion so Matrix clocks can pause without a competing `DragGesture`
/// (Fail @1595) and without `onScrollPhaseChange` (silent on automatic List @1602 / FB15595530).
///
/// iOS 18+: `onScrollGeometryChange` (fires on List; phase change does not).
/// All OS: contentOffset KVO backup (List background may sit outside the scroll subtree — KVO
/// attach retries; geometry path covers modern devices).
struct HubListScrollPhaseModifier: ViewModifier {
    @Binding var isScrolling: Bool

    func body(content: Content) -> some View {
        HubListScrollPhaseReader(isScrolling: $isScrolling) {
            content
        }
    }
}

private struct HubListScrollPhaseReader<Content: View>: View {
    @Binding var isScrolling: Bool
    @ViewBuilder var content: () -> Content
    @State private var idleWork: DispatchWorkItem?

    var body: some View {
        geometryWired
            .background(
                HubScrollViewOffsetObserver(onOffsetActivity: noteActivity)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
            .onDisappear {
                idleWork?.cancel()
                idleWork = nil
                if isScrolling { isScrolling = false }
            }
    }

    @ViewBuilder
    private var geometryWired: some View {
        if #available(iOS 18.0, *) {
            // FB15595530: onScrollPhaseChange is silent on automatic List; geometry change fires.
            content()
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.y
                } action: { old, new in
                    guard abs(old - new) > 0.5 else { return }
                    noteActivity()
                }
        } else {
            content()
        }
    }

    private func noteActivity() {
        if !isScrolling {
            isScrolling = true
        }
        idleWork?.cancel()
        let work = DispatchWorkItem {
            isScrolling = false
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + HubScrollDecorationPolicy.rainResumeDelay,
            execute: work)
    }
}

/// KVO `contentOffset` on the enclosing `UIScrollView` — iOS 17 primary path and iOS 18 backup.
private struct HubScrollViewOffsetObserver: UIViewRepresentable {
    var onOffsetActivity: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOffsetActivity: onOffsetActivity)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        context.coordinator.probe = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onOffsetActivity = onOffsetActivity
        context.coordinator.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    final class Coordinator {
        var onOffsetActivity: () -> Void
        weak var probe: UIView?
        weak var observed: UIScrollView?
        var observation: NSKeyValueObservation?
        private var attachAttempts = 0

        init(onOffsetActivity: @escaping () -> Void) {
            self.onOffsetActivity = onOffsetActivity
        }

        func attachIfNeeded() {
            guard observed == nil, probe != nil else { return }
            DispatchQueue.main.async { [weak self] in
                self?.findAndAttach()
            }
        }

        private func findAndAttach() {
            guard observed == nil, let probe else { return }
            var walker: UIView? = probe.superview
            while let view = walker {
                if let scroll = view as? UIScrollView {
                    observed = scroll
                    observation = scroll.observe(\.contentOffset, options: [.new, .old]) { [weak self] _, change in
                        let oldY = change.oldValue?.y
                        let newY = change.newValue?.y
                        if let oldY, let newY, abs(oldY - newY) < 0.5 { return }
                        DispatchQueue.main.async {
                            self?.onOffsetActivity()
                        }
                    }
                    return
                }
                walker = view.superview
            }
            // List's UIScrollView may not be in the hierarchy on the first pass — retry briefly.
            attachAttempts += 1
            guard attachAttempts < 8 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.findAndAttach()
            }
        }

        func tearDown() {
            observation?.invalidate()
            observation = nil
            observed = nil
        }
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
    /// Hub flips this false while the list is scrolling — pauses TimelineView without remounting.
    var animates: Bool = true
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
                               motion: motion,
                               animates: animates)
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
