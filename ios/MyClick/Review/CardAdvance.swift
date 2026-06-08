// MyClick/Review/CardAdvance.swift
import SwiftUI
import CoreGraphics

/// A small, in-memory cache of obscured THUMBNAILS for the Exposé scrubber strip + its floating
/// preview (FIX 1: scrubber lag). The expensive feathered `SegmentationObscurer` blur (via
/// `queue.obscured`) was being re-run for EVERY thumbnail on EVERY scrub frame, which dropped frames
/// and made the floating preview trail the finger by ~3 photos. This caches the rendered, DOWNSCALED
/// thumbnail keyed by item id + its blur set (the exact inputs to the obscured render — see
/// `ObscuredCacheKey` in ReviewView), so a scrub frame is pure already-rendered image moves with NO
/// Core Image work. Mirrors the build-33 obscured-cache pattern, just downscaled and keyed per item.
///
/// A class (reference type) so SwiftUI body re-evaluations during the drag don't rebuild the store;
/// the strip holds ONE via `@StateObject`. Entries are dropped for items no longer in the tray so the
/// cache can't grow unbounded across a long review session.
final class ScrubThumbnailCache {
    /// Cache identity for one thumbnail: the item, plus its blur set (a toggle / manual add / move /
    /// remove changes `blurRects` and must invalidate the cached image; a pure scrub does not).
    private struct Key: Equatable {
        let id: UUID
        let blurRects: [CGRect]
    }
    private var images: [UUID: (key: Key, image: Image)] = [:]

    /// Longest side of the cached thumbnail bitmap. The strip thumbs are ~56pt and the floating
    /// preview ~120pt at up to ~3x screen scale, so ~360px is plenty and keeps each entry tiny.
    private static let maxDimension = 360

    /// The cached obscured thumbnail for `item`, rendering (and caching) it once on a miss. `render`
    /// supplies the full-res obscured CGImage (i.e. `queue.obscured`); it is called ONLY on a miss —
    /// never per scrub frame once warm. Returns nil only if the obscured render itself fails.
    func thumbnail(for item: ReviewItem, render: (ReviewItem) -> CGImage?) -> Image? {
        let key = Key(id: item.id, blurRects: item.blurRects)
        if let hit = images[item.id], hit.key == key { return hit.image }
        guard let full = render(item) else { return nil }
        let thumb = Self.downscale(full, maxDimension: Self.maxDimension)
        let image = Image(decorative: thumb, scale: 1, orientation: .up)
        images[item.id] = (key, image)
        return image
    }

    /// Drop cached entries for items no longer present, so the cache tracks the live tray.
    func prune(toItemIDs ids: Set<UUID>) {
        images = images.filter { ids.contains($0.key) }
    }

    /// Downscale so the longest side is at most `maxDimension`, preserving aspect. Returns the
    /// original if it is already small enough or if the downscale context can't be made (the strip
    /// then renders the full image — correct, just heavier; never wrong).
    private static func downscale(_ image: CGImage, maxDimension: Int) -> CGImage {
        let w = image.width, h = image.height
        let longest = max(w, h)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = CGFloat(maxDimension) / CGFloat(longest)
        let tw = max(1, Int((CGFloat(w) * scale).rounded()))
        let th = max(1, Int((CGFloat(h) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .low   // a thumbnail; speed over fidelity
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? image
    }
}

/// `@StateObject` holder for the `ScrubThumbnailCache` (FIX 1). The cache itself is a pure store that
/// never publishes (re-rendering during a scrub is driven by `scrubIndex`/`scrubX` @State, not by the
/// cache), so this box exists only to give the strip a single, body-stable instance via `@StateObject`
/// — it deliberately sends NO `objectWillChange`, so filling the cache never forces a re-render.
final class ScrubThumbnailCacheBox: ObservableObject {
    let cache = ScrubThumbnailCache()
}

/// The behind-the-card treatment. Deck shows receding dimmed cards behind the focus card; Exposé
/// puts nothing here (its scrubber lives in ReviewView via `UpcomingStrip`, so the photo can never
/// cover it and the style toggle can never overlap it).
struct CardStackBackground: View {
    let style: CardAdvanceStyle
    let upcoming: [ReviewItem]          // the items OTHER than the current one (CHANGE 2: index-based)
    let render: (ReviewItem) -> Image?  // obscured thumbnail renderer

    var body: some View {
        switch style {
        case .deck:   deck
        case .expose: EmptyView()
        }
    }

    // Deck: a couple of receding, dimmed cards behind the focus card.
    private var deck: some View {
        ZStack {
            ForEach(Array(upcoming.prefix(2).enumerated().reversed()), id: \.element.id) { i, item in
                let depth = CGFloat(i + 1)
                RoundedRectangle(cornerRadius: 16)
                    .fill(.white.opacity(0.06))
                    .overlay { render(item)?.resizable().scaledToFit().opacity(0.25) }
                    .scaleEffect(1 - depth * 0.04)
                    .offset(y: depth * 14)
            }
        }
    }
}

/// Exposé: the bottom carousel, a FIT-TO-WIDTH SCRUBBER (CHANGE 1). It shows EVERY item still in the
/// tray on screen at once — the thumb size shrinks as the count grows (see `ScrubberLayout.thumbWidth`),
/// so the strip is ALWAYS bounded to the screen width and can never push the Save/Undo side controls
/// off-screen, even at 20+ items (the bug this fixes). No ScrollView.
///
/// SCRUB FOCUS (build 38): the per-thumb Dock fisheye is GONE — it was slow/jarring and the popped
/// thumb was too small to read. Instead, while scrubbing, ONE large floating preview (~`previewSize`pt)
/// of the photo under the finger floats ABOVE the strip, tracking the finger's x 1:1 (clamped to stay
/// on-screen). It is bound DIRECTLY to the live scrub (no spring/animation), so it tracks the finger
/// instantly instead of lagging behind a per-frame spring. The strip thumbnails themselves stay at
/// their resting FIT size (no scale-up, no fisheye); at rest the current item is ringed in
/// white (issue #135 — no coral anywhere). The preview disappears on drag end.
///
/// FIX 1 (scrubber lag) — DECOUPLE the live preview from the heavy current-card swap:
///  - Both the strip thumbs AND the floating preview render from `ScrubThumbnailCache` (cached,
///    downscaled obscured thumbnails keyed by item id + blur set). A scrub frame is therefore pure
///    already-rendered image moves — NO `SegmentationObscurer` / Core Image work per frame.
///  - During the drag we DO NOT call `onScrub` (which would `queue.jumpTo` and swap the expensive
///    current card every frame, dropping frames so the preview trailed ~3 photos behind the finger).
///    We only track a LOCAL `scrubIndex`/`scrubX` and float the cheap cached preview 1:1 with the
///    finger (instant).
///  - We COMMIT `onScrub(scrubIndex)` ONCE, on drag END (finger up) — so the heavy card swap happens
///    a single time, not per frame. A tap (minimumDistance 0, no movement) sets `scrubIndex` in its
///    one `onChanged` and commits the same way on release, so a tap still jumps.
/// Net: the preview keeps up with the finger; the big card jumps once on release. It never reorders
/// the tray. Pinned at the very bottom of the screen; Discard floats above it.
struct UpcomingStrip: View {
    let items: [ReviewItem]
    let currentIndex: Int
    let availableWidth: CGFloat          // the strip's usable width (from a GeometryReader in ReviewView)
    /// Supplies the full-res obscured CGImage for an item (i.e. `queue.obscured`). Called ONLY on a
    /// thumbnail-cache miss (item first seen, or its blur set changed) — never per scrub frame.
    let obscured: (ReviewItem) -> CGImage?
    let onScrub: (Int) -> Void

    /// Downscaled obscured-thumbnail cache shared by the strip thumbs and the floating preview, so
    /// neither re-runs the feathered blur during a scrub (FIX 1). Owned here so it survives body
    /// re-evaluations through the drag.
    @StateObject private var thumbnails = ScrubThumbnailCacheBox()

    /// The index the finger is currently over while scrubbing; nil at rest. Drives the floating
    /// preview AND is the value committed (once) to `onScrub` on drag end (FIX 1).
    @State private var scrubIndex: Int? = nil
    /// The finger's live x (strip coordinate space) while scrubbing; positions the floating preview.
    @State private var scrubX: CGFloat = 0

    // The strip's resting height. The floating preview lifts ABOVE this band (negative y), so the band
    // must NOT clip its children — see `.clipped(false)`-equivalent (no clipShape applied to the band).
    private static let bandHeight: CGFloat = 64
    /// Side length of the single large floating scrub preview. Device-tunable.
    private static let previewSize: CGFloat = 120
    /// Gap between the top of the strip band and the bottom of the floating preview.
    private static let previewLift: CGFloat = 18

    private var thumb: CGFloat { ScrubberLayout.thumbWidth(forCount: items.count, availableWidth: availableWidth) }

    /// The cached obscured thumbnail for `item` (FIX 1). On a miss it renders once via `obscured`
    /// then caches the downscaled result; on a hit (the common case during a scrub) it is a dictionary
    /// lookup with zero Core Image work.
    private func thumbImage(_ item: ReviewItem) -> Image? {
        thumbnails.cache.thumbnail(for: item, render: obscured)
    }

    var body: some View {
        // CENTRE-positioned layout (no HStack, no ScrollView): each thumb sits at its computed centre
        // (ScrubberLayout.centreX) so the row is ALWAYS bounded to availableWidth and can never grow
        // past the screen and shove the Save/Undo side controls off (CHANGE 1 fix). At saturation the
        // centre pitch falls below the thumb width, so thumbs overlap slightly instead of overflowing.
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let isCurrent = i == currentIndex
                let cx = ScrubberLayout.centreX(i, count: items.count, availableWidth: availableWidth)
                // Thumbnails stay at their RESTING fit size — no scale-up, no fisheye (build 38). The
                // current item is ringed in white; everything else rests dimmer. Rendered from
                // the cached obscured thumbnail (FIX 1), so the strip never re-blurs during a scrub.
                // No coral anywhere (issue #135): the selected ring is white, not coral.
                thumbImage(item)?.resizable().scaledToFill()
                    .frame(width: thumb, height: thumb)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white, lineWidth: isCurrent ? 3 : 0)
                    }
                    .opacity(isCurrent ? 1 : 0.7)
                    .position(x: cx, y: Self.bandHeight / 2)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.bandHeight)
        .contentShape(Rectangle())
        // ONE large floating preview of the focused photo, ABOVE the strip near the finger's x (build
        // 38). Bound DIRECTLY to scrubIndex/scrubX with NO animation, so it tracks the finger 1:1
        // (snappy + legible) instead of bouncing tiny thumbs. Clamped to stay on-screen; gone at rest.
        .overlay(alignment: .topLeading) { floatingPreview }
        // Keep the thumbnail cache in step with the live tray so it can't grow unbounded across a
        // long review session (FIX 1). Pruning on the id-set is cheap and runs only when the tray
        // membership actually changes.
        .onChange(of: items.map(\.id)) { _, ids in thumbnails.cache.prune(toItemIDs: Set(ids)) }
        // Scrub (FIX 1 — DECOUPLED): the finger only drives the LOCAL `scrubIndex`/`scrubX`, which
        // floats the CHEAP cached preview 1:1 (no `onScrub`, so no per-frame `queue.jumpTo` and no
        // heavy current-card swap that made the preview lag). The big card jump is committed ONCE on
        // release. minimumDistance 0 so a tap (one onChanged, then onEnded) also jumps.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    scrubIndex = ScrubberLayout.index(forX: value.location.x, count: items.count, availableWidth: availableWidth)
                    scrubX = value.location.x
                }
                .onEnded { _ in
                    if let idx = scrubIndex { onScrub(idx) }   // commit the heavy card swap ONCE, on finger up
                    scrubIndex = nil
                }
        )
    }

    /// The single large floating preview shown only while scrubbing. Positioned above the band with its
    /// horizontal centre at the finger's x, clamped so it never runs off either edge of the strip.
    @ViewBuilder private var floatingPreview: some View {
        // Reads the SAME cached thumbnail as the strip (FIX 1): the preview is a pure already-rendered
        // image move tracking the finger, never a per-frame blur.
        if let idx = scrubIndex, items.indices.contains(idx), let img = thumbImage(items[idx]) {
            let half = Self.previewSize / 2
            // Clamp the preview's CENTRE x so the box stays fully on-screen within [half, width-half].
            let cx = min(max(half, scrubX), availableWidth - half)
            img.resizable().scaledToFill()
                .frame(width: Self.previewSize, height: Self.previewSize)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    // No coral anywhere (issue #135): the scrub preview ring matches the strip's white ring.
                    RoundedRectangle(cornerRadius: 12).stroke(Color.white, lineWidth: 3)
                }
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                // topLeading anchor: x = clamped centre minus half; y lifts the whole box above the band.
                .offset(x: cx - half, y: -(Self.previewSize + Self.previewLift))
                .allowsHitTesting(false)
        }
    }
}
