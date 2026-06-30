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

    /// THE PER-PHOTO ASPECT SOURCE (true-aspect crop-relax) — a closure the Coordinator installs that maps an
    /// `IndexPath` to the photo's `width / height` (resolving IndexPath -> BlobID -> the model's persisted
    /// display-cache aspect). `nil` (or a `nil` return) means the aspect is not yet known, so the cell falls back
    /// to a 1:1 SQUARE — that one cell then relayouts when its first decrypt records the aspect. ONLY read in the
    /// <=2-column zones (feed 1-up + the 2-column masonry); at >=3 columns the grid is uniform 1:1 and this is
    /// never consulted (the shipped square behaviour is byte-for-byte unchanged). PRIVACY: the aspect rides ONLY
    /// in the local encrypted display-cache sidecar — never synced, never sent to the relay, never EXIF/XMP; the
    /// server never sees photo dimensions. This is pure on-device geometry.
    var aspectProvider: ((IndexPath) -> CGFloat?)?

    /// The fallback aspect for a cell whose photo aspect is not yet known (a never-yet-decrypted photo) — 1:1, a
    /// square, exactly as the task specifies. The single cell relayouts to its true aspect the instant its first
    /// decrypt records the aspect (the model republishes `displayAspects`, `updateUIView` re-syncs, the layout
    /// invalidates).
    private static let fallbackAspect: CGFloat = 1.0

    /// Clamp an aspect to a sane band so a degenerate decode (a 1xN sliver) can't produce an absurd cell. The
    /// band is generous — taller than a 9:16 portrait, wider than a 16:9 landscape — so every real photo is
    /// faithful; only pathological values are reined in.
    private static func clampAspect(_ aspect: CGFloat) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return fallbackAspect }
        return min(max(aspect, 0.4), 2.5)
    }

    /// The (possibly-fallback) aspect for the cell at `indexPath` — the provider's value clamped, else the 1:1
    /// fallback. The single read point the <=2-column blocks use.
    private func aspect(at indexPath: IndexPath) -> CGFloat {
        guard let raw = aspectProvider?(indexPath) else { return Self.fallbackAspect }
        return Self.clampAspect(raw)
    }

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

    /// FEED zone (1-up) — full-width cells, one per row, at the photo's TRUE ASPECT (true-aspect crop-relax,
    /// Carl-approved 2-up threshold: at <=2 columns the crop is relaxed; 1-up is the <=2 floor, so NO forced
    /// 4:3 here either). The cell HEIGHT is the column width / (the photo's `width/height`), so a portrait is
    /// tall and a landscape is short — its real shape, not a 4:3 letterbox. A photo whose aspect is not yet
    /// known (never decrypted) falls back to a 1:1 SQUARE and relayouts to true-aspect the instant its first
    /// decrypt records the aspect. The 12pt row gap matches the eager feed.
    ///
    /// DESYNC-PROOF (the overlap-bug fix): this lays out EVERY section + item the data source currently vends as
    /// one flat vertical run, NOT just section 0. The committed Feed snapshot is a single `.feed` section, so at
    /// rest this iterates exactly that one section. But a grid→feed transition flips `appliedIsFeedZone` to FEED
    /// the instant `rebuildSnapshot` commits the new snapshot, and the diffable `apply(...)` is ASYNCHRONOUS — so
    /// for one runloop tick the layout is in the Feed zone while the data source STILL vends the OLD multi-bucket
    /// sections. The previous "section 0 only" code left every item in sections >= 1 with NO attribute; they fell
    /// back to the origin and piled up (the overlap). Iterating all vended sections here guarantees every vended
    /// item gets a feed attribute through that window, so nothing can ever fall back to the origin.
    private func prepareFeedZone(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let rowSpacing: CGFloat = 12
        var y = topInset
        var laidOutAny = false
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                let indexPath = IndexPath(item: item, section: section)
                // TRUE-ASPECT 1-up: height = width / aspect (aspect = w/h). Unknown aspect => 1:1 square.
                let cellHeight = feedWidth / aspect(at: indexPath)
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

    /// ZOOMED grid zone (rungPosition >= 1) — bucket SECTIONS, each a one-line header above a grid of thumbs.
    ///
    /// THE 2-UP THRESHOLD (Carl-approved, true-aspect crop-relax): the column count comes STRAIGHT from
    /// `StreamLayoutEstimate.columns(...)` off `rungPosition` (the spine's source of truth, unchanged). When that
    /// is >=3 (3-up and tighter) every thumb is a UNIFORM 1:1 SQUARE — the exact shipped behaviour, byte-for-byte
    /// (`prepareSquareGridZone`). When it is <=2 (the 2-up zone) the crop RELAXES: a 2-COLUMN MASONRY where each
    /// cell is `colWidth x (colWidth / aspect)` — the photo's real shape — placed into the currently SHORTER
    /// column so the two columns grow independently with no overlap (`prepareMasonryGridZone`). A photo whose
    /// aspect is not yet known falls back to 1:1 and relayouts on its first decrypt.
    private func prepareGridZone(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let columns = max(1, StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: rungPosition))
        if columns <= 2 {
            prepareMasonryGridZone(itemCounts: itemCounts, columns: columns,
                                   feedWidth: feedWidth, hInset: hInset, width: width)
        } else {
            prepareSquareGridZone(itemCounts: itemCounts, columns: columns,
                                  feedWidth: feedWidth, hInset: hInset, width: width)
        }
    }

    /// The >=3-column SQUARE grid — the shipped uniform-1:1 contact sheet, UNCHANGED. The cell edge comes
    /// STRAIGHT from `StreamLayoutEstimate` off `rungPosition`, so as the pinch coarsens the cells shrink and
    /// MORE columns fit, with the spine's per-mark height estimate matching this block 1:1. Header height is the
    /// estimate's too. (This is the prior `prepareGridZone` body verbatim — the flag-OFF + >=3-up path stays the
    /// wave's exact geometry.)
    private func prepareSquareGridZone(itemCounts: [Int], columns: Int, feedWidth: CGFloat,
                                       hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let cellEdge = StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth)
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

    /// The <=2-column MASONRY grid (true-aspect crop-relax). `columns` is 1 or 2 (from `StreamLayoutEstimate`).
    /// Each cell is `colWidth x (colWidth / aspect)` — the photo's REAL shape (portrait tall, landscape wide) —
    /// and each next cell is placed in the currently SHORTER column, so the columns grow to INDEPENDENT heights
    /// with NO overlap and no broken gaps. The section content height is the TALLEST column. A photo whose aspect
    /// is not yet known falls back to a 1:1 square (and relayouts on its first decrypt). At `columns == 1` it
    /// degenerates to a single full-width true-aspect column (a zoomed cousin of the feed 1-up).
    private func prepareMasonryGridZone(itemCounts: [Int], columns: Int, feedWidth: CGFloat,
                                        hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let cols = max(1, columns)
        let spacing = StreamLayoutEstimate.cellSpacing
        let headerH = StreamLayoutEstimate.headerHeight
        let headerGap = StreamLayoutEstimate.headerToGridSpacing
        let sectionGap: CGFloat = 12
        // Column width: the content width split into `cols` columns with `spacing` gutters between them.
        let colWidth = (feedWidth - CGFloat(cols - 1) * spacing) / CGFloat(cols)

        var y = topInset
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            // The bucket header (one line) — pinned to the leading gutter, full content width.
            let headerPath = IndexPath(item: 0, section: section)
            let header = UICollectionViewLayoutAttributes(
                forSupplementaryViewOfKind: Self.headerKind, with: headerPath)
            header.frame = CGRect(x: hInset, y: y, width: feedWidth, height: headerH)
            headerAttributes[section] = header
            let gridTop = y + headerH + headerGap

            // Per-section masonry: each column's running BOTTOM (relative to `gridTop`), independent heights.
            var columnBottoms = [CGFloat](repeating: 0, count: cols)
            for item in 0..<count {
                // Place into the currently SHORTEST column (ties go to the leftmost — `firstIndex(of: min)`).
                let shortest = columnBottoms.firstIndex(of: columnBottoms.min() ?? 0) ?? 0
                let indexPath = IndexPath(item: item, section: section)
                let cellHeight = colWidth / aspect(at: indexPath)   // unknown aspect => 1:1 square
                let x = hInset + CGFloat(shortest) * (colWidth + spacing)
                let cellY = gridTop + columnBottoms[shortest]
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: x, y: cellY, width: colWidth, height: cellHeight)
                itemAttributes[indexPath] = attrs
                // Advance this column's bottom past the cell + a gap (the gap is trimmed by being a "bottom").
                columnBottoms[shortest] += cellHeight + spacing
            }
            // The section's grid height is the TALLEST column (drop its trailing gap).
            let tallest = (columnBottoms.max() ?? 0)
            let gridHeight = tallest > 0 ? tallest - spacing : 0
            y = gridTop + max(0, gridHeight)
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
