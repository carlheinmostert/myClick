import SwiftUI

// MARK: - TimelineSpine — the left-edge ViewTime attention heatmap + a true scrollbar thumb (ADR-0022)
//
// A projection of per-photo state onto a vertical time axis (newest TOP, oldest bottom — time runs downward,
// §2.1). It is two things at once (ADR-0022):
//
//   1. A ViewTime ATTENTION heatmap (§2.2–§2.4). The strip is NO LONGER a binary seen/unseen flag. A single
//      hue (RED — `ViewTimeHeatmap.hotColour == (1, 0, 0)`) carries it: a never-viewed photo is BLACK; the
//      more you have viewed a photo, the brighter RED it glows. The scale is PURE ABSOLUTE: a mark's colour is
//      a function of its OWN seconds only — `ViewTimeHeatmap.color(value:peak:)` IGNORES `peak` entirely and
//      nothing renormalises against the stream. (This doc long claimed the opposite — a scale "RELATIVE to the
//      user's own stream", "scaled against" the peak. It never matched the code, and `markColor`'s own
//      docstring names it a standing red herring for bug AF43. `peak` is threaded through the call sites for
//      source compatibility only.) Zoomed-out rows that cover several photos project ONE mark = the AVERAGE of
//      those photos' effective heat — AF59 changed this from the MAX: marks are now one-per-rendered-GRID-ROW
//      and re-flow with the pinch, and an average moves whenever ANY member's heat moves, so every heart lands
//      on screen (a MAX left the pixel unchanged when you unhearted 2 of 14). On the OUTBOUND side, where the
//      question is time-to-expiry not attention, the strip keeps its monochrome soonest-to-expire brightness
//      (ViewTime is a receive-side attention signal). It is a pure projection of the view-model's `visible` set
//      + the on-device-only `viewTimes` — never a positional region fill — so when the feed reorders each
//      photo's mark travels with it (data-model §9.2).
//
//   2. A TRUE scrollbar thumb (§2.5). The grabbable handle is a FIXED-size grab (A3 — `fixedHandlePts`), no
//      longer viewport-proportional; the ON-SCREEN EXTENT is carried by the marks themselves (AF70, below).
//      Dragging it SCROLLS the feed (the dead-wire fix): the drag writes `scrollFraction`, which the view's
//      `ScrollViewReader` now reads to `scrollTo`. A drag-vs-auto-track guard (`isDragging`) stops the
//      feed-driven thumb update and the drag handler from fighting each other.
//
//   3. AF70/AF71 — the on-screen extent is PER-GLYPH TREATMENT, not a box. The white viewport BOX (a bordered
//      rectangle bracketing the visible span) is GONE as a drawn view; `viewportBoxOnHeightAxis` survives only
//      as the source of the handle's / sliver tick's CENTRE. Instead the marks that are actually on screen are
//      FILLED WHITE, so the extent is read off the heatmap itself. ONE rule, no exceptions and no spine-mode
//      flag: IN VIEW ⇒ WHITE, out of view ⇒ its own heat. The collapsed sliver and the expanded spine therefore
//      paint IDENTICALLY (AF71 — an outline language for marks fat enough to hold a border used to live here,
//      chosen off the glyph's rect; the ~5pt sliver could never hold a border and past ~115 photos the expanded
//      marks are too thin either, so the fill was already the common case and the second language earned
//      nothing). Fully zoomed out EVERY mark is in view, so the whole strip goes white — the honest read of the
//      rule, and what the founder asked for looking at it.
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
    ///
    /// The fraction is spread over `count - 1` STEPS, not `count` items: 0 lands on the first item and 1 on the
    /// LAST. `fraction(forIndex:count:)` is the exact inverse and must stay tied to this — see its note on the
    /// second, `total`-denominated convention that shares this same `CGFloat`.
    static func index(forFraction frac: CGFloat, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let clamped = max(0, min(1, frac))
        let idx = Int((CGFloat(count - 1) * clamped).rounded())
        return max(0, min(count - 1, idx))
    }

    /// The exact INVERSE of `index(forFraction:count:)` — the fraction that maps back onto `idx`. Divides by
    /// `count - 1` (the number of STEPS), NOT by `count`, because that is the spread `index(forFraction:)` uses;
    /// a `count` denominator round-trips one item short at the bottom of the feed. `count <= 1` (nothing to
    /// travel over) ⇒ 0. `idx` is clamped into `0 ..< count`.
    ///
    /// WHY THIS EXISTS AS A NAMED FUNCTION rather than an inline division: tap-to-jump's whole correctness is
    /// that its answer survives the trip back through `index(forFraction:)` at the far end of the wire
    /// (`StreamGridView.Coordinator.scrollGrid`). An inline `k / (n - 1)` at the tap site and the `n - 1` inside
    /// `index(forFraction:)` are one silent edit away from disagreeing, and the disagreement is invisible until
    /// someone taps the oldest mark. One named inverse, round-trip-tested.
    ///
    /// NOTE THE OTHER CONVENTION on this same `CGFloat`. The FEED publishes `viewportTopFraction` =
    /// `firstVisibleIndex / total` — a `total` denominator, one step off this one at the extremes. This inverse
    /// deliberately matches `index(forFraction:)`, the function that actually consumes a JUMP, because a jump's
    /// fraction is a transient COMMAND and never stored state: what settles on the bridge afterwards is the
    /// honest post-jump `viewportTopFraction` the grid re-publishes for itself.
    ///
    /// NOT FOR THE THUMB DRAG, on both counts. This is DISCRETE — it answers a whole photo's fraction, and at the
    /// feed level one photo is one mark, so routing a drag through it would quantise the drag to marks (the
    /// behaviour the founder explicitly rejected). And a drag writes STORED state, not a command, so it owes the
    /// `total` convention. `indexFractionForHeightY` is the drag's function; see its note.
    static func fraction(forIndex idx: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        let clamped = max(0, min(count - 1, idx))
        return CGFloat(clamped) / CGFloat(count - 1)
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

    // MARK: - A3 — the HEIGHT-AXIS bridge (the marks-alignment fix)
    //
    // ROOT CAUSE the earlier model had: the heat MARKS are laid out on a WEIGHTED-HEIGHT axis (`markLayout` splits
    // the track by each block's RENDERED height in points), but the draggable HANDLE and the white viewport box
    // were positioned on a photo-INDEX/COUNT axis (`firstVisibleIndex/total`, `visibleCount/total`). Those two axes
    // diverge whenever tile heights vary — the masonry grid of mixed portrait/landscape cells, and unequal buckets
    // when zoomed out — so the handle/box slid off the marks. The fix maps the index-axis scroll fraction the feed
    // publishes (and the drag writes) THROUGH the same weighted mark layout, so everything positioned here lands in
    // the marks' own height space, at every zoom. `viewportTopFraction`/`viewportLengthFraction` still produce the
    // index fractions (the bridge feeds them into `scrollFraction`/`thumbHeightFraction`); `heightYForIndexFraction`
    // is the bridge onto the marks' height axis the old box/handle skipped.
    //
    // AF70 amends this: the white BOX is no longer drawn, so of the two things A3 aligned only the HANDLE is still
    // positioned here. `viewportBoxOnHeightAxis` is retained because the handle's centre (and the sliver's tick) is
    // derived from the box's span — the box became a computed value, not a shape. The on-screen extent it used to
    // draw is now per-glyph treatment on the marks themselves, which are already on this axis by construction.

    /// The FIXED handle length in points (A3) — a standard, comfortable grab, INDEPENDENT of the viewport. The
    /// handle no longer scales with the visible window; the on-screen extent is carried by the TREATED MARKS
    /// (AF70 — it was the white viewport box until that box was deleted). Capped to the track by
    /// `handleRectCentred`.
    static let fixedHandlePts: CGFloat = 44

    // AF70 — `minViewportFraction` (a 0.02 floor on the box length) is DELETED, not moved. It existed for ONE
    // reason its own docstring stated: keep the drawn white BOX visible when zoomed in. That box is gone (the
    // extent is per-glyph treatment now), and decomposed onto the glyphs the floor became a COUNTABLE LIE — 500
    // photos with 3 on screen is 3/500 = 0.006, floored to 0.02, which lights TEN glyphs for THREE photos (an
    // AF66 clone: an oracle that disagrees with the thing it claims to describe). It was ALSO the last obstacle
    // to the integer recovery in `inViewMarkRange`: `botFraction * total == firstVisibleIndex + visibleCount` is
    // an exact integer ONLY while both fractions share the `total` denominator, and a floored length breaks that
    // identity outright. The length is now the honest `visibleCount / total`.

    /// The handle/box TOP as a content fraction (0 = newest/top, 1 = oldest/bottom): `firstVisibleIndex / total` —
    /// the index fraction the FEED publishes (the top-most VISIBLE item's index). Mapped onto the marks' height
    /// axis by `heightYForIndexFraction`; NOT drawn directly on an index axis (the drift bug). Clamped [0,1]; a
    /// non-positive total pins to 0 (top).
    static func viewportTopFraction(firstVisibleIndex: Int, total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        return max(0, min(1, CGFloat(firstVisibleIndex) / CGFloat(total)))
    }

    /// The on-screen EXTENT as a content fraction: the honest `visibleCount / total`, clamped [0, 1] — no floor
    /// (AF70; see the note above). `visibleCount >= total` (everything on screen) ⇒ 1. A non-positive total ⇒ 1.
    /// Feeds two consumers that need it EXACT: `viewportBoxOnHeightAxis` (whose box now survives only as the
    /// handle's / sliver tick's centre) and `inViewMarkRange`, whose integer recovery depends on this sharing the
    /// `total` denominator with `viewportTopFraction`.
    static func viewportLengthFraction(visibleCount: Int, total: Int) -> CGFloat {
        guard total > 0 else { return 1 }
        return max(0, min(1, CGFloat(visibleCount) / CGFloat(total)))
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
    /// height axis (what the heat marks are drawn on) that the old index-axis box/handle skipped.
    /// `indexFractionForHeightY` is the exact CONTINUOUS inverse — the direction a thumb drag needs, because a
    /// finger's truth is a height — and the two must stay tied to each other. `memberCounts` is
    /// each mark's photo count (`SpineMark.memberCount`) — all 1 at the Feed level (⇒ a linear map over uniform
    /// marks), the bucket sizes when zoomed out. An empty layout yields the top inset (no marks to map).
    static func heightYForIndexFraction(_ frac: CGFloat, layout: [MarkRect], memberCounts: [Int],
                                        topInset: CGFloat) -> CGFloat {
        let n = min(layout.count, memberCounts.count)
        guard n > 0 else { return topInset }
        let m = locate(frac, memberCounts: memberCounts, limit: n)
        return layout[m.index].y + m.within * layout[m.index].height
    }

    // MARK: - AF70 — the ONE walk over the marks (the "no second oracle" rule)
    //
    // The white viewport BOX is gone; the on-screen extent is now painted ONTO the marks. That means two things
    // read the same span: `heightYForIndexFraction` (a continuous Y, for the handle's centre) and
    // `inViewMarkRange` (a discrete glyph SET, for the treatment). They MUST come off the same traversal.
    // A second, independently-written walk is how AF66 shipped an oracle that confidently disagreed with the
    // thing it described — so `markAt` below is the single primitive both sit on, and there is no other.

    /// The total photo count the marks cover — the denominator every fraction on this axis shares. `max(1, …)`
    /// so a degenerate layout can never divide by zero.
    private static func totalPhotos(memberCounts: [Int], limit: Int) -> Int {
        max(1, memberCounts.prefix(limit).reduce(0) { $0 + max(1, $1) })
    }

    /// THE WALK (AF70). Find the mark containing `photoPosition` (a position on the photo axis, 0 ..< total) and
    /// how far INTO that mark it falls (0…1). Half-open by construction — `photoPosition < end` — so an exact
    /// integer position lands in the mark that CONTAINS that photo, never the next one. A position at or past the
    /// end falls through to the last mark's bottom edge, which is the `(n-1, 1)` the interpolating caller wants.
    private static func markAt(photoPosition: CGFloat, memberCounts: [Int],
                               limit: Int) -> (index: Int, within: CGFloat) {
        var cursor = 0
        for i in 0..<limit {
            let count = max(1, memberCounts[i])
            let end = cursor + count
            if photoPosition < CGFloat(end) {
                let within = max(0, min(1, (photoPosition - CGFloat(cursor)) / CGFloat(count)))
                return (i, within)
            }
            cursor = end
        }
        return (limit - 1, 1)
    }

    /// Locate an INDEX FRACTION (0…1 over the total photo count) on the marks, via the one walk. The INTERPOLATING
    /// entry point: it keeps `within` as a continuous fraction, which is exactly what a smooth Y wants and exactly
    /// what a glyph INDEX must not trust (see `inViewMarkRange`).
    private static func locate(_ frac: CGFloat, memberCounts: [Int], limit: Int) -> (index: Int, within: CGFloat) {
        let total = totalPhotos(memberCounts: memberCounts, limit: limit)
        let target = max(0, min(CGFloat(total), frac * CGFloat(total)))
        return markAt(photoPosition: target, memberCounts: memberCounts, limit: limit)
    }

    /// The photo-axis epsilon for the integer recovery below. Sits ~7 orders of magnitude ABOVE the real float
    /// error (`fraction * total` lands within ~4e-13 of the integer) and ~6 orders BELOW one photo — so it always
    /// absorbs the noise and can never reach the next glyph.
    private static let photoEpsilon: CGFloat = 1e-6

    /// The marks currently ON SCREEN — the glyph set BOTH renderings treat (AF70). Off the SAME walk as
    /// `heightYForIndexFraction`, so the treated glyphs and the handle's centre can never disagree.
    ///
    /// THE INTEGER RECOVERY — the obvious patch is wrong twice over, so this is spelled out:
    ///
    ///   The feed publishes `topFraction = firstVisibleIndex/total` and `lengthFraction = visibleCount/total`.
    ///   Multiplying back by `total` SHOULD return the integers exactly, and mostly does — but not always:
    ///   `14/97 * 97 == 13.999999999999998`, and the walk's half-open `position < end` then answers mark 13
    ///   rather than 14. A WHOLE GLYPH WRONG. This cannot happen through `heightYForIndexFraction`, because there
    ///   the epsilon is interpolated and lands sub-pixel — taking an INDEX off the same walk is what promotes an
    ///   invisible float error into a visibly wrong glyph. That is precisely AF66's shape, which is why the top
    ///   edge gets `+photoEpsilon` before `.rounded(.down)` and not a bare `Int(…)`.
    ///
    ///   `.rounded()` on both edges is the tempting fix and it is WRONG under a thumb drag: a drag writes a
    ///   CONTINUOUS `topFraction`, so `topFraction * total` is a genuine real like 13.7 — where rounding lights
    ///   glyph 14 and drops 13, which is still half on screen. It flips at every midpoint, so a slow drag
    ///   shimmers. Floor-with-epsilon keeps the partially-visible top glyph lit, monotonically.
    ///
    ///   The bottom edge is EXCLUSIVE (`botFraction * total == firstVisibleIndex + visibleCount` is one PAST the
    ///   last visible photo), so it needs `.rounded(.up) - 1`, with `-photoEpsilon` pushing the same way: away
    ///   from spuriously swallowing the next glyph. Both epsilons widen nothing; each only cancels float noise.
    ///
    /// EVERY in-view mark is returned, with NO all-in-view special case (AF71). A `firstMark == 0 && lastMark ==
    /// n-1 ⇒ empty` guard used to close this function, borrowed from the native-scrollbar convention (no thumb
    /// when there is nothing to scroll to). It was wrong twice over: the founder wants the strip WHITE when
    /// zoomed fully out ("they all really should be white because we've zoomed out that far"), and — the latent
    /// bug it concealed — with UNEQUAL buckets a viewport can SPAN the first and last mark while showing almost
    /// nothing (counts [100, 1, 100]: photos 99/100/101 land in marks 0, 1 and 2), so it blanked the treatment
    /// for a viewport showing 1.5% of the feed. The literal rule — in view ⇒ white — has no such hole.
    static func inViewMarkRange(topFraction: CGFloat, lengthFraction: CGFloat,
                                memberCounts: [Int], limit: Int) -> Range<Int> {
        let n = min(limit, memberCounts.count)
        guard n > 0 else { return 0..<0 }
        let total = totalPhotos(memberCounts: memberCounts, limit: n)
        let topF = max(0, min(1, topFraction))
        let botF = max(topF, min(1, topF + max(0, lengthFraction)))
        // A zero-LENGTH viewport is an EMPTY half-open interval `[a, a)`, which covers no photos. It needs its own
        // guard because the two edges below are recovered INDEPENDENTLY, and independent edges disagree about an
        // empty interval: at `a == 1.5` they would answer "glyph 1", at `a == 2.0` they would answer "nothing".
        // Neither is meaningful, so decide it here rather than let the arithmetic pick per-position.
        guard botF > topF else { return 0..<0 }

        let firstPhoto = max(0, min(total - 1, Int((topF * CGFloat(total) + photoEpsilon).rounded(.down))))
        let lastPhoto = max(-1, min(total - 1, Int((botF * CGFloat(total) - photoEpsilon).rounded(.up)) - 1))
        guard lastPhoto >= firstPhoto else { return 0..<0 }

        let firstMark = markAt(photoPosition: CGFloat(firstPhoto), memberCounts: memberCounts, limit: n).index
        let lastMark = markAt(photoPosition: CGFloat(lastPhoto), memberCounts: memberCounts, limit: n).index
        return firstMark ..< (lastMark + 1)
    }

    /// The VIEWPORT SPAN on the marks' HEIGHT axis (A3): its top/bottom are the index-axis `topFraction` and
    /// `topFraction + lengthFraction` mapped through `heightYForIndexFraction`, so the span covers exactly
    /// `[topOfFirstVisibleMark … bottomOfLastVisibleMark]` and can never drift off the marks. Reuses `MarkRect`
    /// (y + height). An empty layout yields a zero-height span at the inset (no NaN, no overflow).
    ///
    /// AF70 — this no longer describes anything DRAWN (the white box it was named for is deleted; the extent is
    /// per-glyph treatment now). It survives because its CENTRE is what positions the handle and the sliver's
    /// tick. Kept as a continuous span rather than reusing `inViewMarkRange`'s glyph set deliberately: a centre
    /// wants the smooth interpolated value, and quantising it to whole glyphs would make the handle step.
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
    /// carries the grab; the true on-screen extent is carried by the TREATED MARKS (AF70 — formerly the white box,
    /// whose span this still reads for the CENTRE). The handle sits concentric with that span in the interior and
    /// simply stops at the track edge at the extremes. A non-positive track yields a zero-height handle at the inset.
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
    //
    // OCD-T12 — A TAP TARGETS THE MARK YOU TOUCHED. The founder's rule, and his reasoning: touching a thing
    // should go to that thing.
    //
    // THE AXIS BUG THIS REPLACES. The tap used to answer a PROPORTIONAL HEIGHT fraction — `(y - topInset) /
    // usable`, how far down the TRACK the finger landed. Every consumer of that number treats it as an INDEX
    // fraction: `scrollGrid` feeds it straight to `index(forFraction:count:)` over the flat photo count, and the
    // feed publishes the same variable as `firstVisibleIndex / total`. The two axes are the SAME number only
    // when every mark is the same height AND covers the same number of photos. They are not: at the feed level
    // marks carry their photo's own true-aspect row height (AF48 — a portrait mark is honestly taller than a
    // landscape one), and zoomed out an unmeasured block falls back to an estimate while its neighbours use
    // measured heights. So the further the mix from uniform, the further the feed landed from the finger. The
    // fix is not a better proportional mapping — it is to stop asking a proportional question at all.
    //
    // THE THUMB DRAG CARRIED THE SAME BUG, on the same line of reasoning, and is fixed in its own section below
    // ("Thumb drag"). The two fixes diverge deliberately: a TAP is discrete and may land on the touched mark's
    // first photo, but a DRAG must stay SMOOTH under the finger, so it converts the same height to a CONTINUOUS
    // index fraction rather than quantising to a mark.

    /// The MARK A FINGER LANDS ON: the index into `layout` whose rect contains `y`. The whole of "the mark you
    /// touched" (OCD-T12).
    ///
    /// TWO GESTURES SHARE THIS, and that sharing is the point. A TAP takes the mark and jumps to its first photo
    /// (`fractionForTap`); a DRAG takes the same mark and interpolates CONTINUOUSLY within it
    /// (`indexFractionForHeightY`). Both therefore agree, by construction, about which mark owns a given y —
    /// there is no second "which mark is the finger over" oracle to drift (AF70). Named for the tap because the
    /// tap fix introduced it; it is gesture-agnostic.
    ///
    /// THERE IS NO "BETWEEN TWO MARKS" CASE, by construction. `markLayout` TILES the band
    /// `[topInset, topInset + usable]` contiguously — each mark's rect begins exactly where the previous one
    /// ended — so every y inside the band is inside exactly one mark. (The 1pt gap the renderer carves off each
    /// mark's BOTTOM for visual separation is a DRAWING inset applied to `layout[i].height`, not a hole in the
    /// layout; that pixel belongs to the mark above it, which is the mark the finger was aiming at.)
    ///
    /// The only y values outside the band are the two `topInset` strips, and both CLAMP to the nearest mark:
    /// above the first ⇒ mark 0 (Now/newest), below the last ⇒ the last mark (oldest). That is exactly what the
    /// old proportional mapping did at the track's two ends, so the extremes are unchanged.
    ///
    /// An empty layout has no mark to land on ⇒ nil. A DEGENERATE layout (zero-height marks — an unmeasured
    /// track) has no bands to discriminate between ⇒ 0, matching the old mapping's non-positive-track answer.
    static func markIndexForTap(y: CGFloat, layout: [MarkRect]) -> Int? {
        guard let first = layout.first, let last = layout.last else { return nil }
        guard last.y + last.height > first.y else { return 0 }
        for (i, rect) in layout.enumerated() where y < rect.y + rect.height { return i }
        return layout.count - 1
    }

    /// The FIRST photo a mark covers on the FLAT photo axis — the running sum of the member counts BEFORE it.
    /// For a TAP that photo is the jump's anchor, so "go to the mark" means "put the mark's first photo at the
    /// viewport top" (the `.top` anchor every scroll path here uses). For a DRAG it is the BASE the continuous
    /// position is measured from — `indexFractionForHeightY` adds `within × memberCount` to it — so the two
    /// gestures share one answer for where a mark begins. `max(1, …)` per member count mirrors THE WALK
    /// (`markAt`), so a degenerate zero-count mark still occupies one photo slot in both and the two can never
    /// disagree about where a mark starts. `limit` bounds the walk to the marks actually laid out.
    static func firstPhotoIndex(ofMark mark: Int, memberCounts: [Int], limit: Int) -> Int {
        let n = min(max(0, limit), memberCounts.count)
        return memberCounts.prefix(max(0, min(mark, n))).reduce(0) { $0 + max(1, $1) }
    }

    /// Map a TAP's y within the spine onto the scroll fraction that jumps the feed to THE MARK THE FINGER
    /// TOUCHED (OCD-T12) — find the mark under `y` on the marks' own weighted-height layout, then answer the
    /// INDEX fraction of that mark's first photo, which is the axis every consumer of this value actually reads.
    ///
    /// NOTE WHAT IS NOT A PARAMETER: `trackHeight` and `topInset`. They were the old proportional mapping's
    /// entire input; here they are already baked into `layout` (which `markLayout` built from those same two
    /// values), so passing them again could only ever introduce a disagreement between the marks the user sees
    /// and the band the tap is measured against. The layout IS the track now.
    ///
    /// The returned fraction is in `index(forFraction:count:)`'s convention (see `fraction(forIndex:count:)`),
    /// because that is the function at the far end of the wire: the expanded spine's track-tap hands this to
    /// `onTrackJump` → `gridRequestScroll(toFraction:)` → `scrollGrid`, which maps it back onto a flat item
    /// index. `memberCounts` sums to that SAME flat photo count at every zoom — the marks partition
    /// `model.visible` and the grid's one continuous section IS `model.visible` — so the round trip is exact.
    /// No marks ⇒ 0 (nothing to jump to; the consumer no-ops on an empty feed anyway).
    static func fractionForTap(y: CGFloat, layout: [MarkRect], memberCounts: [Int]) -> CGFloat {
        let n = min(layout.count, memberCounts.count)
        guard n > 0, let mark = markIndexForTap(y: y, layout: layout) else { return 0 }
        // `min(mark, n - 1)` matters only if `layout` outruns `memberCounts` (it never does — both come off
        // `spineMarks`); a tap in that phantom tail resolves to the last COUNTED mark rather than off the end.
        let first = firstPhotoIndex(ofMark: min(mark, n - 1), memberCounts: memberCounts, limit: n)
        return fraction(forIndex: first, count: totalPhotos(memberCounts: memberCounts, limit: n))
    }

    /// Whether a tap at `y` falls on the grabbable THUMB HANDLE rather than a cold spot on the track. The handle
    /// spans `[handleTop, handleTop + handleHeight]`. A tap on the handle must be left to the thumb's own
    /// drag-to-scrub / dev double-tap gestures (gesture arbitration — the track-tap excludes the handle's hit
    /// area so it never steals those). A small `slop` pads the handle so a near-miss still favours the handle.
    static func tapHitsHandle(y: CGFloat, handleTop: CGFloat, handleHeight: CGFloat, slop: CGFloat = 6) -> Bool {
        y >= (handleTop - slop) && y <= (handleTop + handleHeight + slop)
    }

    // MARK: - Thumb drag — the DRAG half of the OCD-T12 axis bug (the tap's sibling)
    //
    // THE SAME CONFLATION THE TAP HAD, on the other gesture. The drag read the finger as `(y - topInset) /
    // usable` — a PROPORTIONAL HEIGHT fraction, how far down the TRACK the finger sits — and wrote it straight
    // into `scrollFraction`, which every consumer downstream reads as an INDEX fraction: the thumb renders
    // through `heightYForIndexFraction` (which multiplies by the photo total), the feed scrolls through
    // `index(forFraction:count:)`, and the feed re-publishes the same slot as `firstVisibleIndex / total`. The
    // two axes are the same number only when every mark is the same height AND covers the same number of
    // photos. AF48 broke exactly that at NORMAL zoom — every photo gets its own true-aspect row height, so a
    // portrait mark is honestly taller than a landscape one — so this was never a zoomed-out-only artefact.
    //
    // WHAT THE FOUNDER CHOSE. The drag FOLLOWS THE FINGER SMOOTHLY on the height axis, and the feed follows as
    // closely as it can. Landing slightly off the mark you stopped on is ACCEPTED — that was already the
    // behaviour, and it is made deliberate here rather than accidental.
    //
    // WHAT HE RULED OUT, AND WHY THAT DECIDES THE IMPLEMENTATION. Quantise-to-marks was explicitly rejected: it
    // turns a drag into a series of jumps. That rejection also rules out the two DISCRETE functions a reader
    // will reach for first — `fractionForTap` and `fraction(forIndex:count:)`. Both answer a WHOLE photo's
    // fraction, and at the FEED level (`memberCounts` all 1) one photo IS one mark, so either would quantise
    // the drag to marks: the rejected behaviour exactly, felt as a stutter whose step size varies row by row
    // with each photo's aspect. A drag needs the CONTINUOUS inverse — the same reasoning
    // `viewportBoxOnHeightAxis` already records for why the handle's centre is not quantised to whole glyphs.
    //
    // NO SECOND ORACLE (AF70). `indexFractionForHeightY` is built on the primitives the TAP uses —
    // `markIndexForTap` for which mark owns a y, `firstPhotoIndex` for where that mark starts, `totalPhotos`
    // for the denominator — so a drag and a tap can never disagree about which mark a given y belongs to.

    /// The exact CONTINUOUS INVERSE of `heightYForIndexFraction`: map a track Y on the marks' weighted-height
    /// layout back onto the INDEX FRACTION (0…1 over the total photo count) that renders there. This is what the
    /// thumb DRAG needs — the finger's truth is a HEIGHT, and every consumer of `scrollFraction` reads an INDEX.
    /// Converting here means the two maps cancel for the thumb (it slides back under the finger) while the feed
    /// finally receives the axis it actually consumes.
    ///
    /// CONTINUOUS IS THE POINT, not an implementation detail: `within` stays a real fraction of the mark instead
    /// of collapsing to the mark's first photo, so a slow drag yields a smoothly-varying fraction and the handle
    /// slides rather than stepping between marks. See the section note above for why the discrete siblings
    /// (`fractionForTap`, `fraction(forIndex:count:)`) are the wrong tool here.
    ///
    /// THE `total` DENOMINATOR, deliberately. This inverts `heightYForIndexFraction`, whose `frac * total` is the
    /// convention `viewportTopFraction` (`firstVisibleIndex / total`) publishes into this same slot — the OTHER
    /// convention from `fraction(forIndex:count:)`'s `count - 1` (see its note). `total` is the right one here
    /// because a drag writes STORED thumb state, which `inViewMarkRange`'s integer recovery also reads and which
    /// the feed's own auto-track publish must agree with — not the transient jump COMMAND a tap emits.
    ///
    /// NOTE WHAT IS NOT A PARAMETER, for the same reason `fractionForTap` says it: `trackHeight` and `topInset`
    /// are already baked into `layout`, and passing them again could only introduce a disagreement between the
    /// marks the user sees and the band the finger is measured against. The layout IS the track.
    ///
    /// A y above the band clamps to 0 (Now/newest) and below it to 1 (oldest) — the same clamping
    /// `markIndexForTap` gives a tap. No marks, or a degenerate zero-height layout, ⇒ 0 (no NaN, no divide).
    static func indexFractionForHeightY(_ y: CGFloat, layout: [MarkRect], memberCounts: [Int]) -> CGFloat {
        let n = min(layout.count, memberCounts.count)
        guard n > 0, let mark = markIndexForTap(y: y, layout: layout) else { return 0 }
        // `min(mark, n - 1)` matters only if `layout` outruns `memberCounts` (it never does — both come off
        // `spineMarks`); a drag into that phantom tail resolves to the last COUNTED mark rather than off the end.
        let m = min(mark, n - 1)
        let rect = layout[m]
        // A degenerate (zero-height) mark has no interior to interpolate across — pin to its start rather than
        // divide by zero. A wholly-degenerate layout already answers mark 0, so that case yields 0 overall.
        let within = rect.height > 0 ? max(0, min(1, (y - rect.y) / rect.height)) : 0
        let first = firstPhotoIndex(ofMark: m, memberCounts: memberCounts, limit: n)
        // `max(1, …)` mirrors THE WALK (`markAt`) and `firstPhotoIndex`, so a degenerate zero-count mark occupies
        // the same one photo slot in all three and they can never disagree about where the next mark begins.
        let photoPosition = CGFloat(first) + within * CGFloat(max(1, memberCounts[m]))
        return max(0, min(1, photoPosition / CGFloat(totalPhotos(memberCounts: memberCounts, limit: n))))
    }
}

// MARK: - SpineHandleTuning — the scrubber handle's five feel values, live-tunable on glass (AF71)

/// The handle's five feel values — how WIDE, how SOLID (`fill`), how heavy the RIM, how strong the GLOSS, and
/// how dark the SHADOW — held in one shared observable so on-screen sliders can move them while the REAL spine
/// renders. AF71's remaining question is TASTE, not mechanism: Carl has settled the DIRECTION of every one of
/// these ("more handle-like", "not as transparent", "a bit more glazed") but not the AMOUNT. Feel values never
/// get the build → iPhone → guess loop; they get a variant flipper.
///
/// TWO SURFACES MOVE THESE, and the second one is the one that gets used (AF80):
///   * Settings > Developer > Feel — on the REAL app, on the REAL Stream, reachable on a signed-in device.
///     Persisted via `AppSettings.spineHandleWidth` / `.spineHandleFill` / `.spineHandleRim` /
///     `.spineHandleGloss` / `.spineHandleShadow`, which seed this object at launch and write through on every
///     slider move. THIS is the reachable one.
///   * The `-StreamSpineHandleRepro` rig (AF71) — a sim rig. The sim cannot sign in (AF75), so Carl has never
///     touched these five sliders. Kept, but redundant; see AF80's report.
///
/// THE DEFAULTS ARE THE SHIPPED VALUES — the `default*` statics, the single home for all five numbers.
/// Production never mutates this object EXCEPT through `AppSettings`'s seed + write-through, and that seed is
/// the default itself until a slider actually moves, so the spine renders bit-identically to the constants these
/// replaced on any install where Carl has not tuned it.
///
/// AN OBSERVABLE, DELIBERATELY — the same reasoning `GlazeTuning` (AF69) records, and it applies harder here:
/// `TimelineSpine.body` and `StreamView.body` both sit ON the type-checker's expression budget, so threading
/// five init params through `StreamView` → `TimelineSpine` walks straight into a known failure. An observable
/// needs ZERO call-site changes.
final class SpineHandleTuning: ObservableObject {
    static let shared = SpineHandleTuning()

    // THE DEFAULTS LIVE HERE, ONCE — read by the `@Published` seeds below, by `AppSettings`'s persisted
    // override, by the Settings > Developer > Feel resets and their labels, and by the AF71 rig's header. Never
    // restate one of these literals; derive it. See the AF73 note on `GlazeTuning`.

    /// How WIDE the thumb is. THE SHIPPED VALUE: 38, down from 42 (AF71). This is what "overhang" meant — the
    /// gutter is `Metrics.spineWidth` (46) and the spine `.clipped()`s anything past its bounds, so a 42pt thumb
    /// left 2pt a side and the old white glow was ~75% clipped away. 38 leaves the dark shadow 4pt a side to
    /// read INSIDE the clip. Carl declined widening the gutter, so the thumb gives up the room instead.
    static let defaultWidth: CGFloat = 38
    /// How SOLID the interior is — white's opacity at rest. THE SHIPPED VALUE.
    static let defaultFill: Double = 0.22
    /// How heavy the RIM is, in points of `Palette.lit` stroke. THE SHIPPED VALUE.
    static let defaultRim: CGFloat = 1.5
    /// How strong the GLOSS is — the specular face's white at the top edge. THE SHIPPED VALUE.
    static let defaultGloss: Double = 0.22
    /// How dark the SHADOW is — black's opacity in the outer shadow. THE SHIPPED VALUE.
    static let defaultShadow: Double = 0.55

    /// The LIVE width — starts at `defaultWidth`, moved by Settings > Developer > Feel or the AF71 rig.
    @Published var width: CGFloat = SpineHandleTuning.defaultWidth
    /// The LIVE fill — starts at `defaultFill`, moved by Settings > Developer > Feel or the AF71 rig.
    @Published var fill: Double = SpineHandleTuning.defaultFill
    /// The LIVE rim — starts at `defaultRim`, moved by Settings > Developer > Feel or the AF71 rig.
    @Published var rim: CGFloat = SpineHandleTuning.defaultRim
    /// The LIVE gloss — starts at `defaultGloss`, moved by Settings > Developer > Feel or the AF71 rig.
    @Published var gloss: Double = SpineHandleTuning.defaultGloss
    /// The LIVE shadow — starts at `defaultShadow`, moved by Settings > Developer > Feel or the AF71 rig.
    @Published var shadow: Double = SpineHandleTuning.defaultShadow

    private init() {}
}

// MARK: - ScrubberHandle — the glazed thumb (AF71)

/// The scrubber's face. EXTRACTED as its own view, not piled onto `TimelineSpine.body`, because that body sits
/// ON the type-checker's expression budget (the house rule for this surface).
///
/// GLAZED MEANS HIGHLIGHTS, NOT MATERIAL. This takes exactly ONE cue from `LensChipGlass` (PublishBandRack) —
/// its fixed bright top-edge lip, plus a STATIC specular face, brighter at the top. What it deliberately does
/// NOT take:
///   * `LensChipGlass`'s `TimelineView(.animation)` SHEEN. A per-frame redraw on a shell AF68 proved re-renders
///     on a periodic beat, under the finger, on the one control whose job is to track a drag.
///   * Its COOL BLUE TINT. House rule: blue = actions, white = data. The handle introduces no new colour.
///   * `.ultraThinMaterial` / `.glassEffect` / any backdrop blur. SwiftUI cannot sample the UIKit
///     collection-view layer, so there is NOTHING REACHABLE TO REFRACT — a material has been ripped out of this
///     exact gutter TWICE for that reason. Over the clear gutter it samples near-black and paints a band; over
///     the middle it blurs the very marks it must not touch. A gradient costs nothing at 120Hz.
private struct ScrubberHandle: View {
    let isDragging: Bool
    let height: CGFloat

    @ObservedObject private var tuning = SpineHandleTuning.shared

    /// The silhouette — shared by the fill, the glaze clip and the rim so all three stay shape-matched.
    private static let shape = RoundedRectangle(cornerRadius: 7)
    /// How much more solid the interior goes while the finger is down. Preserves the pre-AF71 delta (0.10 → 0.18)
    /// on top of whatever `fill` is tuned to, so grabbing the thumb still visibly answers.
    private static let dragLift: Double = 0.08
    /// The outer shadow's radius. Sized to the room the 38pt thumb buys inside the 46pt gutter's clip (4pt a
    /// side) — a wider blur would just be clipped away again, which is exactly what the old glow's radius 8 was.
    private static let shadowRadius: CGFloat = 4
    /// The top-edge lip's brightness + thickness — FIXED, per the cue: a specular hairline is a constant of the
    /// material, not a taste dial. (Cue (2) from `LensChipGlass`, which uses the same 0.5 over 2pt.)
    private static let lipOpacity: Double = 0.5
    private static let lipHeight: CGFloat = 2

    var body: some View {
        Self.shape
            .fill(Color.white.opacity(isDragging ? tuning.fill + Self.dragLift : tuning.fill))
            .overlay(glaze)
            .overlay(Self.shape.strokeBorder(StreamingTheme.Palette.lit, lineWidth: tuning.rim))
            .frame(width: tuning.width, height: height)
            // Flatten BEFORE the shadow so one outer shadow is cast from the composed silhouette, rather than
            // each gradient layer casting its own.
            .compositingGroup()
            .shadow(color: .black.opacity(tuning.shadow), radius: Self.shadowRadius)
    }

    /// The specular face + the top-edge lip, clipped to the silhouette so the lip follows the corner radius.
    /// White only — no blend modes: a `.plusLighter` would need its own `compositingGroup` to stop it leaking
    /// onto the marks Canvas below it in the spine's ZStack, and normal compositing over the translucent white
    /// fill already reads as bright-at-top.
    private var glaze: some View {
        ZStack {
            specular
            topLip
        }
        .clipShape(Self.shape)
        .allowsHitTesting(false)
    }

    /// The STATIC specular face — brighter at the top, falling to nothing at the bottom. Static, not animated:
    /// see the type comment.
    private var specular: some View {
        LinearGradient(
            stops: [
                .init(color: .white.opacity(tuning.gloss), location: 0),
                .init(color: .white.opacity(tuning.gloss * 0.25), location: 0.5),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top, endPoint: .bottom)
    }

    /// Cue (2) from `LensChipGlass` — the fixed bright glassy top-edge lip.
    private var topLip: some View {
        LinearGradient(colors: [.white.opacity(Self.lipOpacity), .clear], startPoint: .top, endPoint: .bottom)
            .mask(VStack(spacing: 0) {
                Rectangle().frame(height: Self.lipHeight)
                Spacer(minLength: 0)
            })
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
    /// is NOT the grabbable thumb handle). The argument is the scroll fraction of THE MARK THE FINGER TOUCHED
    /// (OCD-T12), on `index(forFraction:count:)`'s axis (0 = top/Now, 1 = bottom/oldest) — NOT the proportional
    /// height of the tap down the track, which is a different axis wherever mark heights vary. The Stream view
    /// scrolls the feed to it (`gridRequestScroll` → `scrollGrid`, or the eager `scrollFeed(to:)`), so it works
    /// at every zoom. `nil` ⇒ no track-tap attached (e.g. when collapsed, the Stream view passes nil).
    var onTrackJump: ((CGFloat) -> Void)? = nil

    // MARK: - AF14 mark-scrim knobs (EXPANDED spine only — the collapsed sliver is untouched)

    /// AF14 — opacity of the THIN scrim behind the MARKS COLUMN only (never a full-width grey band). With the
    /// gutter now GENUINELY TRANSPARENT (A4 — `expandedGutterFill` is clear so the photo shows through), this narrow
    /// localized backing is the ONLY thing keeping the black-to-RED heatmap ribbon legible over a BRIGHT photo. Its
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
            // the expanded handle uses (below), and the compressed marks reuse it.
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
                    //
                    // AF71 — the on-screen marks are FILLED WHITE (the same one rule the expanded spine uses; the
                    // sliver and the spine paint identically). This is what replaced the drawn white viewport
                    // box, and it rides in the SAME diffable draw list, so the AF13 property above still holds
                    // for the treatment: the list changes exactly when the treated set changes.
                    let inView = TimelineSpineGeometry.inViewMarkRange(
                        topFraction: scrollFraction, lengthFraction: thumbHeightFraction,
                        memberCounts: memberCounts, limit: min(layout.count, memberCounts.count))
                    let draws: [SpineMarkDraw] = marks.indices.compactMap { i in
                        guard i < layout.count else { return nil }
                        let rect = CGRect(x: 0, y: layout[i].y,
                                          width: geo.size.width,
                                          height: max(1.5, layout[i].height - 1))
                        let fill = treatment(isInView: inView.contains(i),
                                             heat: markColor(for: marks[i], peak: peak))
                        return SpineMarkDraw(rect: rect, fill: fill, glow: .clear, cornerRadius: 0)
                    }
                    SpineHeatmapCanvas(marks: draws, dayTicks: [], tickColor: .clear)
                        .equatable()
                }

                // A3 — the sliver's position tick is the collapsed HANDLE, centred on the SAME marks HEIGHT axis
                // the expanded handle uses (`viewportBoxOnHeightAxis`), so collapsing / expanding never jumps the
                // indicator. When there are no marks to map, it falls back to the plain index-axis centre.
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
            // A3 — the marks' WEIGHTED-HEIGHT layout, computed ONCE here so the heat marks, their AF70 in-view
            // treatment, and the handle ALL derive from the same `MarkRect`s (nothing can drift off the marks).
            let layout = TimelineSpineGeometry.markLayout(
                weights: model.spineMarkWeights(feedWidth: feedWidth), trackHeight: H, topInset: 8)
            let memberCounts = marks.map { $0.memberCount }
            // The draggable scrubber's geometry, computed up front so the track-tap can EXCLUDE the handle's hit
            // area (Item 6 gesture arbitration — a track-tap must not steal the thumb's drag-to-scrub or the dev
            // double-tap reset). `handleTop`/`handleH` mirror the thumb's own layout below exactly.
            //
            // A3 — the handle lives on the marks' HEIGHT axis: the index-axis scroll fraction (`scrollFraction` =
            // firstVisibleIndex/total) and the on-screen count fraction (`thumbHeightFraction` = visibleCount/total)
            // are mapped THROUGH `layout` by `viewportBoxOnHeightAxis`, so the span tracks exactly the marks under
            // the on-screen photos even when tile heights vary (masonry / unequal buckets — the old index-axis box
            // drifted off the marks there). The handle is a FIXED grab CENTRED on that span's centre.
            //
            // AF70 — `viewportBox` is now a pure COMPUTED VALUE: nothing draws it. It is retained solely as the
            // source of the handle's centre here (and the sliver tick's), so collapsing/expanding never jumps the
            // indicator. `handleTop`/`handleH` feed the tap-to-jump handle-exclusion below, unchanged.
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
                // the ZStack; the thin localized mark-column scrim, the heatmap marks (carrying their own AF70
                // in-view treatment), the day ticks, and the handle all composite ABOVE it. The trailing hairline
                // keeps its own full opacity.
                expandedGutterFill
                    .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(width: 1), alignment: .trailing)
                    // TAP-TO-JUMP TRACK (Item 6) — a single tap on the spine BACKGROUND (the track) jumps the
                    // feed to THE MARK UNDER THE FINGER (OCD-T12: touching a thing goes to that thing), but ONLY
                    // when the tap misses the thumb handle. The handle carries its own DragGesture (scrub) +
                    // double-tap (dev reset); this background tap is a SEPARATE, lower layer in the ZStack, so
                    // the handle (drawn above) naturally wins a tap on itself, and the explicit `tapHitsHandle`
                    // guard is a second backstop against the slop band.
                    //
                    // `fractionForTap` reads the SAME hoisted `layout` + `memberCounts` the marks are drawn from,
                    // so the mark the finger lands on is by definition the mark the eye picked — there is no
                    // second oracle to drift (the AF70 rule, applied to the tap). It needs no `H`/`topInset`:
                    // both are already baked into `layout`.
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let onTrackJump else { return }
                        guard !TimelineSpineGeometry.tapHitsHandle(
                            y: location.y, handleTop: handleTop, handleHeight: handleH) else { return }
                        onTrackJump(TimelineSpineGeometry.fractionForTap(
                            y: location.y, layout: layout, memberCounts: memberCounts))
                    }

                // AF14 — a THIN scrim behind the MARKS COLUMN only (never a full-width grey band). Now the gutter
                // reads near-transparent, this narrow backing (mark-column width, centred on the same 8pt ribbon,
                // spanning the [8, H-8] mark band) keeps the black-to-RED heatmap legible over a BRIGHT photo.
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
                    // `layout` is the hoisted marks layout the handle also derives from (A3), so the marks and the
                    // handle can never diverge.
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
                    //
                    // AF71 — the on-screen marks are TREATED in this same draw list (the white viewport box that
                    // used to bracket them is gone): an in-view mark is FILLED WHITE, everything else keeps its
                    // heat. No rect predicate, no mode flag, no second walk — `inView` is off the same traversal
                    // the handle's centre uses.
                    let markWidth: CGFloat = 8
                    let x = (geo.size.width - markWidth) / 2
                    let inView = TimelineSpineGeometry.inViewMarkRange(
                        topFraction: scrollFraction, lengthFraction: thumbHeightFraction,
                        memberCounts: memberCounts, limit: min(layout.count, memberCounts.count))
                    let draws: [SpineMarkDraw] = marks.indices.compactMap { i in
                        guard i < layout.count else { return nil }
                        let h = max(2, layout[i].height - 1)
                        let rect = CGRect(x: x, y: layout[i].y, width: markWidth, height: h)
                        let fill = treatment(isInView: inView.contains(i),
                                             heat: markColor(for: marks[i], peak: peak))
                        return SpineMarkDraw(rect: rect, fill: fill,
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

                // The draggable scrubber — a FIXED-size grab (A3), CENTRED on the viewport span's centre. It does
                // not size to the viewport: the on-screen extent is carried by the TREATED MARKS (AF70).
                // `handleRectCentred` caps the height to the track and clamps the position within it, and the
                // ZStack is `.clipped()` below, so the handle can never paint outside the spine.
                //
                // WHAT THE TRANSLUCENCY BUYS — corrected (AF71). It used to be filed here as protecting the
                // EXTENT read, "since the marks it overlaps are the very thing carrying the extent". That
                // overstated it, and the claim died against the geometry: the handle is FIXED-SIZE and CENTRED
                // on the viewport span, so the marks it covers are the IN-VIEW white ones it is redundant with —
                // its own position already carries that answer. What translucency actually buys is HEAT
                // legibility: the ViewTime ramp is read by scanning the column, a task done with the finger OFF
                // the handle, and a solid slab would punch a hole in that column at rest. That is a weaker claim
                // than the one it replaces, which is why the interior could afford to go more solid (AF71:
                // 0.10 → `SpineHandleTuning.fill`) without costing the extent anything.
                ScrubberHandle(isDragging: isDragging, height: handleH)
                    .offset(y: handleTop)
                    .gesture(
                        DragGesture()
                            .onChanged { v in
                                isDragging = true
                                // THE AXIS CONVERSION (the DRAG half of OCD-T12 — see the geometry note on
                                // `indexFractionForHeightY`). The finger's truth is a HEIGHT on the marks' own
                                // layout; `scrollFraction` is read by everything downstream as an INDEX fraction
                                // (the thumb renders through `heightYForIndexFraction`, the feed scrolls through
                                // `index(forFraction:)`). So convert ONCE, here, with the continuous inverse.
                                // The thumb keeps tracking the finger because the two maps cancel — the render
                                // path maps straight back to the y the finger is at — while the feed finally
                                // receives the axis it consumes. What this replaces was the raw height fraction
                                // `(v.location.y - 8) / (H - 16)`, which only equals the index fraction when
                                // every mark is the same height AND covers the same photo count; AF48's
                                // true-aspect row heights broke that at NORMAL zoom, not just zoomed out.
                                //
                                // `v.location.y` is in the SPINE's own space, the same space `layout`'s rects
                                // are in: the handle's LAYOUT frame is top-aligned at the spine's origin and
                                // `.offset(y: handleTop)` moves only the rendering, so a `.local` drag reports
                                // against the unoffset origin. (The replaced code relied on this too — that is
                                // what its `- 8` topInset and `H - 16` band were measured against.)
                                //
                                // The finger points at the CONTENT-CENTRE; convert to the TOP fraction the feed
                                // scroll consumes (top = centre − length/2) so the viewport span stays centred
                                // under the finger. Both terms are NOW on the same index axis, so this
                                // subtraction is sound — it used to take an index-axis length off a height-axis
                                // position, a second conflation on the same line. Clamped to [0, 1−length] so
                                // the span never over-runs the bottom of the track.
                                let fingerCentre = TimelineSpineGeometry.indexFractionForHeightY(
                                    v.location.y, layout: layout, memberCounts: memberCounts)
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

                // AF70 — the WHITE VIEWPORT BOX that used to be drawn HERE is GONE. It was a 22pt-wide bordered
                // bracket around the on-screen marks; the extent it carried is now painted onto those marks
                // themselves (see the draw list above), which is the same information without a second shape
                // floating over the heatmap. `viewportBox` above is NOT dead — it survives as a computed value
                // because the handle's centre (`handleRectCentred`) and the collapsed sliver's tick are still
                // derived from it. Nothing else replaces the box in this ZStack: the treatment lives in the marks
                // Canvas draw list, deliberately NOT as stacked per-mark border views, which would re-open the
                // per-photo view churn AUDIT #2 folded into one draw pass.
            }
            // OVERFLOW GUARD (coarse-rung fix): clip the spine to its own bounds so the thumb / marks can never
            // paint outside the spine onto the full-width photos, even in a degenerate geometry. The handle is
            // already height-clamped to the track above; this is the physical backstop.
            .clipped()
        }
    }

    // MARK: AF71 — the in-view treatment (ONE rule, both renderings)

    /// How one mark paints given whether it is ON SCREEN: in view ⇒ WHITE, otherwise its own heat. The whole of
    /// the render decision, called by BOTH the collapsed sliver and the expanded spine, which therefore paint
    /// identically — collapsing or expanding never changes the language the extent is written in.
    ///
    /// Note what is NOT a parameter: the glyph's `rect`. An outline language for marks fat enough to hold a
    /// border used to be chosen here off the rect; AF71 deleted it. A ~5pt sliver could never hold a border, and
    /// past ~115 photos the expanded marks are too thin as well, so the fill was already the common case — the
    /// second language earned nothing and cost a stroke pass, two constants and a predicate.
    private func treatment(isInView: Bool, heat: Color) -> Color {
        isInView ? StreamingTheme.Palette.lit : heat
    }

    // MARK: Heatmap marks (§2.2–§2.4 on inbound; soonest-to-expire on outbound)

    /// The fill for one Spine mark. INBOUND: the ViewTime black-to-HOT ramp — PURE ABSOLUTE, a function of the
    /// mark's OWN seconds only (`ViewTimeHeatmap.color` ignores `peak`; a zeroed photo is BLACK, a fully-dwelt one
    /// full red). `peak` is still threaded through for source compatibility but does NOT scale the colour — the
    /// doc once said "relative to peak", which contradicted the pure-absolute mapping and was a standing red
    /// herring for the "column spine reads all-red" bug (AF43); the marks' seconds are the feed photo's own or
    /// the row's AVERAGE effective heat (`spineMarks` — AF59 moved the zoomed-out projection from MAX to
    /// AVERAGE), never a peak-relative renormalisation. OUTBOUND: the
    /// monochrome soonest-to-expire brightness (ViewTime is a receive-side attention signal; the outbound strip
    /// answers "what expires next").
    private func markColor(for m: StreamViewModel.SpineMark, peak: Double) -> Color {
        // ViewTime is a receive-side attention signal; show the black-to-RED ramp on the inbound feed AND on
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

/// One heatmap mark to paint: its rect, fill colour, optional glow (`.clear` ⇒ no glow pass) and corner radius
/// (2 for the rounded expanded marks, 0 for the sharp compressed sliver). The AF71 in-view treatment needs no
/// field of its own — it IS the `fill` (WHITE when the mark is on screen, the heat colour otherwise), which is
/// why a treated mark stays a pure entry in the draw LIST rather than gaining a stacked border view: the list is
/// what SwiftUI can diff, preserving AF13's diffable-draw-list property and AUDIT #2's single draw pass.
/// `Equatable` so the enclosing Canvas re-renders precisely when a mark's geometry, colour OR treatment changes.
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
            // The mark bodies. AF71 — an in-view mark is simply WHITE here (its `fill` already carries the
            // treatment), so there is no second stroke pass over the list: one fill per mark, one draw pass.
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
