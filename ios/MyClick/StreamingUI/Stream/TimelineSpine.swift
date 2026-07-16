import SwiftUI

// MARK: - TimelineSpine — the left-edge ViewTime attention heatmap + a true scrollbar thumb (ADR-0022)
//
// A projection of per-photo state onto a vertical time axis (newest TOP, oldest bottom — time runs downward,
// §2.1). It is two things at once (ADR-0022):
//
//   1. A ViewTime ATTENTION heatmap (§2.2–§2.4). The strip is NO LONGER a binary seen/unseen flag. A single
//      hue (blue) carries it: a never-viewed photo is BLACK; the more you have viewed a photo, the brighter
//      BLUE it glows. The scale is RELATIVE to the user's own stream (§2.3) — the most-viewed photo maps to
//      full blue, everything scaled against it (no absolute constant). Zoomed-out rows that cover several
//      photos project ONE mark = the MAX (hottest member's) ViewTime of those photos (build 1023 — so a single
//      heavily-viewed photo glows full red rather than being washed out). On the OUTBOUND side, where the question is time-to-expiry not
//      attention, the strip keeps its monochrome soonest-to-expire brightness (ViewTime is a receive-side
//      attention signal). It is a pure projection of the view-model's `visible` set + the on-device-only
//      `viewTimes` — never a positional region fill — so when the feed reorders each photo's mark travels
//      with it (data-model §9.2).
//
//   2. A TRUE scrollbar thumb (§2.5). Its height is VIEWPORT-PROPORTIONAL (`visible window / total span` at
//      the current zoom — short zoomed in, tall zoomed out, like a native scrollbar), supplied by the view
//      as `thumbHeightFraction`. Dragging it SCROLLS the feed (the dead-wire fix): the drag writes
//      `scrollFraction`, which the view's `ScrollViewReader` now reads to `scrollTo`. A drag-vs-auto-track
//      guard (`isDragging`) stops the feed-driven thumb update and the drag handler from fighting each other.
//
// PRIVACY (ADR-0022 §3): `viewTimes` is on-device-only attention data the view-model reads from the encrypted
// display-cache sidecars. The Spine only RENDERS it; nothing here touches a server seam or a developed photo.

// MARK: - TimelineSpineGeometry — the pure scrollbar-thumb math (ADR-0022 §2.5, Slice A)
//
// Factored out of the SwiftUI views so the viewport-proportional thumb height and the fraction↔index mapping
// are unit-testable with no view, no clock, and no store.
enum TimelineSpineGeometry {

    /// The minimum on-screen thumb fraction — a deeply-zoomed-in feed still leaves a grabbable thumb.
    static let minThumbFraction: CGFloat = 0.06

    /// The minimum rendered handle height in points — a grabbable floor so the thumb is never an unhittable
    /// sliver no matter how long the feed. The HARD cap below keeps the floor from ever exceeding the track.
    static let minHandlePts: CGFloat = 28

    // MARK: - The TWO VIEWPORTS (§2.5) — the named model the handle cap reads
    //
    // The scrollbar thumb's size is the ratio of two heights, named explicitly so the relationship is
    // unambiguous and the hard cap below is obviously correct:
    //   - `bucketViewport` = the TOTAL laid-out content height of the feed at the current zoom (all blocks).
    //   - `screenViewport` = the SPINE TRACK height — the visible window the thumb travels within.
    // When `bucketViewport <= screenViewport` everything fits: nothing to scroll, so the thumb is the FULL
    // track (`thumbFraction == 1.0`) — never more. As the content grows past the screen the fraction shrinks
    // toward `minThumbFraction`. The rendered handle's height is then HARD-CAPPED to the track so it can
    // physically never paint taller than its track (the device bug a prior, un-rendered clamp missed).

    /// The viewport-proportional thumb FRACTION of the track (§2.5): `screenViewport / bucketViewport`,
    /// clamped to `[minThumbFraction, 1]`. `bucketViewport <= screenViewport` (everything fits) ⇒ 1.0 (a FULL
    /// track, never more). A non-positive `bucketViewport` (not measured yet) yields 1.0 (a full thumb until
    /// the first layout). Named after the two viewports so the "everything fits => full track" state is
    /// explicit.
    static func thumbFraction(screenViewport: CGFloat, bucketViewport: CGFloat) -> CGFloat {
        guard bucketViewport > 0 else { return 1 }
        return max(minThumbFraction, min(1, screenViewport / bucketViewport))
    }

    /// The viewport-proportional thumb height as a fraction of the track (§2.5): `viewport / content`,
    /// clamped to `[minThumbFraction, 1]`. 1.0 when everything fits (content <= viewport — a full,
    /// non-scrolling thumb); smaller as the feed grows past the viewport. A non-positive content height
    /// (not measured yet) yields 1.0 (a full thumb until the first layout). Thin alias over `thumbFraction`
    /// (content == bucketViewport, viewport == screenViewport) kept for the existing call sites/tests.
    static func thumbHeightFraction(viewport: CGFloat, content: CGFloat) -> CGFloat {
        thumbFraction(screenViewport: viewport, bucketViewport: content)
    }

    /// The HARD-CAPPED rendered handle height in POINTS — the value the actual handle View's `.frame(height:)`
    /// receives, so the thumb can PHYSICALLY never paint taller than its track (the device bug: a prior clamp
    /// claimed to bound the handle but didn't reach the rendered frame). `min(trackHeight, max(minHandlePts,
    /// thumbFraction * trackHeight))` — the OUTERMOST `min(trackHeight, …)` is the hard cap, applied AFTER the
    /// `max(minHandlePts, …)` floor so even a tiny track (track < minHandlePts) yields a handle == track, never
    /// the floor poking past it. A zero/unmeasured track yields 0 (no NaN, no overflow).
    static func handleHeight(trackHeight: CGFloat, thumbFraction: CGFloat) -> CGFloat {
        guard trackHeight > 0 else { return 0 }
        let f = max(0, min(1, thumbFraction))
        return min(trackHeight, max(minHandlePts, f * trackHeight))
    }

    /// Map a scroll fraction (0 = newest/top, 1 = oldest/bottom) onto an index in a `count`-length feed
    /// (§2.1 / §2.5). Clamped to `0 ..< count`. An empty feed returns nil.
    static func index(forFraction frac: CGFloat, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let clamped = max(0, min(1, frac))
        let idx = Int((CGFloat(count - 1) * clamped).rounded())
        return max(0, min(count - 1, idx))
    }

    /// The DRAG-VS-AUTO-TRACK guard (§2.5). The feed-driven thumb update (FEED → THUMB) is allowed ONLY when
    /// the user is NOT dragging the thumb — while a drag is active the drag owns `scrollFraction` and the
    /// auto-track must stand down so the two do not fight. (The mirror — DRAG → FEED is allowed only WHILE
    /// dragging — is the boolean's complement, asserted in the same test.)
    static func autoTrackAllowed(isDragging: Bool) -> Bool { !isDragging }

    /// The mirror half of the guard (§2.5): the drag's programmatic `scrollTo` (DRAG → FEED) is allowed only
    /// WHILE the thumb is being dragged, so a feed-driven offset echo cannot re-trigger it.
    static func dragScrollAllowed(isDragging: Bool) -> Bool { isDragging }

    /// The auto-track fraction from the feed's scroll offset (§2.5). `offsetMinY` is the feed content's minY
    /// in the feed coordinate space (0 at the top, negative as it scrolls down). Maps onto a 0...1 fraction
    /// over the true scrollable span (`content - viewport`), so the thumb tracks the real position. A
    /// non-positive span (everything fits) pins to 0 (top).
    static func autoTrackFraction(offsetMinY: CGFloat, viewport: CGFloat, content: CGFloat) -> CGFloat {
        let span = content - viewport
        guard span > 0 else { return 0 }
        return max(0, min(1, -offsetMinY / span))
    }

    /// One mark's vertical placement on the spine (Item 8): its top `y` and its `height`.
    struct MarkRect: Equatable {
        let y: CGFloat
        let height: CGFloat
    }

    /// Lay out the spine marks so each mark's HEIGHT is proportional to its block's RENDERED on-screen height
    /// (Item 8, must-fix: a true 1:1 vertical map of the wrapped feed). The marks share the scrollable track
    /// (`trackHeight - 2*topInset`) split by `weights` — each weight is the block's rendered (or estimated)
    /// height in points. A wrapped bucket's mark therefore spans the same fraction of the spine the block
    /// spans of the feed, so marks and blocks stay vertically aligned even when zoomed out.
    ///
    /// IMPORTANT (must-fix 3): the weight is NOT the raw photo count. A `LazyVGrid` wraps ~N columns per row,
    /// so a 14-photo block is ~ceil(14/cols) rows + a header tall, NOT 14× a 1-photo block. Weighting by photo
    /// count made a tall bucket's mark several times too tall vs its block; weighting by rendered height fixes
    /// the drift. At the Feed level every block is one photo of equal height ⇒ equal segments (unchanged).
    /// Returns one `MarkRect` per input, in order, each offset by `topInset`. An empty input yields an empty
    /// array; a zero/negative track yields zero-height marks at the inset. A non-positive weight is floored to
    /// a tiny positive so a block never zero-collapses out of existence.
    static func markLayout(weights: [CGFloat], trackHeight: CGFloat, topInset: CGFloat) -> [MarkRect] {
        guard !weights.isEmpty else { return [] }
        let usable = max(0, trackHeight - 2 * topInset)
        let safe = weights.map { max(0.0001, $0) }
        let totalWeight = safe.reduce(0, +)
        guard totalWeight > 0, usable > 0 else {
            return weights.map { _ in MarkRect(y: topInset, height: 0) }
        }
        var out: [MarkRect] = []
        var cursor = topInset
        for w in safe {
            let h = usable * (w / totalWeight)
            out.append(MarkRect(y: cursor, height: h))
            cursor += h
        }
        return out
    }

    // MARK: - A3 — HEIGHT-AXIS handle + white viewport box (the marks-alignment fix)
    //
    // ROOT CAUSE the earlier model had: the heat MARKS are laid out on a WEIGHTED-HEIGHT axis (`markLayout` splits
    // the track by each block's RENDERED height in points), but the draggable HANDLE and the white viewport box
    // were positioned on a photo-INDEX/COUNT axis (`firstVisibleIndex/total`, `visibleCount/total`). Those two axes
    // diverge whenever tile heights vary — the masonry grid of mixed portrait/landscape cells, and unequal buckets
    // when zoomed out — so the handle/box slid off the marks. The fix maps the index-axis scroll fraction the feed
    // publishes (and the drag writes) THROUGH the same weighted mark layout, so the box brackets EXACTLY the marks
    // under the on-screen photos and the handle is a fixed grab centred on that span — both in the marks' own
    // height space, at every zoom. `viewportTopFraction`/`viewportLengthFraction` still produce the index fractions
    // (the bridge feeds them into `scrollFraction`/`thumbHeightFraction`); `heightYForIndexFraction` is the bridge
    // onto the marks' height axis the old box/handle skipped.

    /// The FIXED handle length in points (A3) — a standard, comfortable grab, INDEPENDENT of the viewport. The
    /// handle no longer scales with the visible window; the white viewport box carries the on-screen extent
    /// instead. Capped to the track by `handleRectCentred`.
    static let fixedHandlePts: CGFloat = 44

    /// The minimum white-box length as a fraction of the track — a deeply zoomed-in feed still shows a visible
    /// bracket. The box CAN be smaller than the fixed handle when zoomed in (that is expected: the handle is the
    /// grab, the box the true on-screen extent).
    static let minViewportFraction: CGFloat = 0.02

    /// The handle/box TOP as a content fraction (0 = newest/top, 1 = oldest/bottom): `firstVisibleIndex / total` —
    /// the index fraction the FEED publishes (the top-most VISIBLE item's index). Mapped onto the marks' height
    /// axis by `heightYForIndexFraction`; NOT drawn directly on an index axis (the drift bug). Clamped [0,1]; a
    /// non-positive total pins to 0 (top).
    static func viewportTopFraction(firstVisibleIndex: Int, total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        return max(0, min(1, CGFloat(firstVisibleIndex) / CGFloat(total)))
    }

    /// The white viewport BOX length as a content fraction: `visibleCount / total`, clamped
    /// [minViewportFraction, 1]. `visibleCount >= total` (everything on screen) ⇒ 1 (the box brackets the whole
    /// track). A non-positive total ⇒ 1. This is the box's share of the timeline; mapped onto the height axis with
    /// the top fraction by `viewportBoxOnHeightAxis`.
    static func viewportLengthFraction(visibleCount: Int, total: Int) -> CGFloat {
        guard total > 0 else { return 1 }
        return max(minViewportFraction, min(1, CGFloat(visibleCount) / CGFloat(total)))
    }

    /// The handle/box CENTRE as a content fraction: `topFraction + lengthFraction/2`, clamped [0,1]. Retained as
    /// the collapsed sliver's FALLBACK tick position when there are no marks to map onto the height axis.
    static func viewportCentreFraction(topFraction: CGFloat, lengthFraction: CGFloat) -> CGFloat {
        max(0, min(1, topFraction + max(0, lengthFraction) / 2))
    }

    /// Map an INDEX FRACTION (0…1 over the total photo count) to a track Y on the marks' WEIGHTED-HEIGHT layout
    /// (A3). Walks the marks' cumulative member counts to find the mark containing the target photo, then
    /// interpolates within that mark's rect by the photo's position inside it — so an index fraction lands at the
    /// exact height its photo's mark occupies, even when block heights vary (masonry / unequal buckets). This is
    /// the bridge from the index-axis scroll fraction (what the feed publishes + the drag writes) onto the marks'
    /// height axis (what the heat marks are drawn on) that the old index-axis box/handle skipped. `memberCounts` is
    /// each mark's photo count (`SpineMark.memberCount`) — all 1 at the Feed level (⇒ a linear map over uniform
    /// marks), the bucket sizes when zoomed out. An empty layout yields the top inset (no marks to map).
    static func heightYForIndexFraction(_ frac: CGFloat, layout: [MarkRect], memberCounts: [Int],
                                        topInset: CGFloat) -> CGFloat {
        let n = min(layout.count, memberCounts.count)
        guard n > 0 else { return topInset }
        let total = max(1, memberCounts.prefix(n).reduce(0) { $0 + max(1, $1) })
        let target = max(0, min(CGFloat(total), frac * CGFloat(total)))
        var cursor = 0
        for i in 0..<n {
            let count = max(1, memberCounts[i])
            let end = cursor + count
            if target < CGFloat(end) {
                let within = max(0, min(1, (target - CGFloat(cursor)) / CGFloat(count)))
                return layout[i].y + within * layout[i].height
            }
            cursor = end
        }
        return layout[n - 1].y + layout[n - 1].height
    }

    /// The white VIEWPORT BOX on the marks' HEIGHT axis (A3): its top/bottom are the index-axis `topFraction` and
    /// `topFraction + lengthFraction` mapped through `heightYForIndexFraction`, so the box spans exactly
    /// `[topOfFirstVisibleMark … bottomOfLastVisibleMark]` and can never drift off the marks. Reuses `MarkRect`
    /// (y + height). An empty layout yields a zero-height box at the inset (no NaN, no overflow).
    static func viewportBoxOnHeightAxis(topFraction: CGFloat, lengthFraction: CGFloat,
                                        layout: [MarkRect], memberCounts: [Int], topInset: CGFloat) -> MarkRect {
        guard !layout.isEmpty else { return MarkRect(y: topInset, height: 0) }
        let topF = max(0, min(1, topFraction))
        let botF = max(topF, min(1, topFraction + max(0, lengthFraction)))
        let topY = heightYForIndexFraction(topF, layout: layout, memberCounts: memberCounts, topInset: topInset)
        let botY = heightYForIndexFraction(botF, layout: layout, memberCounts: memberCounts, topInset: topInset)
        return MarkRect(y: topY, height: max(0, botY - topY))
    }

    /// A FIXED-size grab handle CENTRED on a box, capped to the track and clamped fully within it (A3). The handle
    /// carries the grab; the white box carries the true on-screen extent, so the two share a centre (concentric) in
    /// the interior and the handle simply stops at the track edge at the extremes. A non-positive track yields a
    /// zero-height handle at the inset.
    static func handleRectCentred(onBox box: MarkRect, trackHeight: CGFloat, topInset: CGFloat,
                                  handlePts: CGFloat = fixedHandlePts) -> MarkRect {
        let usable = max(0, trackHeight - 2 * topInset)
        guard usable > 0 else { return MarkRect(y: topInset, height: 0) }
        let h = min(usable, max(0, handlePts))
        let centreY = box.y + box.height / 2
        let y = max(topInset, min(topInset + usable - h, centreY - h / 2))
        return MarkRect(y: y, height: h)
    }

    // MARK: - Auto-hide reveal/hide decision (Item 4 — the temporary left-edge overlay spine)
    //
    // The spine is now a TRANSIENT frosted overlay pinned to the leading edge of the FULL-WIDTH feed, not a
    // fixed HStack column. It SHOWS on scroll, on a left-edge touch, and briefly on Stream open; it HIDES after
    // a short idle. The visibility timing itself is UI (a SwiftUI timer + animation, device-verified), but the
    // single boolean DECISION — "should the idle timer be (re)armed, or should we stay pinned visible?" — is a
    // pure function factored out here so it is unit-testable with no view and no clock.

    /// The reasons the spine's idle-hide timer must NOT run (the spine stays pinned visible). A drag of the
    /// scrubber thumb is the canonical one: while the finger is down on the thumb the spine must never time
    /// itself out from under the user. Extend this set (not the call sites) if future interactions must also
    /// pin the spine open.
    static func idleHideTimerShouldArm(isDraggingThumb: Bool) -> Bool {
        !isDraggingThumb
    }

    /// Whether a fresh user signal (a scroll tick or a left-edge tap/swipe) should REVEAL the spine and
    /// (re)start the idle countdown. Always true today — every such signal both shows the spine and re-arms the
    /// timer — but expressed as a named predicate so the reveal policy lives in one tested place rather than
    /// scattered across the gesture/scroll closures.
    static func revealOnSignal() -> Bool { true }

    /// The minimum scroll-offset delta before a scroll tick counts as user movement (not layout settle).
    static let scrollRevealMoveDeadband: CGFloat = 0.5

    /// Decide whether a scroll-offset tick should reveal the spine (E1 — no auto-expand on Stream entry). The
    /// first sample after open SEEDS `lastOffset` without revealing; only a later tick that moves past
    /// `scrollRevealMoveDeadband` reveals. `lastOffset` is nil until the first sample.
    static func scrollRevealDecision(offsetMinY: CGFloat,
                                     lastOffset: CGFloat?,
                                     moveDeadband: CGFloat = scrollRevealMoveDeadband)
        -> (reveal: Bool, lastOffset: CGFloat) {
        guard let last = lastOffset else { return (false, offsetMinY) }
        if abs(offsetMinY - last) > moveDeadband { return (true, offsetMinY) }
        return (false, last)
    }

    // MARK: - Tap-to-jump (Item 6 — tap a cold spot on the EXPANDED spine to scroll the feed there)

    /// Map a TAP's y within the spine to a scroll fraction (0 = top/Now, 1 = bottom/oldest), over the SAME
    /// scrollable track the thumb travels (`trackHeight - 2*topInset`, matching `markLayout`'s usable band).
    /// Clamped to `[0, 1]`. A non-positive track yields 0 (top). Used by the expanded spine's track-tap to jump
    /// the feed via the existing `scrollFeed(to:)` path, so it works at every zoom (feed photo anchors AND
    /// zoomed-out cluster-head anchors).
    static func fractionForTap(y: CGFloat, trackHeight: CGFloat, topInset: CGFloat) -> CGFloat {
        let usable = trackHeight - 2 * topInset
        guard usable > 0 else { return 0 }
        return max(0, min(1, (y - topInset) / usable))
    }

    /// Whether a tap at `y` falls on the grabbable THUMB HANDLE rather than a cold spot on the track. The handle
    /// spans `[handleTop, handleTop + handleHeight]`. A tap on the handle must be left to the thumb's own
    /// drag-to-scrub / dev double-tap gestures (gesture arbitration — the track-tap excludes the handle's hit
    /// area so it never steals those). A small `slop` pads the handle so a near-miss still favours the handle.
    static func tapHitsHandle(y: CGFloat, handleTop: CGFloat, handleHeight: CGFloat, slop: CGFloat = 6) -> Bool {
        y >= (handleTop - slop) && y <= (handleTop + handleHeight + slop)
    }
}

struct TimelineSpine: View {
    @ObservedObject var model: StreamViewModel
    @Binding var scrollFraction: CGFloat
    /// The viewport-proportional thumb height as a fraction of the spine's scrollable track (§2.5): `visible
    /// window / total span` at the current zoom. The view computes it from the feed's content vs viewport
    /// height; the Spine clamps it to a sane on-screen range. 1.0 ⇒ everything fits (a full, non-scrolling
    /// thumb); a small value ⇒ deeply zoomed in.
    @Binding var thumbHeightFraction: CGFloat
    /// The drag-vs-auto-track guard (§2.5). Bound so the view can suppress its feed-driven `scrollFraction`
    /// write while the thumb is being dragged (and the Spine ignores no auto-track of its own — it only
    /// SETS this true on drag, false on end). True only while the finger is down on the thumb.
    @Binding var isDragging: Bool

    /// DEV-ONLY (Item 4): the secret "zero all ViewTime" action, fired by a DOUBLE-TAP on the scrubber thumb.
    /// The view passes a closure (build-gated to DEBUG at the call site) that resets ViewTime so the heatmap
    /// can be re-tested from black. `nil` on the production build, where the gesture is NOT even attached —
    /// the double-tap then does nothing at all (defence in depth alongside the `#if DEBUG` call site).
    var onSecretReset: (() -> Void)? = nil

    /// The FEED's width in points (must-fix 3) — used only to ESTIMATE a wrapped bucket's column count (and so
    /// its rendered height) for the first frame BEFORE a block has measured. Once `blockHeights` is populated
    /// the measured heights win and this is unused. The Stream view passes the feed column's width.
    var feedWidth: CGFloat = 0

    /// COLLAPSED SLIVER mode (4-refine). When true the spine renders as a slim, always-visible strip: a faint
    /// COMPRESSED heatmap (the same marks, squeezed into ~`sliverWidth`) plus a small position tick — no
    /// grabbable thumb, no day ticks, no gestures (those belong to the expanded spine). When false the full
    /// ~spineWidth spine renders. The Stream view animates the width + opacity between the two.
    var collapsed: Bool = false

    /// The collapsed-sliver width in points (4-refine tunable). Slim enough to barely occlude the full-width
    /// photo under it.
    var sliverWidth: CGFloat = 5

    /// TAP-TO-JUMP (Item 6) — called when the user taps a COLD SPOT on the EXPANDED spine's track (anywhere that
    /// is NOT the grabbable thumb handle). The argument is the tapped scroll fraction (0 = top/Now, 1 =
    /// bottom/oldest); the Stream view animates the feed to it via the existing `scrollFeed(to:)` path so it
    /// works at every zoom. `nil` ⇒ no track-tap attached (e.g. when collapsed, the Stream view passes nil).
    var onTrackJump: ((CGFloat) -> Void)? = nil

    /// FAINT BUCKET-BOUNDARY TICKS (Stream Task 5). The gap-cluster boundary positions as fractions (0…1) of the
    /// total item count, newest-first (matching the spine's newest-top axis) — one per interior time-bucket seam,
    /// from `StreamBucketBoundaries.bucketFractions(clusterCounts:)` via `model.bucketBoundaryFractions`. The
    /// EXPANDED spine paints a faint neutral hairline at each so a scrubber can see where one bucket ends and the
    /// next begins now that the continuous grid draws no section breaks. Empty at the Feed level (no bucketing) ⇒
    /// no ticks. On-device layout state only (ADR-0022 §3) — derived from `clusters()`, never a server seam.
    var bucketBoundaryFractions: [CGFloat] = []

    // MARK: - AF14 mark-scrim knobs (EXPANDED spine only — the collapsed sliver is untouched)

    /// AF14 — opacity of the THIN scrim behind the MARKS COLUMN only (never a full-width grey band). With the
    /// gutter now GENUINELY TRANSPARENT (A4 — `expandedGutterFill` is clear so the photo shows through), this narrow
    /// localized backing is the ONLY thing keeping the black-to-blue heatmap ribbon legible over a BRIGHT photo. Its
    /// own knob so it tunes/zeroes independently of the (now clear) gutter.
    static let markScrimOpacity: Double = 0.30

    /// AF14 — width in points of that mark-column scrim: the 8pt mark ribbon plus a hair each side. Narrow by
    /// design so it seats the marks without reading as a grey band.
    static let markScrimWidth: CGFloat = 14

    var body: some View {
        if collapsed { sliverBody } else { expandedBody }
    }

    // MARK: Collapsed sliver (4-refine) — always-visible compressed heatmap + position tick

    /// The slim always-present sliver: the SAME marks compressed into `sliverWidth`, plus a faint tick at the
    /// current scroll position. A4 — the AT-REST sliver is now largely TRANSPARENT (the photo shows through) with
    /// only a FAINT localized scrim behind its narrow marks column, not the old near-opaque panel band that read as
    /// a dark strip after the idle-collapse. No gestures (the Stream view's edge-reveal + scroll signals expand it).
    /// The heatmap colour/curve is untouched — only the width compresses.
    private var sliverBody: some View {
        GeometryReader { geo in
            let H = geo.size.height
            let marks = model.spineMarks(feedWidth: feedWidth)
            let peak = model.spinePeak(feedWidth: feedWidth)
            // A3 — the marks' WEIGHTED-HEIGHT layout, hoisted so the position tick can share the SAME height axis
            // the expanded handle + white box use (below), and the compressed marks reuse it.
            let layout = TimelineSpineGeometry.markLayout(
                weights: model.spineMarkWeights(feedWidth: feedWidth), trackHeight: H, topInset: 8)
            let memberCounts = marks.map { $0.memberCount }
            ZStack(alignment: .top) {
                // A4 — a FAINT localized scrim (was `.opacity(0.35)`, a dark band) so the compressed marks read over
                // a bright photo while the AT-REST sliver stays largely TRANSPARENT and the photo shows through. The
                // sliver is a narrow `sliverWidth` column, so this fill IS the localized behind-marks scrim.
                StreamingTheme.Palette.panel.opacity(0.15)

                if !marks.isEmpty {
                    // AUDIT #2 — the heatmap marks are drawn as a SINGLE `Canvas`, not one rect-view per photo. A
                    // long feed projected hundreds of `Rectangle` views (one per mark) into the view tree; the
                    // Canvas folds them into ONE GPU-backed draw pass (no per-photo view churn on each scroll /
                    // ViewTime repaint). Same compressed-sliver marks: full sliver width, the block's proportional
                    // height. The colour curve is untouched.
                    //
                    // AF13 (render miss) — the per-mark FILL is precomputed HERE, in the observed `body` scope,
                    // into value-typed `SpineMarkDraw`s and handed to an `Equatable` `SpineHeatmapCanvas`. A
                    // `Canvas` renderer is an opaque closure SwiftUI cannot diff, so recolouring a mark from INSIDE
                    // the closure (the prior shape) let SwiftUI reuse its cached drawing — a LOVED photo never
                    // repainted hot. Driving the Canvas from a diffable draw list ties the redraw to the colour.
                    let draws: [SpineMarkDraw] = marks.indices.compactMap { i in
                        guard i < layout.count else { return nil }
                        let rect = CGRect(x: 0, y: layout[i].y,
                                          width: geo.size.width,
                                          height: max(1.5, layout[i].height - 1))
                        return SpineMarkDraw(rect: rect, fill: markColor(for: marks[i], peak: peak),
                                             glow: .clear, cornerRadius: 0)
                    }
                    SpineHeatmapCanvas(marks: draws, dayTicks: [], tickColor: .clear)
                        .equatable()
                }

                // A3 — the sliver's position tick is the collapsed HANDLE, centred on the SAME marks HEIGHT axis
                // the expanded handle + white box use (`viewportBoxOnHeightAxis`), so collapsing / expanding never
                // jumps the indicator. When there are no marks to map, it falls back to the plain index-axis centre.
                let usable = max(0, H - 16)
                let box = TimelineSpineGeometry.viewportBoxOnHeightAxis(
                    topFraction: scrollFraction, lengthFraction: thumbHeightFraction,
                    layout: layout, memberCounts: memberCounts, topInset: 8)
                let centreY = box.height > 0
                    ? box.y + box.height / 2
                    : 8 + TimelineSpineGeometry.viewportCentreFraction(
                        topFraction: scrollFraction, lengthFraction: thumbHeightFraction) * usable
                Rectangle()
                    .fill(StreamingTheme.Palette.lit)
                    .frame(maxWidth: .infinity)
                    .frame(height: 2)
                    .offset(y: centreY - 1)
                    .shadow(color: .white.opacity(0.25), radius: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .accessibilityIdentifier("stream-spine-sliver")
    }

    // MARK: Expanded spine (Item 4 + Item 6) — full heatmap, day ticks, grabbable thumb, tap-to-jump track

    /// A4 — the EXPANDED gutter fill is GENUINELY TRANSPARENT (a clear rectangle), so the photo in the
    /// `StreamGridView` UIKit collection-view layer BELOW shows straight THROUGH the spine overlay (the founder
    /// chose transparent). A SwiftUI `glassEffect` / `.ultraThinMaterial` backdrop CANNOT sample that UIKit layer —
    /// it samples the near-black `Palette.bg` behind the overlay and paints a dark band (the "reads solid black"
    /// bug). Legibility over a bright photo comes from the THIN localized mark-column scrim the caller layers behind
    /// the marks, not from a full-width gutter fill. Still a real (clear) shape so the caller's `.contentShape` +
    /// `.onTapGesture` tap-to-jump and the trailing hairline keep their hit-testing / placement.
    @ViewBuilder private var expandedGutterFill: some View {
        Rectangle().fill(.clear)
    }

    private var expandedBody: some View {
        GeometryReader { geo in
            let H = geo.size.height
            // The marks the Spine projects (§2.4): per-photo at the feed level, one-per-grid-ROW (the row's AVERAGE
            // heat) when zoomed out. `spinePeak` is the relative-scale peak across exactly these marks.
            let marks = model.spineMarks(feedWidth: feedWidth)
            let peak = model.spinePeak(feedWidth: feedWidth)
            // A3 — the marks' WEIGHTED-HEIGHT layout, computed ONCE here so the heat marks, the white viewport box,
            // and the handle ALL derive from the same `MarkRect`s (the box/handle can no longer drift off the marks).
            let layout = TimelineSpineGeometry.markLayout(
                weights: model.spineMarkWeights(feedWidth: feedWidth), trackHeight: H, topInset: 8)
            let memberCounts = marks.map { $0.memberCount }
            // The draggable scrubber's geometry, computed up front so the track-tap can EXCLUDE the handle's hit
            // area (Item 6 gesture arbitration — a track-tap must not steal the thumb's drag-to-scrub or the dev
            // double-tap reset). `handleTop`/`handleH` mirror the thumb's own layout below exactly.
            //
            // A3 — the white viewport box + the handle live on the marks' HEIGHT axis: the index-axis scroll
            // fraction (`scrollFraction` = firstVisibleIndex/total) and the on-screen count fraction
            // (`thumbHeightFraction` = visibleCount/total) are mapped THROUGH `layout` by `viewportBoxOnHeightAxis`,
            // so the box brackets exactly the marks under the on-screen photos even when tile heights vary (masonry
            // / unequal buckets — the old index-axis box drifted off the marks there). The handle is a FIXED grab
            // CENTRED on the box's centre (concentric by construction). `handleTop`/`handleH` feed the tap-to-jump
            // handle-exclusion below, unchanged.
            let viewportBox = TimelineSpineGeometry.viewportBoxOnHeightAxis(
                topFraction: scrollFraction, lengthFraction: thumbHeightFraction,
                layout: layout, memberCounts: memberCounts, topInset: 8)
            let handle = TimelineSpineGeometry.handleRectCentred(onBox: viewportBox, trackHeight: H, topInset: 8)
            let handleH = handle.height
            let handleTop = handle.y
            ZStack(alignment: .top) {
                // A4 — the GUTTER (track background band) is GENUINELY TRANSPARENT (a clear fill), so the full-width
                // photo in the UIKit grid layer BELOW shows straight THROUGH the spine overlay when EXPANDED. A
                // SwiftUI glass/material backdrop cannot sample that layer (it sampled the near-black bg and painted
                // a dark band — the "reads solid black" bug), so there is NO glass here. It is the BOTTOM layer of
                // the ZStack; the thin localized mark-column scrim, the heatmap marks, the day ticks, the handle, and
                // the white viewport box all composite ABOVE it. The trailing hairline keeps its own full opacity.
                expandedGutterFill
                    .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(width: 1), alignment: .trailing)
                    // TAP-TO-JUMP TRACK (Item 6) — a single tap on the spine BACKGROUND (the track) jumps the
                    // feed to that vertical fraction, but ONLY when the tap misses the thumb handle. The handle
                    // carries its own DragGesture (scrub) + double-tap (dev reset); this background tap is a
                    // SEPARATE, lower layer in the ZStack, so the handle (drawn above) naturally wins a tap on
                    // itself, and the explicit `tapHitsHandle` guard is a second backstop against the slop band.
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let onTrackJump else { return }
                        guard !TimelineSpineGeometry.tapHitsHandle(
                            y: location.y, handleTop: handleTop, handleHeight: handleH) else { return }
                        let frac = TimelineSpineGeometry.fractionForTap(y: location.y, trackHeight: H, topInset: 8)
                        onTrackJump(frac)
                    }

                // AF14 — a THIN scrim behind the MARKS COLUMN only (never a full-width grey band). Now the gutter
                // reads near-transparent, this narrow backing (mark-column width, centred on the same 8pt ribbon,
                // spanning the [8, H-8] mark band) keeps the black-to-blue heatmap legible over a BRIGHT photo.
                // Decorative + non-hit-testing so the tap-to-jump track beneath it still receives taps. Sits ABOVE
                // the gutter and BELOW the marks Canvas in the ZStack, so only the marks — not the whole band —
                // gain contrast.
                if !marks.isEmpty {
                    Capsule(style: .continuous)
                        .fill(StreamingTheme.Palette.panel.opacity(Self.markScrimOpacity))
                        .frame(width: Self.markScrimWidth)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }

                if !marks.isEmpty {
                    // ITEM 8 / must-fix 3 — each mark's HEIGHT is proportional to its block's RENDERED height, so
                    // a taller wrapped bucket block gets a proportionally taller spine mark and the heatmap lines
                    // up vertically with what's on screen. The weights are MEASURED block heights (with a
                    // first-frame estimate fallback), NOT raw photo counts — a 14-photo bucket on a 4-column grid
                    // is ~4 rows tall (≈3.5×), not 14×, so counting photos drifted the marks badly out of
                    // alignment. At the Feed level every block is one uniform row ⇒ equal weights ⇒ equal marks.
                    // `layout` is the hoisted marks layout the white viewport box + handle also derive from (A3), so
                    // the marks and the box/handle can never diverge.
                    // AUDIT #2 — the marks (and their glow + the day ticks) are drawn in a SINGLE `Canvas`, not one
                    // `RoundedRectangle` view per photo. A long feed previously pushed hundreds of mark views (each
                    // with its own `.shadow` + `.offset` + `.frame`) into the tree, re-evaluated on every scroll and
                    // every ~1 Hz ViewTime repaint; the Canvas folds them into one GPU draw pass. The marks are
                    // DECORATIVE (the track-tap-to-jump lives on the background layer below), so the Canvas takes
                    // no hit-testing — taps fall straight through to the jump handler, exactly as the
                    // `.allowsHitTesting(false)` per-mark views did. Same 8pt centred rounded marks, same glow,
                    // same day ticks at the first mark of each day.
                    //
                    // AF13 (render miss) — the per-mark FILL + GLOW + the day ticks are precomputed HERE, in the
                    // observed `body` scope (`markColor`/`glow` read `model.favourites`/`viewTimes`), into
                    // value-typed draws handed to an `Equatable` `SpineHeatmapCanvas`. Recolouring a mark from
                    // INSIDE a `Canvas` closure (the prior shape) let SwiftUI reuse its cached drawing — a photo
                    // loved by a heart TAP (`effectiveHeat` == the keep threshold) kept rendering DIM despite the
                    // full red heart, because the Canvas never repainted. A diffable draw list ties the redraw to
                    // the colour, so a love change repaints the mark hot immediately. `x` centres the 8pt mark in
                    // the live width (`geo.size.width`, == the Canvas `size.width` since it fills the spine).
                    let markWidth: CGFloat = 8
                    let x = (geo.size.width - markWidth) / 2
                    let draws: [SpineMarkDraw] = marks.indices.compactMap { i in
                        guard i < layout.count else { return nil }
                        let h = max(2, layout[i].height - 1)
                        let rect = CGRect(x: x, y: layout[i].y, width: markWidth, height: h)
                        return SpineMarkDraw(rect: rect, fill: markColor(for: marks[i], peak: peak),
                                             glow: glow(for: marks[i], peak: peak), cornerRadius: 2)
                    }
                    let firstOfDay = firstIndexPerDay(marks.map { $0.entry })
                    let dayTicks: [SpineDayTickDraw] = firstOfDay.compactMap { i in
                        guard i < layout.count else { return nil }
                        let glyph = StreamViewModel.dayLabel(marks[i].entry.uploadedAt) == "Today" ? "T" : "·"
                        // Match the prior day-tick placement exactly: x=16 from the leading edge, y nudged up 4.
                        return SpineDayTickDraw(glyph: glyph, at: CGPoint(x: 16, y: layout[i].y - 4))
                    }
                    SpineHeatmapCanvas(marks: draws, dayTicks: dayTicks, tickColor: StreamingTheme.Palette.ink)
                        .equatable()
                        .allowsHitTesting(false)
                }

                // FAINT BUCKET-BOUNDARY TICKS (Stream Task 5) — a subtle neutral hairline at each gap-cluster
                // seam, so a scrubber can see where one time-bucket ends and the next begins now that the
                // continuous grid draws no section breaks. Positions are `bucketBoundaryFractions` (linear
                // item-count fractions from `StreamBucketBoundaries`), placed on the SAME [8, H-8] band the marks
                // (`markLayout`) and the tap-to-jump (`fractionForTap`) use — so a tick sits exactly where
                // scrubbing to that fraction lands, and at the Feed level's equal-weight marks on a mark's top
                // edge. NEUTRAL in BOTH spine modes: a low-opacity ink hairline over the blue ViewTime heatmap
                // (inbound) and over the monochrome soonest-to-expire strip (outbound) — reads "boundary here",
                // never a loud line. A SEPARATE Canvas ABOVE the heatmap (composited OVER it) and BELOW the thumb,
                // leaving the marks Canvas + thumb untouched. DECORATIVE (`.allowsHitTesting(false)`) so a tap on
                // a tick still falls through to the track-tap-to-jump on the background layer. Pure projection of
                // on-device clustering (ADR-0022 §3) — no server seam, no developed-photo access.
                if !bucketBoundaryFractions.isEmpty {
                    let usable = max(0, H - 16)   // topInset 8 each side — matches markLayout / fractionForTap
                    Canvas { ctx, size in
                        for frac in bucketBoundaryFractions {
                            let clamped = max(0, min(1, frac))
                            let y = 8 + clamped * usable
                            let rect = CGRect(x: 0, y: y - 0.75, width: size.width, height: 1.5)
                            ctx.fill(Path(rect), with: .color(StreamingTheme.Palette.ink.opacity(0.22)))
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }

                // The draggable scrubber — a FIXED-size grab (A3), CENTRED on the viewport box's centre so the two
                // are concentric. It no longer sizes to the viewport (the white box carries the on-screen extent
                // now). Translucent (`0.10`/`0.18`) so the white viewport box — drawn ABOVE it — shows through / around
                // it (the approved mock). `handleRectCentred` caps the height to the track and clamps the position
                // within it, and the ZStack is `.clipped()` below, so the handle can never paint outside the spine.
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(isDragging ? 0.18 : 0.10))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(StreamingTheme.Palette.lit, lineWidth: 1))
                    .overlay(DragGrip(horizontal: true, width: 12))
                    .frame(width: 42, height: handleH)
                    .shadow(color: .white.opacity(0.12), radius: 8)
                    .offset(y: handleTop)
                    .gesture(
                        DragGesture()
                            .onChanged { v in
                                isDragging = true
                                // A3 — the finger points at a CONTENT-centre fraction over the usable band;
                                // convert it to the TOP fraction the feed scroll consumes (top = centre −
                                // length/2), so the box stays centred under the finger and the feed scrolls so the
                                // top-visible item lands at the top. `scrollFeed` / `gridRequestScroll` map this top
                                // fraction onto an item index (the SAME index axis the marks use). Clamped to
                                // [0, 1−length] so the box never over-runs the bottom of the track.
                                let usable = max(1, H - 16)
                                let fingerCentre = max(0, min(1, (v.location.y - 8) / usable))
                                let top = fingerCentre - thumbHeightFraction / 2
                                scrollFraction = max(0, min(max(0, 1 - thumbHeightFraction), top))
                            }
                            .onEnded { _ in isDragging = false }
                    )
                    // DEV-ONLY (Item 4): the secret double-tap reset. A `TapGesture(count: 2)` recognises ONLY
                    // a discrete double-tap and never a continuous drag, and `.highPriorityGesture` lets it win
                    // a genuine double-tap without starving the DragGesture above for scrubbing (the
                    // SwiftUI drag-starvation class — drag stays the dominant continuous gesture; the tap only
                    // fires on a clean double). Attached ONLY when `onSecretReset` is non-nil, i.e. the DEBUG
                    // call site — on the production build the gesture is entirely absent.
                    .modifier(SecretResetGesture(onSecretReset: onSecretReset))
                    .accessibilityIdentifier("stream-spine-scrubber")

                // A3 — the WHITE VIEWPORT BOX: a white-bordered bracket (TRANSPARENT fill, so the heat marks show
                // straight through — it must NOT tint them) enclosing exactly the ON-SCREEN photos' marks, on the
                // marks' HEIGHT axis (`viewportBoxOnHeightAxis` maps `scrollFraction`/`thumbHeightFraction` through
                // the SAME `layout` the marks use). Shares the handle's centre (concentric by construction). Drawn
                // LAST — ABOVE the handle — so it is ALWAYS visible: at feed zoom the box is SMALLER than the fixed
                // handle, so a box drawn under the handle was fully occluded (the "only the handle shows" bug); on
                // top of the translucent handle it always reads. EXPANDED spine only. Decorative + non-hit-testing so
                // the tap-to-jump track + the handle's drag beneath it still receive taps.
                if !marks.isEmpty && viewportBox.height > 0 {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
                        .frame(width: 22, height: viewportBox.height)
                        .offset(y: viewportBox.y)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // OVERFLOW GUARD (coarse-rung fix): clip the spine to its own bounds so the thumb / marks can never
            // paint outside the spine onto the full-width photos, even in a degenerate geometry. The handle is
            // already height-clamped to the track above; this is the physical backstop.
            .clipped()
        }
    }

    // MARK: Heatmap marks (§2.2–§2.4 on inbound; soonest-to-expire on outbound)

    /// The fill for one Spine mark. INBOUND: the ViewTime black-to-HOT ramp — PURE ABSOLUTE, a function of the
    /// mark's OWN seconds only (`ViewTimeHeatmap.color` ignores `peak`; a zeroed photo is BLACK, a fully-dwelt one
    /// full red). `peak` is still threaded through for source compatibility but does NOT scale the colour — the
    /// doc once said "relative to peak / bucket average", which contradicted the pure-absolute mapping and was a
    /// standing red herring for the "column spine reads all-red" bug (AF43); the marks' seconds are the feed
    /// photo's own or the bucket's MAX member (`spineMarks`), never a peak-relative renormalisation. OUTBOUND: the
    /// monochrome soonest-to-expire brightness (ViewTime is a receive-side attention signal; the outbound strip
    /// answers "what expires next").
    private func markColor(for m: StreamViewModel.SpineMark, peak: Double) -> Color {
        // ViewTime is a receive-side attention signal; show the black-to-blue ramp on the inbound feed AND on
        // the merged `.both` feed (where attention is still the meaningful read). The pure outbound strip alone
        // gets the soonest-to-expire brightness.
        if model.side != .outbound {
            return ViewTimeHeatmap.color(value: m.viewTime, peak: peak)
        }
        return outboundBrightness(for: m.entry)
    }

    /// A glow under a strongly-viewed inbound mark so attention reads above the dark UI; none on a never-viewed
    /// (black) mark or on the outbound side. The hue is DERIVED FROM `hotColour` (a lightened red), so a
    /// strongly-viewed mark glows RED to match the ramp — `ViewTimeHeatmap.glow(value:)` owns that. Pure
    /// absolute (the photo's own seconds); `peak` is unused for colour now.
    private func glow(for m: StreamViewModel.SpineMark, peak: Double) -> Color {
        guard model.side != .outbound else { return .clear }
        return ViewTimeHeatmap.glow(value: m.viewTime)
    }

    /// Outbound: map remaining-life into brightness (soonest-to-expire = brightest) — unchanged monochrome.
    private func outboundBrightness(for p: StreamEntry) -> Color {
        let now = Date()
        let items = model.visible
        let remaining = max(0, p.expiresAt.timeIntervalSince(now))
        let maxRemaining = items.map { max(0, $0.expiresAt.timeIntervalSince(now)) }.max() ?? 1
        let frac = maxRemaining > 0 ? remaining / maxRemaining : 0
        let alpha = 0.18 + (1 - frac) * 0.72
        return Color.white.opacity(alpha)
    }

    /// The first mark index of each distinct day (newest-first), so the Canvas can draw a day tick at the TOP of
    /// the first mark of every new day — aligned to the same weighted `MarkRect.y` the marks use, so the ticks
    /// track the variable mark heights when zoomed out (a tall bucket no longer pushes the tick off-position).
    private func firstIndexPerDay(_ items: [StreamEntry]) -> [Int] {
        var out: [Int] = []
        var last: String?
        for (i, p) in items.enumerated() {
            let d = StreamViewModel.dayLabel(p.uploadedAt)
            if d != last { out.append(i); last = d }
        }
        return out
    }
}

// MARK: - Spine heatmap draw model (AF13 render-miss fix) — VALUE-typed, diffable Canvas inputs
//
// A `Canvas` renderer is an opaque closure SwiftUI cannot compare, so a `Canvas` that recolours a mark from
// INSIDE its closure can reuse its cached drawing across a data change — the AF13 device bug: a LOVED photo
// (its `effectiveHeat` pinned to the keep threshold) kept rendering DIM on the spine even though the heart was
// full red, because the heatmap Canvas never repainted the new colour. Precomputing every mark's fill + glow
// (and the day ticks) into these value types in the OBSERVED `body` scope, then handing them to an `Equatable`
// `SpineHeatmapCanvas`, makes SwiftUI's diff drive the redraw: the draw list changes exactly when a colour
// changes, so a love toggle repaints the mark hot immediately. As a bonus the `.equatable()` skips the redraw
// when the draw list is unchanged (a settled feed), strictly better than the prior redraw-on-every-body-eval.

/// One heatmap mark to paint: its rect, fill colour, optional glow (`.clear` ⇒ no glow pass), and corner radius
/// (2 for the rounded expanded marks, 0 for the sharp compressed sliver). `Equatable` so the enclosing Canvas
/// re-renders precisely when a mark's geometry OR colour changes.
struct SpineMarkDraw: Equatable {
    let rect: CGRect
    let fill: Color
    let glow: Color
    let cornerRadius: CGFloat
}

/// One day tick to paint on the expanded spine: the glyph ("T" for Today, "·" for a later day) and its origin.
struct SpineDayTickDraw: Equatable {
    let glyph: String
    let at: CGPoint
}

/// The single GPU-backed `Canvas` that folds every heatmap mark (+ glow + day ticks) into one draw pass
/// (AUDIT #2). `Equatable` on its value-typed inputs so SwiftUI redraws it exactly when the drawing changes —
/// the AF13 fix: a love recolour now repaints, and an unchanged feed skips the redraw. DECORATIVE — the caller
/// attaches `.allowsHitTesting(false)` so taps fall through to the track-tap-to-jump beneath it.
struct SpineHeatmapCanvas: View, Equatable {
    let marks: [SpineMarkDraw]
    let dayTicks: [SpineDayTickDraw]
    let tickColor: Color

    var body: some View {
        Canvas { ctx, _ in
            // GLOW pass first (drawn under the marks) so a strongly-viewed mark haloes the dark UI.
            for m in marks where m.glow != .clear {
                ctx.drawLayer { layer in
                    layer.addFilter(.shadow(color: m.glow, radius: 4))
                    layer.fill(Path(roundedRect: m.rect, cornerRadius: m.cornerRadius), with: .color(m.glow))
                }
            }
            // The mark bodies.
            for m in marks {
                ctx.fill(Path(roundedRect: m.rect, cornerRadius: m.cornerRadius), with: .color(m.fill))
            }
            // DAY TICKS — resolved to a sized `Text` in the same Canvas.
            for t in dayTicks {
                let text = ctx.resolve(Text(t.glyph)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tickColor))
                ctx.drawLayer { layer in
                    layer.addFilter(.shadow(color: .black, radius: 3))
                    layer.draw(text, at: t.at, anchor: .topLeading)
                }
            }
        }
    }
}

// MARK: - SecretResetGesture (Item 4) — DEV-ONLY double-tap-to-zero-ViewTime on the scrubber thumb
//
// Attaches a high-priority double-tap to the thumb ONLY when a reset closure is supplied (the DEBUG call
// site). When `onSecretReset` is nil — the production build, where `StreamView` passes nil — it attaches
// NOTHING, so the double-tap has no effect at all (defence in depth on top of the `#if DEBUG` gate). The
// `count: 2` tap recognises only a discrete double-tap and never a drag, and `.highPriorityGesture` lets it
// win a clean double-tap without starving the thumb's continuous scrub DragGesture.
private struct SecretResetGesture: ViewModifier {
    let onSecretReset: (() -> Void)?

    func body(content: Content) -> some View {
        if let onSecretReset {
            content.highPriorityGesture(TapGesture(count: 2).onEnded { onSecretReset() })
        } else {
            content
        }
    }
}
