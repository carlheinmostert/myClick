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

    // MARK: Item 6 / OCD-T12 — tap-to-jump (the tap targets THE MARK YOU TOUCHED; handle-hit exclusion)
    //
    // THE AXIS THESE PIN. A tap used to answer a proportional HEIGHT fraction — how far down the track the
    // finger landed — while every consumer reads the value as an INDEX fraction (`scrollGrid` hands it straight
    // to `index(forFraction:count:)` over the flat photo count). Those two agree ONLY when marks are uniform in
    // both height and member count, so with unequal marks a tap sent the feed somewhere other than where the
    // finger was. The founder's rule: touching a thing goes to that thing. `test_..._unequalMarks_...` below is
    // the one that fails if the height axis ever creeps back in — the uniform cases pass under EITHER model, so
    // they cannot catch a regression on their own.

    /// The round trip that is the whole contract: the fraction a tap answers must survive
    /// `index(forFraction:count:)` at the far end of the wire and land back on the intended photo.
    private func jumpedIndex(y: CGFloat, layout: [TimelineSpineGeometry.MarkRect],
                             memberCounts: [Int]) -> Int? {
        let frac = TimelineSpineGeometry.fractionForTap(y: y, layout: layout, memberCounts: memberCounts)
        var total = 0
        for c in memberCounts { total += max(1, c) }
        return TimelineSpineGeometry.index(forFraction: frac, count: total)
    }

    func test_fractionForIndex_isTheExactInverseOfIndexForFraction() {
        // The named inverse exists so the tap site and `index(forFraction:)` can never drift apart. Round-trip
        // EVERY index of a few feed sizes — including the endpoints, where a `count` denominator (the OTHER
        // convention on this same CGFloat, `viewportTopFraction`) would land one photo short at the bottom.
        for count in [2, 3, 10, 97, 400] {
            for idx in 0..<count {
                let frac = TimelineSpineGeometry.fraction(forIndex: idx, count: count)
                XCTAssertEqual(TimelineSpineGeometry.index(forFraction: frac, count: count), idx,
                               "index \(idx) of \(count) must round-trip exactly through the fraction")
            }
        }
        // A single-item (or empty) feed has nothing to travel over.
        XCTAssertEqual(TimelineSpineGeometry.fraction(forIndex: 0, count: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(TimelineSpineGeometry.fraction(forIndex: 5, count: 0), 0, accuracy: 1e-9)
        // Out-of-range indices clamp rather than escaping [0, 1].
        XCTAssertEqual(TimelineSpineGeometry.fraction(forIndex: -3, count: 10), 0, accuracy: 1e-9)
        XCTAssertEqual(TimelineSpineGeometry.fraction(forIndex: 99, count: 10), 1, accuracy: 1e-9)
    }

    func test_fractionForTap_uniformMarks_topIsZero_bottomIsOne() {
        // 8 equal marks, one photo each — the feed level with uniform rows, where the height axis and the index
        // axis coincide. Pins that the fix did NOT move the easy case.
        let H: CGFloat = 408                                  // usable = 392, so 49pt per mark
        let weights: [CGFloat] = [10, 10, 10, 10, 10, 10, 10, 10]
        let layout = TimelineSpineGeometry.markLayout(weights: weights, trackHeight: H, topInset: 8)
        let counts: [Int] = [1, 1, 1, 1, 1, 1, 1, 1]
        XCTAssertEqual(jumpedIndex(y: 8, layout: layout, memberCounts: counts), 0, "top of the band ⇒ photo 0 (Now)")
        XCTAssertEqual(jumpedIndex(y: 8 + 391, layout: layout, memberCounts: counts), 7,
                       "bottom of the band ⇒ the oldest photo")
        XCTAssertEqual(jumpedIndex(y: 8 + 196 + 1, layout: layout, memberCounts: counts), 4,
                       "just past halfway ⇒ the 5th mark's photo")
    }

    func test_fractionForTap_unequalMarks_targetsTheMarkTouched_notTheProportionalIndex() {
        // THE REGRESSION GUARD. Three marks with wildly unequal weights but EQUAL member counts (1 photo each):
        // mark 0 owns 80% of the track, marks 1 and 2 own 10% each. A tap 85% of the way down the track is
        // plainly inside MARK 1 — but the old height-axis mapping answered fraction 0.85, which
        // `index(forFraction:count: 3)` maps to photo 2 (0.85 * 2 = 1.7 → 2). A WHOLE MARK PAST the one touched.
        let H: CGFloat = 216                                  // usable = 200
        let layout = TimelineSpineGeometry.markLayout(weights: [80, 10, 10], trackHeight: H, topInset: 8)
        let counts = [1, 1, 1]
        XCTAssertEqual(layout[1].y, 8 + 160, accuracy: 0.001, "fixture: mark 1 starts 80% down the band")

        let y: CGFloat = 8 + 170                              // 85% down the band — inside mark 1
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: y, layout: layout), 1,
                       "the finger is inside mark 1's rect")
        XCTAssertEqual(jumpedIndex(y: y, layout: layout, memberCounts: counts), 1,
                       "the jump must land on the mark TOUCHED (photo 1), not the proportional height index "
                       + "(photo 2) the old mapping answered")

        // And the big mark: a tap anywhere in its 80% band goes to ITS photo, never drifts with the finger.
        let insideMarkZero: [CGFloat] = [8, 8 + 60, 8 + 159]
        for tap in insideMarkZero {
            XCTAssertEqual(jumpedIndex(y: tap, layout: layout, memberCounts: counts), 0,
                           "every tap inside mark 0's band targets mark 0's photo")
        }
    }

    func test_fractionForTap_zoomedOut_landsOnTheMarksFirstPhoto() {
        // Zoomed out a mark covers a whole grid ROW, so "go to the mark" means "put that row's FIRST photo at
        // the viewport top" — the `.top` anchor `scrollGrid` uses. Equal-height rows of 4, 4, 4, 2 photos.
        let H: CGFloat = 416                                  // usable = 400, 100pt per mark
        let layout = TimelineSpineGeometry.markLayout(weights: [10, 10, 10, 10], trackHeight: H, topInset: 8)
        let counts = [4, 4, 4, 2]                             // 14 photos total, a partial last row
        XCTAssertEqual(jumpedIndex(y: 8 + 50, layout: layout, memberCounts: counts), 0, "row 0 ⇒ photo 0")
        XCTAssertEqual(jumpedIndex(y: 8 + 150, layout: layout, memberCounts: counts), 4, "row 1 ⇒ photo 4")
        XCTAssertEqual(jumpedIndex(y: 8 + 250, layout: layout, memberCounts: counts), 8, "row 2 ⇒ photo 8")
        XCTAssertEqual(jumpedIndex(y: 8 + 350, layout: layout, memberCounts: counts), 12,
                       "the partial last row ⇒ photo 12, its first member")
    }

    func test_markIndexForTap_theBandIsGapless_everyYLandsOnExactlyOneMark() {
        // `markLayout` TILES the band, so there is no "between two marks" case to decide. Walk the whole band a
        // point at a time and assert the answer is always the mark whose rect contains y, and that it never
        // skips or repeats out of order.
        let H: CGFloat = 316
        let weights: [CGFloat] = [3, 17, 5, 40, 1, 9]
        let layout = TimelineSpineGeometry.markLayout(weights: weights, trackHeight: H, topInset: 8)
        var previous = -1
        for step in 0...300 {
            let y = CGFloat(8 + step)
            guard let m = TimelineSpineGeometry.markIndexForTap(y: y, layout: layout) else {
                return XCTFail("a laid-out spine always has a mark under a tap inside its band")
            }
            XCTAssertGreaterThanOrEqual(m, previous, "the mark under the finger must advance monotonically")
            let top: CGFloat = layout[m].y - 0.001
            let bottom: CGFloat = layout[m].y + layout[m].height + 0.001
            XCTAssertTrue(y >= top && y < bottom, "y=\(y) must be inside mark \(m)'s rect")
            previous = m
        }
        XCTAssertEqual(previous, layout.count - 1, "the walk must finish on the last mark")
    }

    func test_markIndexForTap_emptyTrackAboveAndBelowClampsToTheNearestMark() {
        // The only y values NOT in the band are the two `topInset` strips. Above the first mark ⇒ mark 0 (Now);
        // below the last ⇒ the last mark (oldest) — the same clamping the old proportional mapping did.
        let H: CGFloat = 216
        let layout = TimelineSpineGeometry.markLayout(weights: [1, 1, 1, 1], trackHeight: H, topInset: 8)
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: 0, layout: layout), 0, "above the band ⇒ Now")
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: -50, layout: layout), 0, "far above ⇒ Now")
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: H - 4, layout: layout), 3, "below the band ⇒ oldest")
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: 9999, layout: layout), 3, "far below ⇒ oldest")
    }

    func test_fractionForTap_noMarksOrDegenerateTrack_isZeroNoNaN() {
        // No marks ⇒ nothing to jump to (the consumer no-ops on an empty feed anyway).
        XCTAssertNil(TimelineSpineGeometry.markIndexForTap(y: 40, layout: []))
        let empty = TimelineSpineGeometry.fractionForTap(y: 40, layout: [], memberCounts: [])
        XCTAssertEqual(empty, 0, accuracy: 1e-9)
        XCTAssertFalse(empty.isNaN)

        // A track shorter than 2*inset yields zero-height marks — no bands to discriminate between, so answer
        // the top rather than a NaN or an arbitrary tail mark.
        let degenerate = TimelineSpineGeometry.markLayout(weights: [1, 1, 1], trackHeight: 10, topInset: 8)
        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: 5, layout: degenerate), 0)
        let f = TimelineSpineGeometry.fractionForTap(y: 5, layout: degenerate, memberCounts: [1, 1, 1])
        XCTAssertEqual(f, 0, accuracy: 1e-9)
        XCTAssertFalse(f.isNaN)
    }

    func test_firstPhotoIndex_isTheRunningSumOfTheMarksBefore() {
        let counts = [4, 4, 4, 2]
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: 0, memberCounts: counts, limit: 4), 0)
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: 2, memberCounts: counts, limit: 4), 8)
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: 3, memberCounts: counts, limit: 4), 12)
        // Out-of-range / degenerate inputs stay in bounds rather than trapping.
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: 99, memberCounts: counts, limit: 4), 14)
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: -1, memberCounts: counts, limit: 4), 0)
        // A zero member count still occupies one photo slot — the same `max(1, …)` THE WALK (`markAt`) applies,
        // so the two can never disagree about where a mark starts.
        XCTAssertEqual(TimelineSpineGeometry.firstPhotoIndex(ofMark: 2, memberCounts: [0, 0, 5], limit: 3), 2)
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
                       0.05, accuracy: 1e-9, "20 of 400 photos on screen => an extent 5% of the track")
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 500, total: 400),
                       1, accuracy: 1e-9, "everything on screen => the whole track (clamped to 1)")
    }

    func test_viewportLengthFraction_hasNoFloor_theExtentIsHonest() {
        // AF70 — the `minViewportFraction` 0.02 FLOOR IS DELETED. It existed only to keep the drawn white box
        // visible when zoomed in; that box is gone, and once the extent is decomposed onto the marks a floor is a
        // countable lie (500 photos / 3 on screen: 0.006 floored to 0.02 lights ~10 glyphs for 3 photos). The
        // length is now exactly visibleCount/total, however small.
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 1, total: 100_000),
                       1e-5, accuracy: 1e-12, "an enormous feed reports its TRUE tiny extent, not a floored one")
        XCTAssertEqual(TimelineSpineGeometry.viewportLengthFraction(visibleCount: 3, total: 500),
                       0.006, accuracy: 1e-12, "the 3-of-500 case that the old floor inflated to 0.02")
    }

    func test_viewportLengthFraction_sharesTheDenominator_soTheProductIsAnExactInteger() {
        // The property `inViewMarkRange`'s integer recovery rests on: top and length share the `total`
        // denominator, so (top + length) * total == firstVisibleIndex + visibleCount is an INTEGER. The deleted
        // floor broke this outright — a floored length is not visibleCount/total at all.
        for total in [7, 97, 500, 4096] {
            for first in [0, 1, total / 3, total - 2] where first >= 0 && first < total {
                let visible = max(1, min(total - first, total / 8))
                let top = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: first, total: total)
                let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: visible, total: total)
                let product = (top + len) * CGFloat(total)
                XCTAssertEqual(product, CGFloat(first + visible), accuracy: 1e-9,
                               "(top+len)*total recovers the integer bound for \(first)+\(visible) of \(total)")
            }
        }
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

    // MARK: - AF70 — the in-view mark RANGE (the glyph set that replaced the drawn white box)
    //
    // The box became per-glyph treatment, which turns a continuous span into a DISCRETE glyph set. That
    // conversion is where a float epsilon stops being sub-pixel and starts being a whole wrong glyph, so these
    // guard the recovery from both directions: the exact integers the feed publishes, and the continuous
    // fractions a thumb drag writes.

    /// Feed-level marks: one photo each.
    private func feedCounts(_ n: Int) -> [Int] { Array(repeating: 1, count: n) }

    func test_inViewMarkRange_topEdge_recoversTheIntegerThroughFloatError() {
        // THE CASE THAT MOTIVATES THE EPSILON: 14/97 * 97 == 13.999999999999998, so a bare walk (`position < end`)
        // answers mark 13 — a WHOLE GLYPH WRONG, and wrong in the invisible way (it cannot happen through
        // `heightYForIndexFraction`, where the same error interpolates to a sub-pixel Y). Taking an INDEX off the
        // walk is what promotes it. Assert the arithmetic really does lose the integer, then that we recover it.
        let total = 97
        let topF = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 14, total: total)
        XCTAssertLessThan(topF * CGFloat(total), CGFloat(14),
                          "precondition: the float product really does land BELOW the integer (14/97*97 < 14)")
        let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: 5, total: total)
        let range = TimelineSpineGeometry.inViewMarkRange(topFraction: topF, lengthFraction: len,
                                                          memberCounts: feedCounts(total), limit: total)
        XCTAssertEqual(range, 14..<19, "the first lit glyph is 14 (not 13), covering the 5 photos 14...18")
    }

    func test_inViewMarkRange_topEdge_recoversEveryIntegerPublish() {
        // Sweep the whole publish space: whatever (firstVisibleIndex, visibleCount) the feed reports, the range
        // must be EXACTLY those photos' marks. At the feed level mark index == photo index.
        for total in [1, 2, 7, 97, 101, 500, 997] {
            for first in 0..<min(total, 40) {
                let visible = max(1, min(total - first, 1 + first % 9))
                guard !(first == 0 && visible == total) else { continue }   // the all-in-view case is its own test
                let topF = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: first, total: total)
                let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: visible, total: total)
                let range = TimelineSpineGeometry.inViewMarkRange(topFraction: topF, lengthFraction: len,
                                                                  memberCounts: feedCounts(total), limit: total)
                XCTAssertEqual(range, first..<(first + visible),
                               "\(visible) photos from \(first) of \(total) => exactly those marks")
            }
        }
    }

    func test_inViewMarkRange_bottomEdgeIsExclusive() {
        // `botFraction * total == firstVisibleIndex + visibleCount` is ONE PAST the last visible photo, so the
        // bottom needs `.rounded(.up) - 1`. A photo whose mark merely ABUTS the bottom edge is NOT on screen and
        // must stay unlit — the off-by-one that would light a glyph the user cannot see.
        let total = 20
        let topF = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 0, total: total)
        let len = TimelineSpineGeometry.viewportLengthFraction(visibleCount: 5, total: total)
        let range = TimelineSpineGeometry.inViewMarkRange(topFraction: topF, lengthFraction: len,
                                                          memberCounts: feedCounts(total), limit: total)
        XCTAssertEqual(range, 0..<5, "photos 0...4 are lit; photo 5 abuts the bottom edge and is NOT")
        XCTAssertFalse(range.contains(5), "the exclusive bottom edge never lights the abutting glyph")
    }

    func test_inViewMarkRange_isDragContinuous_coversTheViewportExactly() {
        // A DRAG writes a CONTINUOUS topFraction, so `topFraction * total` is a genuine real (13.7, not 14±ε).
        // `.rounded()` on the edges — the tempting patch — lights glyph 14 at 13.7 and drops 13, which is still
        // half on screen; it flips at every midpoint, so a slow drag shimmers.
        //
        // These assert the COVERAGE PROPERTY rather than re-deriving the formula. That is deliberate: the obvious
        // test ("lowerBound == floor(topF*total)") is a SECOND ORACLE, and it is a WRONG one — at
        // topF*total == 28.999999999999996 a bare floor says 28 while the epsilon correctly recovers 29, so such a
        // test would fail the build while asserting the very error this range exists to prevent. The properties
        // below pin the behaviour exactly without duplicating (and mis-stating) the arithmetic.
        let total = 200
        let len: CGFloat = 0.1
        var lastFirst = -1
        var lastUpper = -1
        for step in 0...900 {
            let topF = CGFloat(step) / 1000.0
            let a = topF * CGFloat(total)              // the viewport's top edge, in photos
            let b = (topF + len) * CGFloat(total)      // its bottom edge, exclusive
            let range = TimelineSpineGeometry.inViewMarkRange(topFraction: topF, lengthFraction: len,
                                                              memberCounts: feedCounts(total), limit: total)
            XCTAssertFalse(range.isEmpty, "a 10% viewport is never the all-in-view case")
            // NOTHING VISIBLE IS DARK: the lit run starts at/before the top edge and ends at/after the bottom, so
            // a partially-visible glyph at either edge is lit. This is what `.rounded()` breaks past a midpoint.
            XCTAssertLessThanOrEqual(CGFloat(range.lowerBound), a + 1e-6,
                                     "the first lit glyph starts at or before the viewport top (topF=\(topF))")
            XCTAssertGreaterThanOrEqual(CGFloat(range.upperBound), b - 1e-6,
                                        "the last lit glyph ends at or after the viewport bottom (topF=\(topF))")
            // NOTHING DARK IS LIT: never light a glyph lying wholly outside the viewport.
            XCTAssertGreaterThan(CGFloat(range.lowerBound), a - 1,
                                 "no glyph wholly above the viewport is lit (topF=\(topF))")
            XCTAssertLessThan(CGFloat(range.upperBound), b + 1,
                              "no glyph wholly below the viewport is lit (topF=\(topF))")
            // And the run only ever travels forwards as the finger does — no shimmer, no backtrack.
            XCTAssertGreaterThanOrEqual(range.lowerBound, lastFirst, "the lit range never moves backwards")
            XCTAssertGreaterThanOrEqual(range.upperBound, lastUpper, "the lit range never moves backwards")
            lastFirst = range.lowerBound
            lastUpper = range.upperBound
        }
    }

    func test_inViewMarkRange_zoomedOutBuckets_mapPhotosOntoTheCoveringMarks() {
        // Zoomed out a mark covers MANY photos, so the photo range must collapse onto the marks CONTAINING its
        // ends — off the same walk `heightYForIndexFraction` uses, never a second oracle.
        let counts = [2, 14, 4]      // 20 photos across 3 marks: [0,1] [2...15] [16...19]
        let total = 20
        // Photos 1...6 straddle mark 0 and mark 1.
        let a = TimelineSpineGeometry.inViewMarkRange(
            topFraction: TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 1, total: total),
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: 6, total: total),
            memberCounts: counts, limit: counts.count)
        XCTAssertEqual(a, 0..<2, "photos 1...6 light marks 0 and 1 (the marks that CONTAIN them)")
        // Photos 4...9 sit wholly INSIDE mark 1 — exactly one glyph lights, not its neighbours.
        let b = TimelineSpineGeometry.inViewMarkRange(
            topFraction: TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 4, total: total),
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: 6, total: total),
            memberCounts: counts, limit: counts.count)
        XCTAssertEqual(b, 1..<2, "a viewport wholly inside one bucket lights exactly that one mark")
        // Photo 16 is the FIRST of mark 2 — the bucket-boundary case the walk must not round off.
        let c = TimelineSpineGeometry.inViewMarkRange(
            topFraction: TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 16, total: total),
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: 2, total: total),
            memberCounts: counts, limit: counts.count)
        XCTAssertEqual(c, 2..<3, "a viewport starting exactly on a bucket boundary lights that bucket, not the prior")
    }

    func test_inViewMarkRange_everythingInView_isEveryMarkWhite() {
        // THE LITERAL RULE (AF71): in view => white, with NO all-in-view exception. Zoomed fully out every mark is
        // on screen, so the whole strip is white — "they all really should be white because we've zoomed out that
        // far". A native-scrollbar convention (nothing to scroll => no thumb) used to blank the range here; it was
        // never asked for, and it also concealed a real defect (see the unequal-buckets test below).
        let total = 12
        let all = TimelineSpineGeometry.inViewMarkRange(
            topFraction: TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 0, total: total),
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: total, total: total),
            memberCounts: feedCounts(total), limit: total)
        XCTAssertEqual(all, 0..<total, "every photo on screen => EVERY mark white")
        // Also when the feed reports MORE visible than total (the clamped everything-fits state).
        let over = TimelineSpineGeometry.inViewMarkRange(
            topFraction: 0,
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: 99, total: total),
            memberCounts: feedCounts(total), limit: total)
        XCTAssertEqual(over, 0..<total, "an over-reported visible count is still every mark white")
        // And zoomed out, where "every MARK in view" is what counts (not every photo).
        let buckets = TimelineSpineGeometry.inViewMarkRange(topFraction: 0, lengthFraction: 1,
                                                            memberCounts: [2, 14, 4], limit: 3)
        XCTAssertEqual(buckets, 0..<3, "all three bucket marks in view => all three white")
        // But one glyph short of everything IS treated — the convention must not swallow a real range.
        let almost = TimelineSpineGeometry.inViewMarkRange(
            topFraction: 0,
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: total - 1, total: total),
            memberCounts: feedCounts(total), limit: total)
        XCTAssertEqual(almost, 0..<(total - 1), "all but the last mark in view => a real, treated range")
    }

    func test_inViewMarkRange_unequalBuckets_viewportSpanningFirstAndLastMark_isNotBlanked() {
        // THE DEFECT THE ALL-IN-VIEW GUARD CONCEALED (AF71). The deleted guard keyed off the MARK indices
        // (`firstMark == 0 && lastMark == n-1 => empty`), which is NOT the same question as "is every photo on
        // screen?" once the buckets are UNEQUAL. Counts [100, 1, 100] is 201 photos in three marks: photos
        // 99/100/101 — THREE of them, 1.5% of the feed — land in marks 0, 1 and 2 respectively, so the guard's
        // condition is true and it blanked the strip outright while the user was scrolled to the middle of a long
        // feed. The literal rule has no such hole: all three marks genuinely do contain an on-screen photo.
        let counts = [100, 1, 100]
        let total = 201
        let r = TimelineSpineGeometry.inViewMarkRange(
            topFraction: TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: 99, total: total),
            lengthFraction: TimelineSpineGeometry.viewportLengthFraction(visibleCount: 3, total: total),
            memberCounts: counts, limit: counts.count)
        XCTAssertEqual(r, 0..<3, "three photos spanning all three marks light all three — never a blanked strip")
    }

    func test_inViewMarkRange_degenerateInputs_areEmptyNoCrash() {
        XCTAssertTrue(TimelineSpineGeometry.inViewMarkRange(topFraction: 0.5, lengthFraction: 0.1,
                                                            memberCounts: [], limit: 0).isEmpty,
                      "no marks => no range")
        // A zero-LENGTH viewport is an EMPTY interval, so it lights nothing — and it must do so CONSISTENTLY. The
        // two edges are recovered independently, and independent edges disagree about an empty interval: without
        // the explicit guard, topF 0.5 lights glyph 1 while topF 2/3 lights nothing, on the same input shape.
        for topF in [CGFloat(0), 0.5, 2.0 / 3.0, 1] {
            XCTAssertTrue(TimelineSpineGeometry.inViewMarkRange(topFraction: topF, lengthFraction: 0,
                                                                memberCounts: [1, 1, 1], limit: 3).isEmpty,
                          "a zero-length viewport lights nothing, at every position (topF=\(topF))")
        }
        // A `limit` shorter than the counts array must not read past it (mirrors the draw sites' guard, where
        // `layout` can be shorter than `marks` for a frame).
        let clipped = TimelineSpineGeometry.inViewMarkRange(topFraction: 0, lengthFraction: 0.5,
                                                            memberCounts: [1, 1, 1, 1, 1, 1], limit: 2)
        XCTAssertLessThanOrEqual(clipped.upperBound, 2, "the range never exceeds the limit")
        // Out-of-range fractions clamp rather than trap.
        let over = TimelineSpineGeometry.inViewMarkRange(topFraction: 5, lengthFraction: 5,
                                                         memberCounts: [1, 1, 1, 1], limit: 4)
        XCTAssertLessThanOrEqual(over.upperBound, 4, "an out-of-range fraction clamps inside the marks")
    }

    // MARK: Thumb drag — the DRAG half of the OCD-T12 axis bug

    // The drag carried the SAME conflation the tap did: it answered `(y - 8) / (H - 16)`, a proportional HEIGHT
    // fraction, and wrote it into `scrollFraction`, which the thumb renderer and the feed both read as an INDEX
    // fraction. `indexFractionForHeightY` is the continuous inverse that converts it.
    //
    // TWO PROPERTIES ARE UNDER TEST AND THEY PULL AGAINST EACH OTHER, which is why both need guarding:
    //   * CORRECT AXIS — the answer must be an index fraction, so the feed lands on the mark under the finger.
    //     `test_..._aspectRunAtNormalZoom_...` and `test_..._unequalBucketsZoomedOut_...` fail if the height axis
    //     ever creeps back in.
    //   * SMOOTH — it must NOT quantise. `test_..._isContinuous_neverQuantisesToAMark` fails if someone "fixes"
    //     this by routing the drag through `fractionForTap` or `fraction(forIndex:count:)`, which are the two
    //     discrete functions sitting right next to it and would turn a drag into a series of jumps.

    /// A feed-level layout at NORMAL zoom with a RUN of same-aspect photos: 10 portrait rows then 10 landscape
    /// rows, one photo each. AF48 gives every photo its own true-aspect row height, so the portraits own 64% of
    /// the track while covering only 50% of the photos — the height axis and the index axis diverge by a whole
    /// screen's worth right at the boundary. This is the "live at normal zoom, not only zoomed out" case.
    private func aspectRunFixture() -> (layout: [TimelineSpineGeometry.MarkRect], counts: [Int], H: CGFloat) {
        let H: CGFloat = 616                                   // usable = 600
        let weights = [CGFloat](repeating: 16, count: 10) + [CGFloat](repeating: 9, count: 10)
        let layout = TimelineSpineGeometry.markLayout(weights: weights, trackHeight: H, topInset: 8)
        return (layout, [Int](repeating: 1, count: 20), H)
    }

    /// The pre-fix answer, kept here so the regression guards can assert against the real old number rather than
    /// a remembered one: a proportional HEIGHT fraction over the usable band.
    private func oldHeightAxisFraction(y: CGFloat, trackHeight: CGFloat) -> CGFloat {
        max(0, min(1, (y - 8) / max(1, trackHeight - 16)))
    }

    func test_indexFractionForHeightY_isTheExactContinuousInverseOfHeightYForIndexFraction() {
        // The contract the drag rests on: convert the finger's height to an index fraction, and the RENDER path
        // (`heightYForIndexFraction`, which is what positions the thumb) maps it straight back to the same y. The
        // two maps cancel — that is precisely why the thumb keeps tracking the finger after the conversion.
        let (layout, counts, _) = aspectRunFixture()
        for step in 0...600 {
            let y = 8 + CGFloat(step)
            let frac = TimelineSpineGeometry.indexFractionForHeightY(y, layout: layout, memberCounts: counts)
            let back = TimelineSpineGeometry.heightYForIndexFraction(frac, layout: layout,
                                                                    memberCounts: counts, topInset: 8)
            XCTAssertEqual(back, y, accuracy: 1e-6, "y=\(y) must survive the round trip through the index axis")
        }
        // And zoomed out, where a mark covers many photos, so `within` is interpolated across a bucket.
        let zoomed = TimelineSpineGeometry.markLayout(weights: [10, 40, 5, 25], trackHeight: 416, topInset: 8)
        let zoomedCounts = [4, 17, 2, 9]
        for step in 0...400 {
            let y = 8 + CGFloat(step)
            let frac = TimelineSpineGeometry.indexFractionForHeightY(y, layout: zoomed, memberCounts: zoomedCounts)
            let back = TimelineSpineGeometry.heightYForIndexFraction(frac, layout: zoomed,
                                                                    memberCounts: zoomedCounts, topInset: 8)
            XCTAssertEqual(back, y, accuracy: 1e-6, "zoomed-out y=\(y) must round-trip too")
        }
    }

    func test_indexFractionForHeightY_aspectRunAtNormalZoom_answersTheIndexAxis_notTheProportionalHeight() {
        // THE REGRESSION GUARD, at NORMAL zoom. The finger sits exactly on the portrait→landscape boundary: the
        // 11th photo (index 10) of 20, so the honest index fraction is 0.50. The old height fraction answered
        // 0.64, because the portraits above the finger are TALLER, not more numerous.
        let (layout, counts, H) = aspectRunFixture()
        let boundary: CGFloat = 8 + 384                        // 10 portraits x 38.4pt
        XCTAssertEqual(layout[10].y, boundary, accuracy: 0.001, "fixture: the landscape run starts here")

        let frac = TimelineSpineGeometry.indexFractionForHeightY(boundary, layout: layout, memberCounts: counts)
        XCTAssertEqual(frac, 0.5, accuracy: 1e-6, "photo 10 of 20 is HALF way down the index axis")

        let old = oldHeightAxisFraction(y: boundary, trackHeight: H)
        XCTAssertEqual(old, 0.64, accuracy: 1e-6, "fixture: the old height fraction really did answer 0.64")
        XCTAssertGreaterThan(abs(old - frac), 0.1, "the two axes must genuinely diverge here, or this guards nothing")

        // What the FEED does with each: the fix lands on the photo under the finger; the old answer overshoots.
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: frac, count: 20), 10,
                       "the drag must scroll to the photo the finger is on")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: old, count: 20), 12,
                       "the old height fraction overshot by two whole rows at normal zoom")
    }

    func test_indexFractionForHeightY_unequalBucketsZoomedOut_landsInsideTheMarkUnderTheFinger() {
        // THE REGRESSION GUARD, zoomed out — the same shape the tap's guard uses, so tap and drag are pinned
        // against the same divergence. Mark 0 owns 80% of the track with ONE photo in it.
        let layout = TimelineSpineGeometry.markLayout(weights: [80, 10, 10], trackHeight: 216, topInset: 8)
        let counts = [1, 1, 1]
        let y: CGFloat = 8 + 170                               // 85% down the band — plainly inside mark 1

        XCTAssertEqual(TimelineSpineGeometry.markIndexForTap(y: y, layout: layout), 1,
                       "fixture: the finger is inside mark 1's rect")
        let frac = TimelineSpineGeometry.indexFractionForHeightY(y, layout: layout, memberCounts: counts)
        // Halfway into mark 1 ⇒ photo position 1.5 of 3.
        XCTAssertEqual(frac, 0.5, accuracy: 1e-6, "half way into the second of three photos")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: frac, count: 3), 1,
                       "the feed lands on the mark under the finger")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: oldHeightAxisFraction(y: y, trackHeight: 216),
                                                   count: 3), 2,
                       "the old height fraction landed a WHOLE MARK past the one under the finger")

        // Every y inside the big mark stays inside ITS photo's slot — the drag never drifts out of mark 0.
        for band in stride(from: CGFloat(0), through: 159, by: 8) {
            let f = TimelineSpineGeometry.indexFractionForHeightY(8 + band, layout: layout, memberCounts: counts)
            XCTAssertTrue(f >= 0 && f < 1.0 / 3.0 + 1e-9, "band \(band) is inside mark 0's photo slot (got \(f))")
        }
    }

    func test_indexFractionForHeightY_isContinuous_neverQuantisesToAMark() {
        // THE SMOOTHNESS GUARD — the founder rejected quantise-to-marks outright ("a drag would be a series of
        // jumps"). Route the drag through `fractionForTap` or `fraction(forIndex:count:)` and this test dies,
        // because both answer ONE value for the whole of a mark.
        let (layout, counts, _) = aspectRunFixture()
        let markTop = layout[0].y
        let markMid = layout[0].y + layout[0].height / 2
        let markEnd = layout[0].y + layout[0].height - 0.001

        let top = TimelineSpineGeometry.indexFractionForHeightY(markTop, layout: layout, memberCounts: counts)
        let mid = TimelineSpineGeometry.indexFractionForHeightY(markMid, layout: layout, memberCounts: counts)
        let end = TimelineSpineGeometry.indexFractionForHeightY(markEnd, layout: layout, memberCounts: counts)
        XCTAssertGreaterThan(mid, top, "the fraction must MOVE within a single mark, not sit on its first photo")
        XCTAssertGreaterThan(end, mid, "and keep moving to the mark's far edge")
        XCTAssertEqual(mid, (top + end) / 2, accuracy: 1e-3, "and move LINEARLY across the mark's interior")

        // Walk the whole band a third of a point at a time: strictly non-decreasing, and no step ever jumps a
        // whole photo (which is what any quantising implementation would do at each mark boundary).
        let onePhoto: CGFloat = 1.0 / 20.0
        var previous = TimelineSpineGeometry.indexFractionForHeightY(8, layout: layout, memberCounts: counts)
        var sawStrictIncrease = 0
        for step in 1...1800 {
            let y = 8 + CGFloat(step) / 3.0
            let f = TimelineSpineGeometry.indexFractionForHeightY(y, layout: layout, memberCounts: counts)
            XCTAssertGreaterThanOrEqual(f, previous, "the fraction must never go backwards under a downward drag")
            XCTAssertLessThan(f - previous, onePhoto,
                              "a single 1/3pt drag step jumped a whole photo at y=\(y) — that is quantising")
            if f > previous { sawStrictIncrease += 1 }
            previous = f
        }
        XCTAssertGreaterThan(sawStrictIncrease, 1700,
                             "nearly every step must move the fraction; long flat runs mean it is quantising")
        XCTAssertEqual(previous, 1, accuracy: 1e-6, "the walk ends at the oldest photo")
    }

    func test_indexFractionForHeightY_clampsOutsideTheBand_andDegenerateIsZeroNoNaN() {
        let (layout, counts, _) = aspectRunFixture()
        // The two `topInset` strips clamp to the nearest end, exactly as `markIndexForTap` does for a tap.
        XCTAssertEqual(TimelineSpineGeometry.indexFractionForHeightY(0, layout: layout, memberCounts: counts),
                       0, accuracy: 1e-9, "above the band ⇒ Now/newest")
        XCTAssertEqual(TimelineSpineGeometry.indexFractionForHeightY(-500, layout: layout, memberCounts: counts),
                       0, accuracy: 1e-9, "far above ⇒ Now/newest")
        XCTAssertEqual(TimelineSpineGeometry.indexFractionForHeightY(9999, layout: layout, memberCounts: counts),
                       1, accuracy: 1e-9, "far below ⇒ oldest")

        // No marks at all.
        let none = TimelineSpineGeometry.indexFractionForHeightY(40, layout: [], memberCounts: [])
        XCTAssertEqual(none, 0, accuracy: 1e-9)
        XCTAssertFalse(none.isNaN)

        // A track shorter than 2*inset yields zero-height marks — no interior to interpolate, so no divide.
        let degenerate = TimelineSpineGeometry.markLayout(weights: [1, 1, 1], trackHeight: 10, topInset: 8)
        let d = TimelineSpineGeometry.indexFractionForHeightY(5, layout: degenerate, memberCounts: [1, 1, 1])
        XCTAssertEqual(d, 0, accuracy: 1e-9)
        XCTAssertFalse(d.isNaN)

        // `layout` outrunning `memberCounts` resolves inside the counted marks rather than reading off the end.
        let clipped = TimelineSpineGeometry.indexFractionForHeightY(8 + 500, layout: layout, memberCounts: [1, 1])
        XCTAssertTrue(clipped >= 0 && clipped <= 1, "a phantom tail still answers inside [0, 1] (got \(clipped))")
        XCTAssertFalse(clipped.isNaN)
    }

    func test_thumbDrag_handleCentreFollowsTheFinger_closerThanTheOldHeightFraction() {
        // The whole drag pipeline, end to end and view-free: finger y → index fraction → the top fraction the
        // view writes into `scrollFraction` → the rendered handle. The handle must sit under the finger.
        //
        // NOT EXACT, and honestly so: `handleRectCentred` centres the handle on the MIDPOINT of the viewport
        // span, while the drag centres the span on the INDEX axis, so wherever the height map curves across the
        // span the two differ slightly. That residual is pre-existing (it is a property of the shared at-rest
        // centring, which the feed-driven auto-track uses too) and is NOT what this fix changes. What this fix
        // changes is the axis — and it more than halves the miss at the worst point on the track.
        let (layout, counts, H) = aspectRunFixture()
        let length: CGFloat = 6.0 / 20.0                       // 6 rows on screen of 20

        func handleCentre(topFraction: CGFloat) -> CGFloat {
            let box = TimelineSpineGeometry.viewportBoxOnHeightAxis(
                topFraction: topFraction, lengthFraction: length,
                layout: layout, memberCounts: counts, topInset: 8)
            let handle = TimelineSpineGeometry.handleRectCentred(onBox: box, trackHeight: H, topInset: 8)
            return handle.y + handle.height / 2
        }
        func dragTop(_ centre: CGFloat) -> CGFloat {            // the view's own clamp, verbatim
            max(0, min(max(0, 1 - length), centre - length / 2))
        }

        // The worst point on this fixture: the aspect-run boundary, where the viewport straddles tall and short
        // rows at once.
        let finger: CGFloat = 8 + 384
        let fixed = handleCentre(topFraction: dragTop(
            TimelineSpineGeometry.indexFractionForHeightY(finger, layout: layout, memberCounts: counts)))
        let old = handleCentre(topFraction: dragTop(oldHeightAxisFraction(y: finger, trackHeight: H)))
        XCTAssertLessThan(abs(fixed - finger), abs(old - finger) / 2,
                          "the axis fix must at least HALVE the handle's miss at the worst point "
                          + "(fixed \(abs(fixed - finger))pt vs old \(abs(old - finger))pt)")

        // Across the interior the handle tracks within a finger's width, and — the property that matters most —
        // it moves MONOTONICALLY with the finger: no reversal, which is what a drag feels as a stutter.
        var previousCentre = -CGFloat.infinity
        for band in stride(from: CGFloat(60), through: 540, by: 4) {
            let y = 8 + band
            let centre = handleCentre(topFraction: dragTop(
                TimelineSpineGeometry.indexFractionForHeightY(y, layout: layout, memberCounts: counts)))
            XCTAssertGreaterThanOrEqual(centre, previousCentre - 1e-9,
                                        "the handle must never travel backwards as the finger moves down (y=\(y))")
            previousCentre = centre
        }
    }

}
