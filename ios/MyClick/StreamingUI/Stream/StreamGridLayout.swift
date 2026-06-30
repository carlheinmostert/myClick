import UIKit

// MARK: - StreamGridLayout — the custom UICollectionViewLayout that rides ONE scalar (Stream grid rebuild, Slice 1)
//
// The whole-zoom-range layout for the `UICollectionView`-backed Stream (behind the dev flag, default OFF). It is
// the slice that KILLS THE THERMAL BUG: a continuous pinch grows / shrinks the cells and re-flows the columns as
// pure FRAME MATH, with the cell hosting ONE cached <=1024px bitmap that the GPU rescales — no SwiftUI grid
// rebuild, no image re-decode, per pinch tick.
//
// ONE INPUT — `rungPosition` (the caller sets it from `model.visibleRungPosition` every pinch tick, then calls
// `invalidateLayout()`). EVERYTHING the layout computes reads the SAME `StreamLayoutEstimate` functions the
// Timeline Spine reads, off that one scalar, so layout and spine stay 1:1 (no new desync — the whole reason the
// spine estimate was factored out):
//   - FEED level (rungPosition < 1, ~one big photo per column): a single full-width 4:3 cell per row.
//   - ZOOMED (rungPosition >= 1): the feed re-grains into bucket SECTIONS, each a header line above a wrapped
//     grid of `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` square thumbs, `columns(...)` across.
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

    /// Whether the LAST-APPLIED snapshot was the Feed-floor section shape (one `.feed` section of 1-up big
    /// photos) vs the zoomed grid shape (bucket sections of square thumbs). The caller sets this from
    /// `model.isFeedLevel` AT THE MOMENT it applies a snapshot — the SAME committed level that decided the
    /// section shape the data source now vends. The layout reads THIS (not the per-tick `rungPosition`) to pick
    /// the feed-vs-grid block so the zone can NEVER lead the applied sections: during a re-grain the pinch path
    /// bumps `rungPosition` every tick, but the zone only flips once the snapshot it matches has been applied, so
    /// `prepare()` always lays out the shape the data source is actually vending. `rungPosition` stays the SOLE
    /// SIZING input (cell edge / columns / feed-cell shape); this is purely the structural zone selector.
    var appliedIsFeedZone: Bool = true {
        didSet { if oldValue != appliedIsFeedZone { invalidateLayout() } }
    }

    /// True when the layout lays out the FEED zone (1-up big photos, one section) vs the ZOOMED grid zone (bucket
    /// sections). Reflects the LAST-APPLIED section shape (`appliedIsFeedZone`), not the per-tick `rungPosition`,
    /// so the zone the layout (and the cell body, which reads this for its 1-up-vs-thumb chrome) uses always
    /// agrees with the sections the data source is currently vending — even mid-pinch, before a re-grain's new
    /// snapshot has been applied.
    var isFeedZone: Bool { appliedIsFeedZone }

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
    /// Section-header attributes keyed by section index. Empty in the Feed zone (no headers there).
    private var headerAttributes: [Int: UICollectionViewLayoutAttributes] = [:]
    /// The total content size computed in `prepare()` — width is the collection view's width, height grows down
    /// the laid-out sections.
    private var computedContentSize: CGSize = .zero

    /// The supplementary-view kind the bucket headers register under. Public so the representable's registration
    /// uses the SAME string (a mismatch would silently drop every header).
    static let headerKind = "stream-grid-bucket-header"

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
        super.prepare()
        itemAttributes.removeAll(keepingCapacity: true)
        headerAttributes.removeAll(keepingCapacity: true)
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

        if isFeedZone {
            prepareFeedZone(itemCounts: itemCounts, feedWidth: feedWidth, hInset: hInset, width: width)
        } else {
            prepareGridZone(itemCounts: itemCounts, feedWidth: feedWidth, hInset: hInset, width: width)
        }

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

    /// FEED zone (rungPosition < 1) — full-width 4:3 cells, one per row, the same 1-up frame the eager
    /// `BigPhotoRow` renders. The cell HEIGHT is the column width / (4:3) so a width change just re-flows; the
    /// 12pt row gap matches the eager feed.
    ///
    /// DESYNC-PROOF (the overlap-bug fix): this lays out EVERY section + item the data source currently vends as
    /// one flat vertical run, NOT just section 0. The committed Feed snapshot is a single `.feed` section, so at
    /// rest this iterates exactly that one section — byte-identical to before. But a grid→feed transition flips
    /// `appliedIsFeedZone` to FEED the instant `rebuildSnapshot` commits the new snapshot, and the diffable
    /// `apply(...)` is ASYNCHRONOUS — so for one runloop tick the layout is in the Feed zone while the data
    /// source STILL vends the OLD multi-bucket sections. The previous "section 0 only" code left every item in
    /// sections >= 1 with NO attribute; they fell back to the origin and piled up (the overlap). Iterating all
    /// vended sections here guarantees every vended item gets a feed attribute through that window, so nothing
    /// can ever fall back to the origin. (`prepareGridZone` already iterates all sections — this makes the feed
    /// block equally exhaustive, the symmetric guarantee.)
    private func prepareFeedZone(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let rowSpacing: CGFloat = 12
        let cellHeight = feedWidth * 3.0 / 4.0   // 4:3 photo, height from the column width
        var y = topInset
        var laidOutAny = false
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                let indexPath = IndexPath(item: item, section: section)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: hInset, y: y, width: feedWidth, height: cellHeight)
                itemAttributes[indexPath] = attrs
                y += cellHeight + rowSpacing
                laidOutAny = true
            }
        }
        if laidOutAny { y -= rowSpacing }     // no trailing gap after the last row
        let bottomInset: CGFloat = 80        // clearance for the floating pill, as the eager feed reserves
        computedContentSize = CGSize(width: width, height: y + bottomInset)
    }

    /// ZOOMED grid zone (rungPosition >= 1) — bucket SECTIONS, each a one-line header above a wrapped grid of
    /// square thumbs. The cell edge + the column count come STRAIGHT from `StreamLayoutEstimate` (the spine's
    /// source of truth) off `rungPosition`, so as the pinch coarsens the cells shrink and MORE columns fit, with
    /// the spine's per-mark height estimate matching this block 1:1. Header height is the estimate's too.
    private func prepareGridZone(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let cellEdge = StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth)
        let columns = max(1, StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: rungPosition))
        let spacing = StreamLayoutEstimate.cellSpacing
        let headerH = StreamLayoutEstimate.headerHeight
        let headerGap = StreamLayoutEstimate.headerToGridSpacing
        let sectionGap: CGFloat = 12   // matches the eager LazyVStack's inter-block spacing

        var y = topInset
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            // The bucket header (one line) — pinned to the leading gutter, full content width.
            let headerPath = IndexPath(item: 0, section: section)
            let header = UICollectionViewLayoutAttributes(
                forSupplementaryViewOfKind: Self.headerKind, with: headerPath)
            header.frame = CGRect(x: hInset, y: y, width: feedWidth, height: headerH)
            headerAttributes[section] = header
            y += headerH + headerGap

            // The wrapped grid: `ceil(count / columns)` rows of `cellEdge` square thumbs, `spacing` apart. The
            // SAME wrap `StreamLayoutEstimate.blockHeight` assumes, so the block measures exactly its estimate.
            for item in 0..<count {
                let row = item / columns
                let col = item % columns
                let x = hInset + CGFloat(col) * (cellEdge + spacing)
                let cellY = y + CGFloat(row) * (cellEdge + spacing)
                let indexPath = IndexPath(item: item, section: section)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: x, y: cellY, width: cellEdge, height: cellEdge)
                itemAttributes[indexPath] = attrs
            }
            let rows = count > 0 ? Int((Double(count) / Double(columns)).rounded(.up)) : 0
            let gridHeight = rows > 0
                ? CGFloat(rows) * cellEdge + CGFloat(rows - 1) * spacing
                : 0
            y += gridHeight
            y += sectionGap
        }
        if !itemCounts.isEmpty { y -= sectionGap }   // no trailing gap after the last section
        let bottomInset: CGFloat = 80
        computedContentSize = CGSize(width: width, height: y + bottomInset)
    }

    // MARK: Attribute lookups

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var result: [UICollectionViewLayoutAttributes] = []
        for attrs in itemAttributes.values where attrs.frame.intersects(rect) {
            result.append(attrs)
        }
        for attrs in headerAttributes.values where attrs.frame.intersects(rect) {
            result.append(attrs)
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        itemAttributes[indexPath]
    }

    override func layoutAttributesForSupplementaryView(
        ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard elementKind == Self.headerKind else { return nil }
        return headerAttributes[indexPath.section]
    }
}
