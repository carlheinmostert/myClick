import UIKit
import QuartzCore

// MARK: - StreamGridLayout — the custom UICollectionViewLayout that rides ONE scalar (Stream grid rebuild, Slice 1)
//
// The whole-zoom-range layout for the `UICollectionView`-backed Stream — which is the Stream's only render path
// for photos (the dev flag it was built behind is gone; see `StreamView.useGridFeed`). It is
// the slice that KILLS THE THERMAL BUG: a continuous pinch grows / shrinks the cells and re-flows the columns as
// pure FRAME MATH, with the cell hosting ONE cached <=1024px bitmap that the GPU rescales — no SwiftUI grid
// rebuild, no image re-decode, per pinch tick.
//
// ONE INPUT — `rungPosition` (the caller sets it from `model.visibleRungPosition` every pinch tick, then calls
// `invalidateLayout()`). EVERYTHING the layout computes reads the SAME `StreamLayoutEstimate` functions the
// Timeline Spine reads, off that one scalar, so layout and spine stay 1:1 (no new desync — the whole reason the
// spine estimate was factored out):
//   - ONE CONTINUOUS FLOW-IN over the WHOLE range (X59, Carl 2026-07-13): hard 1:1 SQUARE cells of edge
//     `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)`, laid contiguously and wrapped at
//     `StreamLayoutEstimate.itemsPerRow(...)` — no bucket sections, no header lines, no per-bucket gaps. There is
//     NO feed-vs-zoomed layout split and NO true-aspect cell at any column count: the Feed floor is simply the
//     flow-in at its widest, where `itemsPerRow` is 1 and the lone square fills the content width. Bucket
//     boundaries do not drive the layout; they stay available as cluster counts for the spine ticks + scrub label
//     (see `StreamBucketBoundaries`).
//
// SWAPPABLE FALLBACK (design note — do NOT build now): if device thermals/FPS later disappoint, the measured
// fallback animates between two compositional FLOW layouts on rung crossings + a per-cell transform. Keeping
// `rungPosition` as the SOLE zoom input (this layout reads nothing else) is what keeps that swap a drop-in: the
// caller would just hand the same scalar to the flow-pair driver instead of this custom layout.
//
// PRIVACY: pure geometry. No protocol, no RPC, no Supabase, no persistence. It positions cells the data source
// already vends; it never sees a frame or a key.
final class StreamGridLayout: UICollectionViewLayout {

    // MARK: The single zoom input + the section model the layout lays out

    /// THE ONE ZOOM SCALAR — the continuous `model.visibleRungPosition` (0.0 = the Feed floor / 1-up; >= 1 = the
    /// grid zone). The caller sets it each pinch tick and calls `invalidateLayout()`; every frame the layout
    /// computes reads off THIS via `StreamLayoutEstimate`, so the cells grow / shrink + the columns re-flow
    /// smoothly under the fingers. Read by the spine estimate too, so the two never desync.
    var rungPosition: CGFloat = 0 {
        didSet { if oldValue != rungPosition { invalidateLayout() } }
    }

    /// Whether the LAST-APPLIED snapshot was committed at the Feed floor. The caller sets this from
    /// `model.isFeedLevel` AT THE MOMENT it applies a snapshot — the SAME committed level the data source vended
    /// against. Since X59 the layout no longer BRANCHES on it: `prepare()` runs the one continuous flow-in at
    /// every zoom, so there is no feed-vs-grid block left to pick and no way for the zone to lead the applied
    /// sections. It survives as the zone MIRROR the callers set (and `isFeedZone` reads), and its `didSet` still
    /// earns its keep as an invalidation trigger — a level flip arriving without a `rungPosition` change still
    /// needs a re-layout. `rungPosition` is the SOLE sizing input (cell edge + the row break).
    var appliedIsFeedZone: Bool = true {
        didSet { if oldValue != appliedIsFeedZone { invalidateLayout() } }
    }

    /// Mirrors the LAST-APPLIED zone (`appliedIsFeedZone`), not the per-tick `rungPosition`, so a reader asking
    /// "is this the Feed floor?" gets an answer that agrees with the sections the data source is actually vending
    /// — even mid-pinch, before a re-grain's new snapshot has been applied. It SELECTS nothing: since X59 both
    /// zones lay out through the same flow-in.
    var isFeedZone: Bool { appliedIsFeedZone }

    /// DEPRECATED as a layout input — retained only so existing call sites that set it still compile (exactly as
    /// `sectionItemCounts` below is). A closure mapping an `IndexPath` to the photo's `width / height`, installed
    /// by `StreamGridView`'s `installAspectProvider()`. The layout no longer READS it: X59 replaced the
    /// true-aspect feed 1-up + the 2-column masonry with the one continuous flow-in, which lays hard 1:1 SQUARES
    /// at EVERY column count, so no per-photo aspect is consulted anywhere. Setting it is a no-op beyond storage.
    /// PRIVACY (unchanged, and moot while unread): the aspect rides ONLY in the local encrypted display-cache
    /// sidecar — never synced, never sent to the relay, never EXIF/XMP; the server never sees photo dimensions.
    var aspectProvider: ((IndexPath) -> CGFloat?)?

    /// DEPRECATED as a layout input — retained only so existing call sites that set it still compile. The layout
    /// no longer READS this in `prepare()`: per-section item counts now come STRAIGHT from the data source
    /// (`collectionView.numberOfItems(inSection:)`), which is the single source of truth for what is vended, so
    /// the layout can never lay out a section/count structure that disagrees with the data source (the overlap
    /// bug: a vended item with no computed attribute fell back to the origin and piled up). Setting it is a no-op
    /// beyond storage.
    var sectionItemCounts: [Int] = []

    // MARK: Computed frames (rebuilt each `prepare`)

    /// Cell attributes keyed by IndexPath, rebuilt every `prepare()`. A flat dictionary keeps `layoutAttributes
    /// ForItem` O(1); `layoutAttributesForElements(in:)` filters by intersection (fine for the Stream's page-ish
    /// counts — a later optimisation could bucket by row if a very deep feed ever needs it).
    private var itemAttributes: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    /// Per-SECTION union of the laid-out cell frames (cells only — headers excluded), rebuilt every `prepare()`.
    /// The scroll-tick spine publish (`publishVisibleBlocks`, #608) reads THIS instead of querying
    /// `layoutAttributesForItem` for every item in every section on every `scrollViewDidScroll` frame — the
    /// per-frame cost drops from O(all items) to O(sections). `.null` for an empty section (union identity).
    private var sectionUnionRects: [CGRect] = []
    /// The total content size computed in `prepare()` — width is the collection view's width, height grows down
    /// the one continuous run.
    private var computedContentSize: CGSize = .zero

    // MARK: Layout contract

    override var collectionViewContentSize: CGSize { computedContentSize }

    /// A bounds-width change (rotation / split) must re-flow: the cell-size ramp and the column count both read
    /// `feedWidth`, so a different width yields different frames. (A pure scroll — same width — does not.)
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }

    /// THE LAYOUT IS AUTHORITATIVE OVER CELL SELF-SIZING. `UIHostingConfiguration` cells self-size to their
    /// SwiftUI content's intrinsic size and, by default, a cell whose preferred (content-fitting) size differs
    /// from its attribute frame triggers a layout invalidation that lets the CONTENT size win over our computed
    /// frame — which would let the hosted body (its `.aspectRatio`) override the exact 4:3 / square frame this
    /// layout computes, a second class of the overlap/mixed-size bug. Returning FALSE here pins OUR computed
    /// frame as the source of truth: a cell's self-measured preferred size never invalidates the layout, so the
    /// cell always renders at the attribute frame and can never self-size past it.
    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes) -> Bool {
        false   // never let a cell's self-sized preferred size invalidate + override our computed frame
    }

    override func prepare() {
        #if DEBUG || MYCLICK_DEVELOPER
        let _probeT0 = StreamScrollPerfProbe.shared.isActive ? CACurrentMediaTime() : nil
        defer { if let t = _probeT0 { StreamScrollPerfProbe.shared.recordPrepare(ms: (CACurrentMediaTime() - t) * 1000) } }
        #endif
        super.prepare()
        itemAttributes.removeAll(keepingCapacity: true)
        sectionUnionRects.removeAll(keepingCapacity: true)
        guard let collectionView else { computedContentSize = .zero; return }

        // The feed content WIDTH the cell ramp + column count read — the collection view's width minus the same
        // horizontal gutters the eager grid uses (`StreamView.contentHPadding` each side), so the new grid lines
        // up edge-for-edge with the wave's.
        let hInset = StreamView.contentHPadding
        let width = collectionView.bounds.width
        let feedWidth = max(0, width - hInset * 2)

        // Read the section / item structure STRAIGHT from the data source — the single source of truth for what
        // is vended right now — so the laid-out attributes ALWAYS cover exactly the items the data source will
        // ask for. This is what makes the layout incapable of desyncing: `sectionItemCounts` (an external array
        // pushed on a different cadence than the snapshot apply) is no longer read, so there is no path where a
        // vended item lacks an attribute and falls back to the origin (the overlap bug).
        let sectionCount = collectionView.numberOfSections
        let itemCounts = (0..<sectionCount).map { collectionView.numberOfItems(inSection: $0) }

        // X59 (continuous flow-in + snap, Carl 2026-07-13): ONE continuous flow-in layout across the WHOLE zoom
        // range — square thumbs of the continuous `cellSize` ramp laid out CONTIGUOUSLY, so as you pinch the photos
        // shrink and the next ones SLIDE IN from the trailing edge (no centred-1up black margins, no per-column
        // step — the column count is continuous). The pinch handler snaps to a whole-column grid on release. This is
        // the ONLY layout block: the old feed-1up / masonry / justified-square split it superseded was carried dead
        // below it for reference and has now been deleted, so nothing here branches on zone.
        prepareFlowIn(itemCounts: itemCounts, feedWidth: feedWidth, hInset: hInset, width: width)

        // Fold the just-computed frames into the per-section unions (#608). Done ONCE per `prepare()` — a
        // layout pass — so the per-scroll-frame reader (`sectionRect(at:)`) is a plain array lookup. Derived
        // FROM `itemAttributes` itself, so it can never drift from the frames actually vended.
        var unions = [CGRect](repeating: .null, count: sectionCount)
        for (path, attrs) in itemAttributes where unions.indices.contains(path.section) {
            unions[path.section] = unions[path.section].union(attrs.frame)
        }
        sectionUnionRects = unions

        // DEBUG fail-loud: every item the data source vends MUST have a computed attribute. If this ever trips,
        // the layout's section/zone derivation has drifted from what the data source vends — exactly the class of
        // desync the overlap bug came from — and we want it to fail at the source, not silently pile cells up.
        assert({
            for section in 0..<sectionCount {
                for item in 0..<itemCounts[section] {
                    if itemAttributes[IndexPath(item: item, section: section)] == nil { return false }
                }
            }
            return true
        }(), "StreamGridLayout vended an item with no attribute — section/zone desync (overlap-bug guard)")
    }

    /// X59 CONTINUOUS FLOW-IN (Carl 2026-07-13) — the single grid-zoom layout across the WHOLE range. Square thumbs
    /// of edge `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` (the SAME continuous size ramp the size
    /// axis already rides, so the zoom stays as smooth as the 1-up shrink Carl signed off) are laid CONTIGUOUSLY
    /// left-to-right at `pitch = cellEdge + spacing`. A row wraps when the next thumb would START past the content
    /// edge; the LAST thumb on a row runs past `feedWidth` and is clipped by the collection view's bounds — so as
    /// you pinch OUT the thumbs shrink and the next photo SLIDES IN from the right (no black margins, no per-column
    /// step, the column count is continuous). Because `cellEdge == cellSize` and `continuousColumns ==
    /// (feedWidth+spacing)/(cellSize+spacing)`, a rung position whose `continuousColumns` is a whole number K lands
    /// EXACTLY K full thumbs across with a clean right edge — which is what the pinch handler snaps to on release.
    /// `computedContentSize.width` stays the collection view width, so the clipped trailing thumb never adds
    /// horizontal scroll. Overlap-free by construction (a plain contiguous grid — no LERP through occupied cells).
    private func prepareFlowIn(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let spacing = StreamLayoutEstimate.cellSpacing
        let cellEdge = max(1, StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth))
        let pitch = cellEdge + spacing
        // The row break is `StreamLayoutEstimate.itemsPerRow` — the closed form of the `x >= feedWidth - 0.5` walk
        // this loop used to inline. Read from there so the spine, which partitions its marks one-per-ROW off the
        // same call (AF59), cannot drift from the rows actually laid out here.
        let perRow = StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: rungPosition)
        var col = 0
        var y: CGFloat = topInset
        var maxBottom: CGFloat = topInset
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                let indexPath = IndexPath(item: item, section: section)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: hInset + CGFloat(col) * pitch, y: y, width: cellEdge, height: cellEdge)
                itemAttributes[indexPath] = attrs
                maxBottom = max(maxBottom, attrs.frame.maxY)
                col += 1
                if col >= perRow { col = 0; y += cellEdge + spacing }
            }
        }
        let bottomInset: CGFloat = 80     // clearance for the floating pill, as the eager feed reserves
        computedContentSize = CGSize(width: width, height: maxBottom + bottomInset)
    }

    // MARK: Attribute lookups

    /// The union of a section's laid-out CELL frames (headers excluded), or nil for an out-of-range index or a
    /// section with no laid-out cells. O(1) — computed once per `prepare()`. The scroll-tick spine publish reads
    /// this (#608) so a 120Hz scroll never re-queries every item's attributes.
    func sectionRect(at section: Int) -> CGRect? {
        guard sectionUnionRects.indices.contains(section) else { return nil }
        let rect = sectionUnionRects[section]
        return rect.isNull ? nil : rect
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var result: [UICollectionViewLayoutAttributes] = []
        for attrs in itemAttributes.values where attrs.frame.intersects(rect) {
            result.append(attrs)
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        itemAttributes[indexPath]
    }

    // NO `layoutAttributesForSupplementaryView` override — the continuous grid vends no bucket-section headers, so
    // the base class returns nil for every supplementary kind (there is nothing to position).
}
