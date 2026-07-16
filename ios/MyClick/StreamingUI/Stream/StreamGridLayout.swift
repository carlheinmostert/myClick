import UIKit
import QuartzCore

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
//   - FEED level (rungPosition < 1, ~one big photo per column): a single full-width true-aspect cell per row.
//   - ZOOMED (rungPosition >= 1): the feed lays out as ONE CONTINUOUS RUN of thumbs — no bucket sections, no
//     header lines, no per-bucket gaps — `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` square,
//     `columns(...)` across. Bucket boundaries no longer drive the layout; they stay available as cluster counts
//     for the spine ticks + scrub label (see `StreamBucketBoundaries`).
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
        // step — the column count is continuous). The pinch handler snaps to a whole-column grid on release. The old
        // feed-1up / masonry / justified-square split (`prepareFeedZone` / `prepareGridZone`) is SUPERSEDED by this
        // and retained below only for reference while the flow-in feel is tuned.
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
        // CONTINUOUS 1-up SHRINK (X59 — the pinch dead-zone fix): the single feed photo is no longer pinned at the
        // full `feedWidth` regardless of the pinch. Its width rides the SAME continuous `cellSize` ramp the grid
        // reads, so from the Feed floor (pos 0 => exactly `feedWidth`, unchanged at rest) it shrinks SMOOTHLY as you
        // pinch out and reaches the 2-column cell width `(feedWidth - spacing)/2` EXACTLY where `continuousColumns`
        // crosses 2 — so the 1-up flows seamlessly into the 2-up masonry with no static hold and no width jump. The
        // photo is CENTRED in the content width (growing side margins) as it shrinks, like Apple Photos' 1-up.
        let oneUpWidth = min(feedWidth,
                             StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth))
        let xInset = hInset + max(0, (feedWidth - oneUpWidth) / 2)
        var y = topInset
        var laidOutAny = false
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                let indexPath = IndexPath(item: item, section: section)
                // TRUE-ASPECT 1-up: height = width / aspect (aspect = w/h). Unknown aspect => 1:1 square.
                let cellHeight = oneUpWidth / aspect(at: indexPath)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: xInset, y: y, width: oneUpWidth, height: cellHeight)
                itemAttributes[indexPath] = attrs
                y += cellHeight + rowSpacing
                laidOutAny = true
            }
        }
        if laidOutAny { y -= rowSpacing }     // no trailing gap after the last row
        let bottomInset: CGFloat = 80        // clearance for the floating pill, as the eager feed reserves
        computedContentSize = CGSize(width: width, height: y + bottomInset)
    }

    /// ZOOMED grid zone (rungPosition >= 1) — ONE continuous run of thumbs (no bucket sections, no headers).
    ///
    /// THE 2-UP THRESHOLD (Carl-approved, true-aspect crop-relax): the column count comes STRAIGHT from
    /// `StreamLayoutEstimate.columns(...)` off `rungPosition` (the spine's source of truth, unchanged). When that
    /// is >=3 (3-up and tighter) every thumb is a UNIFORM 1:1 SQUARE laid out as a CONTINUOUS COLUMN-COUNT BLEND
    /// (`prepareInterpolatedSquareZone`) so the column count no longer steps under a pinch. When it is <=2 (the
    /// 2-up zone) the crop RELAXES: a 2-COLUMN MASONRY where each cell is `colWidth x (colWidth / aspect)` — the
    /// photo's real shape — placed into the currently SHORTER column so the two columns grow independently with no
    /// overlap (`prepareMasonryGridZone`), UNCHANGED. A photo whose aspect is not yet known falls back to 1:1 and
    /// relayouts on its first decrypt.
    private func prepareGridZone(itemCounts: [Int], feedWidth: CGFloat, hInset: CGFloat, width: CGFloat) {
        let columns = max(1, StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: rungPosition))
        if columns <= 2 {
            // <=2 columns: the 2-up masonry / 1-up true-aspect path — UNCHANGED, the 2/3 column step intact.
            prepareMasonryGridZone(itemCounts: itemCounts, columns: columns,
                                   feedWidth: feedWidth, hInset: hInset, width: width)
        } else {
            // >=3 columns: the SQUARE zone, now laid out as a CONTINUOUS BLEND between the N-column and
            // (N+1)-column row-filling arrangements (build-1060+ smoothness fix). The column count no longer
            // STEPS as you pinch — it morphs. The integer `columns` here is `floor(continuousColumns)` == N.
            prepareInterpolatedSquareZone(itemCounts: itemCounts, feedWidth: feedWidth,
                                          hInset: hInset, width: width)
        }
    }

    /// The >=3-column near-square JUSTIFIED grid with a CONTINUOUS-WIDTH column ramp (build-1060+ smoothness fix),
    /// laid out as ONE CONTINUOUS RUN across the whole feed — no bucket sections, no header lines, no per-bucket
    /// gaps. The GLOBAL item index `i` (running across every vended section) drives `row = i / k`, `col = i % k`,
    /// so every row except possibly the last is FULL (no ragged interior row, no empty cell). Bucket boundaries no
    /// longer shape the grid; they stay available as cluster counts (see `StreamBucketBoundaries`) for the spine.
    ///
    /// WHAT THE round(c) COLUMN COUNT FIXES (unchanged): the cell SIZE was already continuous under a pinch, but the
    /// COLUMN COUNT stepped — at a `floor()` threshold the grid snapped 3-across → 4-across and every cell jumped
    /// column. LERPing each cell between an N- and (N+1)-column grid produced a continuous column count but
    /// OVERLAPPING cells mid-blend (an item that changes ROW takes a straight-line path THROUGH occupied cells) — a
    /// load-bearing NO here (the overlap-bug history + the no-overlap tests). A continuous column count with uniform
    /// fixed cells is geometrically impossible without overlap or overflow, so this ships the best overlap-free
    /// realisation: a JUSTIFIED grid whose column count is `round(c)` (the nearest integer to `continuousColumns`,
    /// so the count flips at the MIDPOINT `c = K.5` with natural hysteresis, not a hard floor) and whose cells
    /// ROW-FILL the content width:
    ///   - `K = round(c)`, cell WIDTH `cellW = (feedWidth - (K-1)*spacing) / K` — the cells exactly fill the row
    ///     (a clean justified grid, no ragged right gutter);
    ///   - cell HEIGHT = `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` — the SAME continuous size
    ///     ramp the spine reads, so the cell SIZE stays continuous across a column change (only the width steps a
    ///     little at the `K` boundary; the height glides). The aspect stays ~0.9–1.1 of square, so it reads as thumbs.
    ///   - GLOBAL item `i` at `col = i % K`, `row = i / K`, left-to-right, top-to-bottom, across the whole feed.
    /// Overlap-free + overflow-free BY CONSTRUCTION (a plain integer grid each frame). The residual discrete `K.5`
    /// re-pack is geometrically unavoidable without overlap; the FOCAL ANCHOR (in the Coordinator) pivots it around
    /// the photo under the fingers so it does not read as a global snap. `collectionViewContentSize` uses the same
    /// continuous height ramp + `round(c)` columns, so the scroll extent moves smoothly with the pinch.
    ///
    /// SCOPE: ONLY the >=3-column zone. The <=2-column masonry path and the 2/3 column step are untouched.
    private func prepareInterpolatedSquareZone(itemCounts: [Int], feedWidth: CGFloat,
                                               hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let spacing = StreamLayoutEstimate.cellSpacing

        // The continuous column count → the nearest integer column count (midpoint flip at `c = K.5`), clamped to
        // the >=3 square zone. `K` is what this grid actually packs; `continuousColumns` only decides WHEN it flips.
        let c = StreamLayoutEstimate.continuousColumns(feedWidth: feedWidth, rungPosition: rungPosition)
        let k = max(3, Int(c.rounded()))
        // Cell WIDTH row-fills the content width across `k` columns (justified, no right gutter). Cell HEIGHT is the
        // SAME continuous size ramp the spine reads, so the size stays continuous across a column change (only the
        // width steps a little at the boundary; the perceived size — the height — glides). Near-square through the band.
        let cellW = (feedWidth - CGFloat(k - 1) * spacing) / CGFloat(k)
        let cellH = StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth)
        let colStride = cellW + spacing
        let rowStride = cellH + spacing

        // ONE continuous k-column grid over the WHOLE feed. `i` is the GLOBAL item index across every vended
        // section (production vends a single section; the transient apply window may briefly vend more — either
        // way this is one uninterrupted run, so no section can inject a header line or a gap). Each attribute still
        // keeps its real (section, item) IndexPath, so `sectionUnionRects` + the IndexPath⇄BlobID mapping stay correct.
        var i = 0
        var total = 0
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                let row = i / k
                let col = i % k
                let x = hInset + CGFloat(col) * colStride
                let y = topInset + CGFloat(row) * rowStride
                let indexPath = IndexPath(item: item, section: section)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: x, y: y, width: cellW, height: cellH)
                itemAttributes[indexPath] = attrs
                i += 1
            }
            total += count
        }
        // Content height = the continuous run's full extent: ceil(total / k) rows of `cellH` + inter-row spacing.
        let rows = total > 0 ? Int((Double(total) / Double(k)).rounded(.up)) : 0
        let gridHeight = rows > 0 ? CGFloat(rows) * cellH + CGFloat(rows - 1) * spacing : 0
        let bottomInset: CGFloat = 80
        computedContentSize = CGSize(width: width, height: topInset + max(0, gridHeight) + bottomInset)
    }

    /// The <=2-column MASONRY grid (true-aspect crop-relax), laid out as ONE CONTINUOUS RUN across the whole feed —
    /// no bucket sections, no header lines, no per-bucket gaps. `columns` is 1 or 2 (from `StreamLayoutEstimate`).
    /// Each cell is `colWidth x (colWidth / aspect)` — the photo's REAL shape (portrait tall, landscape wide) — and
    /// each next cell (in GLOBAL feed order, across every vended section) is placed in the currently SHORTER column,
    /// so the columns grow to INDEPENDENT heights with NO overlap and no broken gaps. The content height is the
    /// TALLEST column. A photo whose aspect is not yet known falls back to a 1:1 square (and relayouts on its first
    /// decrypt). At `columns == 1` it degenerates to a single full-width true-aspect column (a zoomed cousin of the
    /// feed 1-up). Each attribute keeps its real (section, item) IndexPath, so `sectionUnionRects` + the mapping stay correct.
    private func prepareMasonryGridZone(itemCounts: [Int], columns: Int, feedWidth: CGFloat,
                                        hInset: CGFloat, width: CGFloat) {
        let topInset: CGFloat = 10
        let cols = max(1, columns)
        let spacing = StreamLayoutEstimate.cellSpacing
        // Column width: the content width split into `cols` columns with `spacing` gutters between them. At cols==1
        // the single column rides the SAME continuous `cellSize` ramp as the feed 1-up (X59 — the pinch dead-zone
        // fix), so the lone photo keeps SHRINKING as you pinch past the Feed floor instead of holding at full width
        // until 2 columns floor in; it reaches `(feedWidth - spacing)/2` exactly where `continuousColumns` crosses 2,
        // so it flows seamlessly into this same masonry at cols==2. At cols>=2 the justified full-width split is
        // UNCHANGED (the 2-up masonry the crop-relax design ships).
        let colWidth = cols == 1
            ? min(feedWidth, StreamLayoutEstimate.cellSize(forRungPosition: rungPosition, feedWidth: feedWidth))
            : (feedWidth - CGFloat(cols - 1) * spacing) / CGFloat(cols)
        // Centre the packed columns in the content width. For cols>=2 the justified split fills the width exactly, so
        // this inset is 0 (unchanged); at cols==1 the shrinking photo gets growing side margins (centred 1-up).
        let rowInset = max(0, (feedWidth - (CGFloat(cols) * colWidth + CGFloat(cols - 1) * spacing)) / 2)

        // ONE continuous masonry over the WHOLE feed: a single set of column bottoms (NOT reset per section), so a
        // section boundary is invisible — the next photo drops into the shortest column wherever the run is.
        var columnBottoms = [CGFloat](repeating: 0, count: cols)   // running bottom per column, relative to topInset
        for (section, rawCount) in itemCounts.enumerated() {
            let count = max(0, rawCount)
            for item in 0..<count {
                // Place into the currently SHORTEST column (ties go to the leftmost — `firstIndex(of: min)`).
                let shortest = columnBottoms.firstIndex(of: columnBottoms.min() ?? 0) ?? 0
                let indexPath = IndexPath(item: item, section: section)
                let cellHeight = colWidth / aspect(at: indexPath)   // unknown aspect => 1:1 square
                let x = hInset + rowInset + CGFloat(shortest) * (colWidth + spacing)
                let cellY = topInset + columnBottoms[shortest]
                let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(x: x, y: cellY, width: colWidth, height: cellHeight)
                itemAttributes[indexPath] = attrs
                // Advance this column's bottom past the cell + a gap (the trailing gap is trimmed below).
                columnBottoms[shortest] += cellHeight + spacing
            }
        }
        // The content height is the TALLEST column (drop its trailing gap).
        let tallest = columnBottoms.max() ?? 0
        let gridHeight = tallest > 0 ? tallest - spacing : 0
        let bottomInset: CGFloat = 80
        computedContentSize = CGSize(width: width, height: topInset + max(0, gridHeight) + bottomInset)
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
