import XCTest
import SwiftUI
@testable import MyClick

/// Slice A — the pure scrollbar-thumb math (ADR-0022 §2.5): the viewport-proportional thumb height, the
/// fraction↔index scroll mapping, the auto-track fraction, and the drag-vs-auto-track guard.
final class TimelineSpineGeometryTests: XCTestCase {

    // MARK: Viewport-proportional thumb height (§2.5 — `visible window / total span`)

    func test_everythingFits_fullThumb() {
        // Content <= viewport: the whole timeline is visible, so the thumb fills the track.
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 800), 1.0, accuracy: 1e-9)
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 500), 1.0, accuracy: 1e-9,
                       "content shorter than the viewport still pins to a full thumb")
    }

    func test_thumbIsProportional_shortWhenZoomedIn() {
        // A long feed (content 4x the viewport) → a short thumb (~1/4 of the track), like a native scrollbar.
        let f = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 3200)
        XCTAssertEqual(f, 0.25, accuracy: 1e-9, "viewport/content == 800/3200 == 0.25")
    }

    func test_thumbIsTallerWhenZoomedOut() {
        // Zooming out shrinks the content (fewer, denser rows) → a TALLER thumb. Monotonic.
        let zoomedIn = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 4000)   // 0.20
        let zoomedOut = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 1600)  // 0.50
        XCTAssertLessThan(zoomedIn, zoomedOut, "a smaller content span (zoomed out) gives a taller thumb")
    }

    func test_thumbHasAGrabbableFloor() {
        // An extremely long feed never produces an ungrabbable sliver — it floors at minThumbFraction.
        let f = TimelineSpineGeometry.thumbHeightFraction(viewport: 100, content: 100_000)
        XCTAssertEqual(f, TimelineSpineGeometry.minThumbFraction, accuracy: 1e-9)
    }

    func test_unmeasuredContent_fullThumb() {
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 0), 1.0,
                       "before the first layout (content 0) the thumb is full")
    }

    // MARK: Build 1023 — the bucket block identity distinguishes membership (the stale-view drop fix)

    func test_bucketScrollID_sameHeadDifferentCount_areDistinctIdentities() {
        // The drop bug: the prior `.id(headID)` was STABLE across zoom rungs (the oldest photo heads its
        // singleton fine-rung bucket AND the big coarse-rung bucket), so SwiftUI matched a stale 1-entry block
        // into the coarse rung. The composite id folds in the member COUNT + bucket key, so a bucket whose
        // membership changed is a DIFFERENT identity and is rebuilt fresh with all its photos.
        let head = UUID()
        let fineRung = BucketScrollID(key: 100, head: head, count: 1)   // singleton bucket at a fine rung
        let coarseRung = BucketScrollID(key: 200, head: head, count: 20) // same head, big bucket at a coarse rung
        XCTAssertNotEqual(fineRung, coarseRung,
                          "same head photo but different count/key => DISTINCT identity (no stale view reuse)")
        // Even at the SAME rung key, a membership change (a photo arrived/left) is a fresh identity.
        let grew = BucketScrollID(key: 100, head: head, count: 2)
        XCTAssertNotEqual(fineRung, grew, "a bucket that gained a member is a new identity")
    }

    func test_bucketScrollID_identicalBucket_isStableIdentity() {
        // The SAME bucket (same key, head, count) keeps a STABLE identity, so an unchanged block is NOT
        // needlessly rebuilt (and its `scrollTo` anchor resolves consistently).
        let head = UUID()
        let a = BucketScrollID(key: 42, head: head, count: 5)
        let b = BucketScrollID(key: 42, head: head, count: 5)
        XCTAssertEqual(a, b, "an unchanged bucket keeps a stable identity + scroll anchor")
        XCTAssertEqual(a.hashValue, b.hashValue, "equal identities hash equally")
    }

    // MARK: Two-viewport model + HARD handle cap (build 1023 — handle never taller than its track)

    func test_thumbFraction_everythingFits_isFullTrack() {
        // bucketViewport <= screenViewport => everything fits, nothing to scroll => the thumb is the FULL track
        // (fraction 1.0), never more. The correct "everything fits" state.
        XCTAssertEqual(TimelineSpineGeometry.thumbFraction(screenViewport: 800, bucketViewport: 800),
                       1.0, accuracy: 1e-9, "bucket == screen => full track")
        XCTAssertEqual(TimelineSpineGeometry.thumbFraction(screenViewport: 866, bucketViewport: 198),
                       1.0, accuracy: 1e-9, "bucket < screen => full track (clamped to 1, never > 1)")
    }

    func test_thumbFraction_longFeed_isProportionalButFloored() {
        // A long feed (bucket 4x the screen) => ~1/4 track; an enormous feed floors at minThumbFraction.
        XCTAssertEqual(TimelineSpineGeometry.thumbFraction(screenViewport: 800, bucketViewport: 3200),
                       0.25, accuracy: 1e-9, "screen/bucket == 0.25")
        XCTAssertEqual(TimelineSpineGeometry.thumbFraction(screenViewport: 100, bucketViewport: 100_000),
                       TimelineSpineGeometry.minThumbFraction, accuracy: 1e-9, "floors at the grabbable minimum")
    }

    func test_handleHeight_everythingFits_equalsTrack_neverGreater() {
        // The RENDERED handle frame: when the fraction is 1.0 (everything fits) the handle height == the track
        // height EXACTLY — a full track, NEVER greater (the handle-bigger-than-screen bug).
        let track: CGFloat = 866
        let f = TimelineSpineGeometry.thumbFraction(screenViewport: 866, bucketViewport: 198)   // 1.0
        let h = TimelineSpineGeometry.handleHeight(trackHeight: track, thumbFraction: f)
        XCTAssertEqual(h, track, accuracy: 1e-9, "everything-fits => handle == track")
        XCTAssertLessThanOrEqual(h, track, "the rendered handle is never taller than its track")
    }

    func test_handleHeight_largeFeed_smallButAtLeastMinHandle() {
        // A long feed => a small handle, but never smaller than the grabbable floor (minHandlePts), and still
        // never taller than the track.
        let track: CGFloat = 800
        let f = TimelineSpineGeometry.thumbFraction(screenViewport: 800, bucketViewport: 100_000)   // floored
        let h = TimelineSpineGeometry.handleHeight(trackHeight: track, thumbFraction: f)
        XCTAssertGreaterThanOrEqual(h, TimelineSpineGeometry.minHandlePts, "a long feed still leaves a grabbable handle")
        XCTAssertLessThanOrEqual(h, track, "still capped at the track")
    }

    func test_handleHeight_hardCapBeatsTheMinFloorOnATinyTrack() {
        // The OUTERMOST min(track, …) is the hard cap: even when the minHandle floor (28) would exceed a
        // sub-28pt track, the handle == the track, never the floor poking past it.
        let track: CGFloat = 20   // smaller than minHandlePts (28)
        let h = TimelineSpineGeometry.handleHeight(trackHeight: track, thumbFraction: 1.0)
        XCTAssertEqual(h, track, accuracy: 1e-9, "the hard track cap wins over the min-handle floor on a tiny track")
        XCTAssertLessThanOrEqual(h, track, "never taller than the track even when the floor would overflow")
    }

    func test_handleHeight_zeroOrUnmeasuredTrack_isZeroNoNaN() {
        // A zero / unmeasured track yields a 0 handle with no NaN and no overflow (the live track was 0 before
        // the first layout). Guards the device case where trackHeight arrived stale/zero.
        let h0 = TimelineSpineGeometry.handleHeight(trackHeight: 0, thumbFraction: 1.0)
        XCTAssertEqual(h0, 0, accuracy: 1e-9, "an unmeasured track yields a zero handle")
        XCTAssertFalse(h0.isNaN, "no NaN from a zero track")
        let hNeg = TimelineSpineGeometry.handleHeight(trackHeight: -10, thumbFraction: 0.5)
        XCTAssertEqual(hNeg, 0, accuracy: 1e-9, "a negative track is treated as unmeasured (0), no overflow")
    }

    func test_handleHeight_clampsAStaleOrUnclampedFraction() {
        // Even if a stale / unclamped fraction > 1 reaches the renderer, the handle is still capped at the track.
        let track: CGFloat = 500
        let h = TimelineSpineGeometry.handleHeight(trackHeight: track, thumbFraction: 3.0)
        XCTAssertEqual(h, track, accuracy: 1e-9, "a fraction > 1 still caps the handle at the track, never beyond")
    }

    // MARK: Fraction → index scroll mapping (§2.1 / §2.5 — top=Now, bottom=oldest)

    func test_fractionMapsToIndex_topIsNewest_bottomIsOldest() {
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 0, count: 10), 0, "0 => newest (top)")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 1, count: 10), 9, "1 => oldest (bottom)")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 0.5, count: 11), 5, "0.5 => the middle")
    }

    func test_fractionClampsOutOfRange() {
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: -0.5, count: 10), 0)
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 1.5, count: 10), 9)
    }

    func test_emptyFeed_noIndex() {
        XCTAssertNil(TimelineSpineGeometry.index(forFraction: 0.5, count: 0))
    }

    // MARK: Auto-track fraction (§2.5 — feed offset → thumb position over the true span)

    func test_autoTrack_topOffsetIsZeroFraction() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: 0, viewport: 800, content: 3200),
                       0, accuracy: 1e-9, "at the top the thumb is at 0")
    }

    func test_autoTrack_bottomOffsetIsFullFraction() {
        // Scrolled to the bottom: offsetMinY == -(content - viewport) == -2400 → fraction 1.0.
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: -2400, viewport: 800, content: 3200),
                       1.0, accuracy: 1e-9, "at the bottom the thumb is at 1")
    }

    func test_autoTrack_midpoint() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: -1200, viewport: 800, content: 3200),
                       0.5, accuracy: 1e-9)
    }

    func test_autoTrack_everythingFitsPinsToZero() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: 0, viewport: 800, content: 600),
                       0, accuracy: 1e-9, "no scrollable span => pinned to top")
    }

    // MARK: The drag-vs-auto-track guard (§2.5 — the two directions are mutually exclusive)

    func test_guard_autoTrackSuppressedDuringDrag() {
        XCTAssertFalse(TimelineSpineGeometry.autoTrackAllowed(isDragging: true),
                       "while dragging, the feed-driven thumb update stands down")
        XCTAssertTrue(TimelineSpineGeometry.autoTrackAllowed(isDragging: false),
                      "when not dragging, the feed drives the thumb")
    }

    func test_guard_dragScrollOnlyWhileDragging() {
        XCTAssertTrue(TimelineSpineGeometry.dragScrollAllowed(isDragging: true),
                      "the drag scrolls the feed only while the finger is down")
        XCTAssertFalse(TimelineSpineGeometry.dragScrollAllowed(isDragging: false),
                       "a feed-driven offset echo must NOT re-trigger a programmatic scroll")
    }

    func test_guard_directionsAreMutuallyExclusive() {
        // The whole point of the guard: the two directions are never both active for a given drag state.
        for dragging in [true, false] {
            XCTAssertNotEqual(TimelineSpineGeometry.autoTrackAllowed(isDragging: dragging),
                              TimelineSpineGeometry.dragScrollAllowed(isDragging: dragging),
                              "auto-track and drag-scroll never run at the same time")
        }
    }

    // MARK: Item 8 / must-fix 3 — weighted mark layout (a mark's height ∝ its block's RENDERED height)

    func test_markLayout_feedLevel_allEqualHeight() {
        // Feed level: every block is one uniform-height row → equal weights → equal segments filling the track.
        let layout = TimelineSpineGeometry.markLayout(weights: [320, 320, 320, 320], trackHeight: 408, topInset: 8)
        XCTAssertEqual(layout.count, 4)
        let usable = 408.0 - 16.0   // 392, split four ways = 98 each
        for r in layout { XCTAssertEqual(r.height, usable / 4, accuracy: 1e-6) }
        // Contiguous + inset: first starts at the inset, each follows the previous.
        XCTAssertEqual(layout[0].y, 8, accuracy: 1e-6)
        XCTAssertEqual(layout[1].y, 8 + usable / 4, accuracy: 1e-6)
    }

    func test_markLayout_zoomedOut_proportionalToRenderedHeight() {
        // must-fix 3: marks are weighted by RENDERED block height, NOT raw photo count. A tall wrapped bucket
        // (e.g. measured 341pt) next to a 1-photo block (measured 98pt) gets a 341/98 ≈ 3.48× mark — matching
        // the on-screen ratio — NOT the 14× a photo-count weighting produced.
        let layout = TimelineSpineGeometry.markLayout(weights: [341, 98], trackHeight: 308, topInset: 8)
        XCTAssertEqual(layout.count, 2)
        XCTAssertEqual(layout[0].height / layout[1].height, 341.0 / 98.0, accuracy: 1e-6,
                       "the mark ratio equals the RENDERED block-height ratio, not the photo-count ratio")
        // The two marks exactly fill the usable track and are contiguous.
        let usable = 308.0 - 16.0
        XCTAssertEqual(layout[0].height + layout[1].height, usable, accuracy: 1e-6)
        XCTAssertEqual(layout[1].y, layout[0].y + layout[0].height, accuracy: 1e-6)
    }

    func test_markLayout_empty_isEmpty() {
        XCTAssertTrue(TimelineSpineGeometry.markLayout(weights: [], trackHeight: 400, topInset: 8).isEmpty)
    }

    func test_markLayout_zeroTrack_zeroHeightMarksAtInset() {
        let layout = TimelineSpineGeometry.markLayout(weights: [300, 200], trackHeight: 10, topInset: 8)
        // usable == max(0, 10 - 16) == 0 → zero-height marks pinned at the inset (no crash, no negatives).
        for r in layout { XCTAssertEqual(r.height, 0, accuracy: 1e-9); XCTAssertEqual(r.y, 8, accuracy: 1e-9) }
    }

    func test_markLayout_treatsNonPositiveWeightAsTiny() {
        // Defensive: a 0/negative weight is floored to a tiny positive (never zero-weights a block out of
        // existence) — its mark is a sliver, the other takes essentially the whole track.
        let layout = TimelineSpineGeometry.markLayout(weights: [0, 200], trackHeight: 316, topInset: 8)
        let usable = 316.0 - 16.0   // 300
        XCTAssertGreaterThan(layout[0].height, 0, "a non-positive weight still renders a (tiny) mark")
        XCTAssertEqual(layout[0].height + layout[1].height, usable, accuracy: 1e-6, "marks fill the usable track")
        XCTAssertGreaterThan(layout[1].height, layout[0].height * 100, "the real-height block dominates")
    }

    // MARK: must-fix 3 — the rendered-block-height ESTIMATE (first-frame fallback before measurement)

    func test_blockHeightEstimate_feedLevelIsUniform() {
        // A Feed-level block is one big photo row — a fixed estimate regardless of member count, so all Feed
        // marks weigh equally (preserving the prior equal-segment behaviour before measurement lands).
        let a = StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: 327, isFeedLevel: true, rung: 1)
        let b = StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: 327, isFeedLevel: true, rung: 1)
        XCTAssertEqual(a, b, accuracy: 1e-9)
        XCTAssertEqual(a, StreamLayoutEstimate.feedRowHeight, accuracy: 1e-9)
    }

    func test_blockHeightEstimate_zoomedOutWrapsByRowsNotCount() {
        // ~327pt wide, ~77pt cells, 5pt spacing → 4 columns. A 14-photo bucket is ceil(14/4)=4 rows, a
        // 1-photo bucket is 1 row. The 14-photo estimate must be ~3-4× the 1-photo estimate — NOT 14× (the
        // bug). The rung is chosen so the log-linear size ramp (#606) lands a ~76pt / 4-column cell at this
        // feed width: under that ramp the cell edge is a continuous function of feedWidth (pos 0 = 1-up =
        // feedWidth, coarsest = 48pt), so a fixed 4-column grid at 327pt now sits at a COARSER rung than the
        // old fixed-76pt rung 1 (which is now ~279pt / 1-up, where 14 photos genuinely wrap to ~14 rows).
        // Pick the rung that actually yields the intended multi-column grid so the rows-not-count property is
        // exercised in the regime it governs (>=3-4 columns), not degenerate 1-up.
        let rung = 9   // ~77pt cell / 4 columns at feedWidth 327 under the log-linear ramp
        let cols = StreamLayoutEstimate.columns(feedWidth: 327, rung: rung)
        XCTAssertEqual(cols, 4, "327pt fits ~4 × 77pt cells with 5pt spacing at this rung")
        let one = StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: 327, isFeedLevel: false, rung: rung)
        let fourteen = StreamLayoutEstimate.blockHeight(memberCount: 14, feedWidth: 327, isFeedLevel: false, rung: rung)
        let ratio = fourteen / one
        XCTAssertLessThan(ratio, 5, "a 4-row block is well under 5× a 1-row block — never the 14× photo-count bug")
        XCTAssertGreaterThan(ratio, 3, "four rows IS a few times taller than one row")
    }

    func test_blockHeightEstimate_columnsFloorAtOne() {
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: 0, rung: 1), 1, "a degenerate width never yields 0 columns")
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: 40, rung: 1), 1, "below one cell still fits one column")
    }

    // MARK: Item 2 — zoomed feed bottom-clip fix (deterministic per-block height reserves the true content span)

    func test_zoomedContent_totalEstimateEqualsSumOfPerBlockHeights() {
        // The clip fix gives each zoomed bucket block an explicit `.frame(height: blockHeight(...))`, so the
        // LazyVStack reserves the TRUE total span (header + ceil(count/cols) rows) for every block — even the
        // off-screen ones at the oldest bottom. The total scrollable content for a bucketing is therefore the
        // SUM of the per-block heights plus the fixed inter-block spacing. This guards the property the device
        // bug violated: the parent under-measured off-screen blocks and clipped the bottom.
        let feedWidth: CGFloat = 327
        let bucketCounts = [3, 14, 1, 8, 22, 5]   // a representative zoomed bucketing (varied row counts)
        let interBlockSpacing: CGFloat = 12        // the content LazyVStack's `spacing: 12`

        let perBlock = bucketCounts.map {
            StreamLayoutEstimate.blockHeight(memberCount: $0, feedWidth: feedWidth, isFeedLevel: false, rung: 1)
        }
        let total = perBlock.reduce(0, +) + interBlockSpacing * CGFloat(bucketCounts.count - 1)

        // Each block is at least one row tall (header + a single 76pt row), so the floor is non-degenerate.
        let minBlock = StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: feedWidth, isFeedLevel: false, rung: 1)
        for h in perBlock { XCTAssertGreaterThanOrEqual(h, minBlock, "every block reserves at least one row") }

        // The reconstructed total equals the sum of the deterministic per-block heights + spacing — i.e. the
        // content extends to the true bottom with nothing under-reserved (no clip).
        let reconstructed = zip(perBlock.indices, perBlock).reduce(CGFloat(0)) { acc, pair in
            acc + pair.1 + (pair.0 < perBlock.count - 1 ? interBlockSpacing : 0)
        }
        XCTAssertEqual(reconstructed, total, accuracy: 1e-6,
                       "the scrollable content is exactly the sum of per-block heights + inter-block spacing")

        // And the total is strictly taller than the tallest single block — the feed genuinely extends downward
        // to reach the oldest bucket rather than collapsing to one screen.
        XCTAssertGreaterThan(total, perBlock.max() ?? 0, "the zoomed feed spans well past one block (reaches the bottom)")
    }

    // MARK: Item 4 — the auto-hide reveal/hide decision (overlay spine visibility state machine)

    func test_idleHideTimer_armsWhenNotDraggingThumb() {
        // A scroll tick / open pulse / edge tap with no thumb drag in progress: the idle countdown is allowed
        // to (re)arm, so the spine fades out ~idleHideDelay after the user stops.
        XCTAssertTrue(TimelineSpineGeometry.idleHideTimerShouldArm(isDraggingThumb: false),
                      "with no thumb drag, the idle-hide countdown arms")
    }

    func test_idleHideTimer_doesNotArmWhileDraggingThumb() {
        // While the finger is down on the scrubber thumb the spine must stay pinned visible — the idle timer
        // must NOT arm, or the spine could time out from under an active scrub.
        XCTAssertFalse(TimelineSpineGeometry.idleHideTimerShouldArm(isDraggingThumb: true),
                       "while dragging the thumb, the idle-hide countdown stays disarmed (spine stays visible)")
    }

    func test_revealOnSignal_alwaysReveals() {
        // Every reveal signal (scroll tick, edge tap/swipe) both shows the spine and re-arms the timer.
        XCTAssertTrue(TimelineSpineGeometry.revealOnSignal(),
                      "any user signal reveals the spine and restarts the idle countdown")
    }

    func test_scrollRevealDecision_firstSampleSeedsWithoutReveal() {
        let d = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: 0, lastOffset: nil)
        XCTAssertFalse(d.reveal, "first layout tick after Stream open must not auto-expand (E1)")
        XCTAssertEqual(d.lastOffset, 0)
    }

    func test_scrollRevealDecision_secondSampleWithinDeadbandDoesNotReveal() {
        let seeded = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: 0, lastOffset: nil)
        let d = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: 0.2, lastOffset: seeded.lastOffset)
        XCTAssertFalse(d.reveal, "layout settle within deadband must not reveal")
        XCTAssertEqual(d.lastOffset, 0)
    }

    func test_scrollRevealDecision_userScrollPastDeadbandReveals() {
        let seeded = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: 0, lastOffset: nil)
        let d = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: -40, lastOffset: seeded.lastOffset)
        XCTAssertTrue(d.reveal, "genuine user scroll past deadband reveals the spine")
        XCTAssertEqual(d.lastOffset, -40)
    }

    func test_paintScroll_doesNotPinSpine_butStillOpensScrollWire() {
        // SPINE-POP fix: a paint sweep's edge auto-scroll holds the DRAG → FEED scroll wire open via the
        // SEPARATE `isPaintScrolling` flag — NOT `isDraggingThumb`. So the spine's idle-hide decision (which reads
        // ONLY the thumb-scrub flag) must stay ARMED during a paint sweep (the spine is not pinned open and never
        // reveals from a paint), while the scroll-wire guards (which the view feeds `isDraggingThumb ||
        // isPaintScrolling`) must OPEN. This encodes the view's wiring: paint never masquerades as a thumb drag.
        let thumbDragging = false   // a paint sweep does NOT set the thumb-scrub flag
        let paintScrolling = true   // it sets its own flag instead
        // The spine's idle-hide / reveal observes ONLY the thumb-scrub flag — so it stays armed (not pinned) here.
        XCTAssertTrue(TimelineSpineGeometry.idleHideTimerShouldArm(isDraggingThumb: thumbDragging),
                      "a paint sweep must not pin the spine open — the idle-hide decision ignores the paint flag")
        // The scroll-wire guards see the OR of both flags — so a paint sweep still drives the feed.
        let wireOpen = thumbDragging || paintScrolling
        XCTAssertTrue(TimelineSpineGeometry.dragScrollAllowed(isDragging: wireOpen),
                      "the DRAG → FEED wire opens for a paint sweep (so the edge auto-scroll moves the feed)")
        XCTAssertFalse(TimelineSpineGeometry.autoTrackAllowed(isDragging: wireOpen),
                       "the FEED → THUMB auto-track stands down during a paint sweep (no echo fight)")
    }

    // MARK: Coarse-rung degenerate case — content <= viewport (1-week / 1-day collapse-to-one-bucket fix)

    func test_thumbFraction_contentSmallerThanViewport_clampsToOne() {
        // At a coarse rung where all photos collapse into ONE small bucket, the feed CONTENT can be SHORTER than
        // the viewport (the device repro: content=198, view=866). viewport/content then exceeds 1; the thumb
        // height fraction MUST clamp to 1.0 (a full, non-overflowing thumb), never a value > 1 that would size
        // the handle taller than the track / off the screen.
        let f = TimelineSpineGeometry.thumbHeightFraction(viewport: 866, content: 198)
        XCTAssertEqual(f, 1.0, accuracy: 1e-9, "content < viewport => the thumb is full (clamped to 1), never > 1")
        XCTAssertLessThanOrEqual(f, 1.0, "the thumb fraction is never greater than a full track")
    }

    func test_autoTrack_contentSmallerThanViewport_noOpAtZero() {
        // With content < viewport the scrollable span (content - viewport) is NEGATIVE: the guard must pin the
        // auto-track fraction to 0 (top) with no divide-by-zero / negative / NaN, regardless of the reported
        // offset. The feed cannot scroll, so the thumb stays at the top.
        let f = TimelineSpineGeometry.autoTrackFraction(offsetMinY: -50, viewport: 866, content: 198)
        XCTAssertEqual(f, 0, accuracy: 1e-9, "a non-positive (content - viewport) span pins the thumb to 0, no-op")
        XCTAssertFalse(f.isNaN, "no NaN from a non-positive denominator")
        // And the exact-equality edge (content == viewport) also pins to 0.
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: -50, viewport: 800, content: 800),
                       0, accuracy: 1e-9, "content == viewport is also a no-op at the top")
    }

    // MARK: Coarse-rung clip fix — a large single bucket reserves MANY rows, not one (1-week ~40-photo bucket)

    func test_blockHeight_largeSingleBucket_reservesManyRows() {
        // A large single bucket of ~40 photos must estimate to a TALL wrapped grid (~ceil(40/cols) rows), well
        // above a single-row block — never clipped to ~one photo. Tested at the FINEST grid rung (1, 76pt
        // cells): with the feed FULL-WIDTH (~393pt) cols is ~4, so 40 photos is ceil(40/4)=10 rows. (At coarser
        // rungs the cell shrinks toward 48pt, fitting MORE columns / fewer rows — a separate zoom-shrink test
        // covers that; this one guards the never-clip-to-one-row property.)
        let fullWidth: CGFloat = 393 - 2 * 10   // full iPhone 17 Pro width minus the feed's 10pt h-padding
        let cols = StreamLayoutEstimate.columns(feedWidth: fullWidth, rung: 1)
        let oneRow = StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: fullWidth, isFeedLevel: false, rung: 1)
        let big = StreamLayoutEstimate.blockHeight(memberCount: 40, feedWidth: fullWidth, isFeedLevel: false, rung: 1)

        let expectedRows = Int((40.0 / Double(cols)).rounded(.up))
        XCTAssertGreaterThanOrEqual(expectedRows, 8, "40 photos at ~4 columns is ~10 rows, not one")
        // Many rows, not ~one. `blockHeight` is now the wrapped GRID height alone — the continuous single-section
        // grid draws no header band, so the estimate carries no 20pt header term to subtract (dropping it kept the
        // layout⇄spine 1:1 invariant). The 40-photo block must be several times a one-row block, proving it
        // reserves the full wrapped height, not a one-row clip.
        XCTAssertGreaterThan(big, oneRow * 6,
                             "a 40-photo bucket's grid is many rows tall (>6x a one-row block), never ~one row (the clip bug)")
        // Concretely well above the viewport in the repro (~866pt) so the feed genuinely scrolls past one screen.
        XCTAssertGreaterThan(big, 800, "the big bucket block is a tall, scrollable grid (~10 rows)")
    }

    // MARK: Item 6 — tap-to-jump (tap position → fraction; handle-hit exclusion for gesture arbitration)

    func test_fractionForTap_topInsetIsZero_bottomIsOne() {
        // A tap at the very top of the usable band → 0 (Now); at the very bottom → 1 (oldest). topInset 8.
        let H: CGFloat = 408   // usable = 408 - 16 = 392
        XCTAssertEqual(TimelineSpineGeometry.fractionForTap(y: 8, trackHeight: H, topInset: 8),
                       0, accuracy: 1e-9, "a tap at the top inset is fraction 0 (Now)")
        XCTAssertEqual(TimelineSpineGeometry.fractionForTap(y: 8 + 392, trackHeight: H, topInset: 8),
                       1, accuracy: 1e-9, "a tap at the bottom of the usable band is fraction 1 (oldest)")
        XCTAssertEqual(TimelineSpineGeometry.fractionForTap(y: 8 + 196, trackHeight: H, topInset: 8),
                       0.5, accuracy: 1e-9, "a tap at the middle is fraction 0.5")
    }

    func test_fractionForTap_clampsOutOfBand() {
        let H: CGFloat = 408
        XCTAssertEqual(TimelineSpineGeometry.fractionForTap(y: -50, trackHeight: H, topInset: 8), 0, accuracy: 1e-9)
        XCTAssertEqual(TimelineSpineGeometry.fractionForTap(y: 9999, trackHeight: H, topInset: 8), 1, accuracy: 1e-9)
    }

    func test_fractionForTap_degenerateTrack_isZero() {
        // A track shorter than 2*inset has no usable band → fraction 0 (no NaN / divide-by-zero).
        let f = TimelineSpineGeometry.fractionForTap(y: 5, trackHeight: 10, topInset: 8)
        XCTAssertEqual(f, 0, accuracy: 1e-9)
        XCTAssertFalse(f.isNaN)
    }

    func test_tapHitsHandle_insideHandleIsTrue_coldSpotIsFalse() {
        // The handle spans [handleTop, handleTop+handleHeight]; a cold-spot tap outside (plus slop) is NOT the
        // handle, so tap-to-jump fires there and NEVER steals the thumb's drag / dev double-tap.
        let handleTop: CGFloat = 100
        let handleHeight: CGFloat = 60   // handle occupies 100...160
        XCTAssertTrue(TimelineSpineGeometry.tapHitsHandle(y: 130, handleTop: handleTop, handleHeight: handleHeight),
                      "a tap in the middle of the handle is on the handle (left to the thumb's own gestures)")
        XCTAssertTrue(TimelineSpineGeometry.tapHitsHandle(y: 102, handleTop: handleTop, handleHeight: handleHeight),
                      "a tap at the handle top edge is on the handle")
        XCTAssertFalse(TimelineSpineGeometry.tapHitsHandle(y: 40, handleTop: handleTop, handleHeight: handleHeight),
                       "a cold spot well above the handle is a jump target")
        XCTAssertFalse(TimelineSpineGeometry.tapHitsHandle(y: 300, handleTop: handleTop, handleHeight: handleHeight),
                       "a cold spot well below the handle is a jump target")
    }

    func test_tapHitsHandle_slopFavoursHandleOnNearMiss() {
        // A near-miss within the slop band still counts as the handle (favours the thumb's gestures), so a
        // fat-fingered tap right at the handle edge scrubs rather than jumping.
        let handleTop: CGFloat = 100
        let handleHeight: CGFloat = 60
        XCTAssertTrue(TimelineSpineGeometry.tapHitsHandle(y: 96, handleTop: handleTop, handleHeight: handleHeight),
                      "4pt above the handle is inside the default slop ⇒ treated as the handle")
        XCTAssertFalse(TimelineSpineGeometry.tapHitsHandle(y: 90, handleTop: handleTop, handleHeight: handleHeight),
                       "10pt above (beyond the slop) is a cold spot ⇒ a jump target")
    }

    // MARK: FIX 3 — the INDEX-AXIS handle + white viewport box (the marks-alignment fix)
    //
    // The handle + the new white viewport box now live on the SAME photo-index/count axis the marks use (fed by
    // the top-most VISIBLE item's index + the on-screen item count), NOT the scroll-offset-in-points axis that
    // drifted off the marks whenever tile heights varied.

    func test_viewportTopFraction_isFirstVisibleIndexOverTotal() {
        XCTAssertEqual(TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 0, total: 400),
                       0, accuracy: 1e-9, "the top-visible item at index 0 => fraction 0 (top)")
        XCTAssertEqual(TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 40, total: 400),
                       0.1, accuracy: 1e-9, "40 / 400 == 0.1 (the index axis, NOT scroll offset)")
        XCTAssertEqual(TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 380, total: 400),
                       0.95, accuracy: 1e-9, "near the bottom the top-visible index is a high fraction")
    }

    func test_viewportTopFraction_clampsAndGuardsEmpty() {
        XCTAssertEqual(TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 500, total: 400),
                       1, accuracy: 1e-9, "an out-of-range index clamps to 1")
        XCTAssertEqual(TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 5, total: 0),
                       0, accuracy: 1e-9, "a non-positive total pins to 0 (no divide-by-zero)")
    }

    func test_viewportLengthFraction_isVisibleCountOverTotal() {
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 20, total: 400),
                       0.05, accuracy: 1e-9, "20 of 400 photos on screen => a box 5% of the track")
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 500, total: 400),
                       1, accuracy: 1e-9, "everything on screen => the box brackets the whole track (clamped to 1)")
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 1, total: 100_000),
                       TimelineSpineGeometry.minViewportFraction, accuracy: 1e-9,
                       "an enormous feed floors the box at a visible minimum")
    }

    func test_viewportCentreFraction_isTopPlusHalfLength() {
        XCTAssertEqual(TimelineSpineGeometry.viewportCentreFraction(topFraction: 0.1, lengthFraction: 0.2),
                       0.2, accuracy: 1e-9, "centre == top + length/2 == 0.1 + 0.1")
        XCTAssertEqual(TimelineSpineGeometry.viewportCentreFraction(topFraction: 0.95, lengthFraction: 0.2),
                       1, accuracy: 1e-9, "clamped to 1 near the bottom")
    }

    // MARK: A3 — the HEIGHT-AXIS handle + white viewport box (the marks-alignment fix)
    //
    // The box + handle now map the index-axis scroll fraction (firstVisibleIndex/total, visibleCount/total) THROUGH
    // the marks' weighted-height `markLayout`, so the box brackets EXACTLY the marks under the on-screen photos even
    // when block heights vary (masonry / unequal buckets) — the drift the old index-axis box had.

    func test_heightYForIndexFraction_feedLevel_landsOnTheMarkBoundary() {
        // Feed level: every mark is one photo (memberCount 1). An index fraction lands exactly on a mark boundary.
        let layout = TimelineSpineGeometry.markLayout(weights: [1, 1, 1, 1], trackHeight: 408, topInset: 8)
        let counts = [1, 1, 1, 1]
        XCTAssertEqual(TimelineSpineGeometry.heightYForIndexFraction(0, layout: layout, memberCounts: counts, topInset: 8),
                       layout[0].y, accuracy: 1e-6, "fraction 0 => the top of mark 0")
        XCTAssertEqual(TimelineSpineGeometry.heightYForIndexFraction(0.25, layout: layout, memberCounts: counts, topInset: 8),
                       layout[1].y, accuracy: 1e-6, "index fraction 1/4 lands exactly on mark 1's top")
        XCTAssertEqual(TimelineSpineGeometry.heightYForIndexFraction(1, layout: layout, memberCounts: counts, topInset: 8),
                       layout[3].y + layout[3].height, accuracy: 1e-6, "fraction 1 lands at the bottom of the last mark")
    }

    func test_viewportBox_bracketsExactlyTheOnScreenMarks_onTheHeightAxis() {
        // 3 photos on screen (indices 2,3,4) of 8, blocks of VARYING height (masonry). The box must bracket from the
        // TOP of the first-visible mark to the BOTTOM of the last-visible mark on the HEIGHT axis — NOT an
        // index-fraction position, which diverges from the marks when heights vary.
        let weights: [CGFloat] = [300, 50, 50, 50, 50, 50, 50, 50]   // mark 0 is tall, the rest short (masonry)
        let counts = Array(repeating: 1, count: 8)
        let H: CGFloat = 408
        let layout = TimelineSpineGeometry.markLayout(weights: weights, trackHeight: H, topInset: 8)
        let top = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 2, total: 8)     // 0.25
        let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: 3, total: 8)        // 0.375
        let box = TimelineSpineGeometry.viewportBoxOnHeightAxis(topFraction: top, lengthFraction: len,
                                                                layout: layout, memberCounts: counts, topInset: 8)
        XCTAssertEqual(box.y, layout[2].y, accuracy: 1e-6, "box top == the TOP of the first on-screen mark (height axis)")
        XCTAssertEqual(box.y + box.height, layout[4].y + layout[4].height, accuracy: 1e-6,
                       "box bottom == the BOTTOM of the last on-screen mark (index 4), the true bracket")
        // The OLD index-axis box would place the top at 0.25 * usable — which does NOT match the marks on masonry.
        let usable = H - 16
        XCTAssertNotEqual(box.y, 8 + 0.25 * usable, accuracy: 1.0,
                          "the height-axis box top is NOT the index-fraction position (they diverge on masonry)")
    }

    func test_viewportBox_bucketLevel_interpolatesInsideTheCoveringBuckets() {
        // Zoomed out: 3 buckets of sizes [2, 14, 4] (20 photos), weights ~ block heights. The first visible photo is
        // #1 (2nd of bucket 0) and 6 are on screen (into bucket 1). The box brackets from inside bucket 0's mark to
        // inside bucket 1's mark, interpolated by member position — on the height axis (unequal buckets).
        let weights: [CGFloat] = [98, 341, 160]
        let counts = [2, 14, 4]
        let total = 20
        let layout = TimelineSpineGeometry.markLayout(weights: weights, trackHeight: 408, topInset: 8)
        let top = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 1, total: total)   // 1/20
        let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: 6, total: total)      // 6/20
        let box = TimelineSpineGeometry.viewportBoxOnHeightAxis(topFraction: top, lengthFraction: len,
                                                                layout: layout, memberCounts: counts, topInset: 8)
        XCTAssertEqual(box.y, layout[0].y + 0.5 * layout[0].height, accuracy: 1e-6,
                       "box top interpolates to photo 1's position inside bucket 0's mark (2 photos => halfway)")
        XCTAssertEqual(box.y + box.height, layout[1].y + (5.0 / 14.0) * layout[1].height, accuracy: 1e-6,
                       "box bottom interpolates to photo 7's position inside bucket 1's mark (unequal buckets)")
    }

    func test_handleRectCentred_isFixedSizeConcentricWithBox_inTheInterior() {
        // The handle is a FIXED grab centred on the box's centre. In the interior (not clamped) the handle centre
        // EQUALS the box centre, so the two are concentric and can never diverge.
        let box = TimelineSpineGeometry.MarkRect(y: 300, height: 40)
        let handle = TimelineSpineGeometry.handleRectCentred(onBox: box, trackHeight: 800, topInset: 8)
        XCTAssertEqual(handle.height, TimelineSpineGeometry.fixedHandlePts, accuracy: 1e-9,
                       "the handle is the fixed grab size, not viewport-proportional")
        XCTAssertEqual(handle.y + handle.height / 2, box.y + box.height / 2, accuracy: 1e-6,
                       "in the interior the fixed handle is CONCENTRIC with the white box (a shared centre)")
    }

    func test_handleRectCentred_capsToTrack_andClampsWithinIt() {
        let tiny = TimelineSpineGeometry.handleRectCentred(onBox: .init(y: 10, height: 5), trackHeight: 30, topInset: 8)
        XCTAssertEqual(tiny.height, 14, accuracy: 1e-9, "the handle caps to the usable track (30 - 16) when tiny")
        let H: CGFloat = 800   // usable = 784
        let topHandle = TimelineSpineGeometry.handleRectCentred(onBox: .init(y: 8, height: 4), trackHeight: H, topInset: 8)
        XCTAssertGreaterThanOrEqual(topHandle.y, 8, "the handle never rides above the top inset")
        let botHandle = TimelineSpineGeometry.handleRectCentred(onBox: .init(y: 8 + 784, height: 0), trackHeight: H, topInset: 8)
        XCTAssertLessThanOrEqual(botHandle.y + botHandle.height, 8 + 784 + 1e-6, "the handle never rides below the bottom inset")
    }

    func test_viewportBox_and_handle_emptyLayoutOrZeroTrack_isZeroNoNaN() {
        let box = TimelineSpineGeometry.viewportBoxOnHeightAxis(topFraction: 0.5, lengthFraction: 0.1,
                                                                layout: [], memberCounts: [], topInset: 8)
        XCTAssertEqual(box.height, 0, accuracy: 1e-9)
        XCTAssertFalse(box.y.isNaN)
        let handle = TimelineSpineGeometry.handleRectCentred(onBox: box, trackHeight: 0, topInset: 8)
        XCTAssertEqual(handle.height, 0, accuracy: 1e-9)
        XCTAssertFalse(handle.y.isNaN)
    }
}
