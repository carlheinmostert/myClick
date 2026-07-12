# Stream continuous grid Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Stream grid one continuous, uniform grid (no per-bucket section headers, no ragged rows) with bucket divisions carried by the left spine (ticks) and the existing floating date bubble.

**Architecture:** Collapse the zoomed grid from bucket-sections-with-headers to a single continuous run of items. Gap-cluster boundaries stop driving `UICollectionView` sections and instead feed (a) spine tick positions and (b) the scroll→bucket label. Pure boundary→position mapping is extracted and unit-tested.

**Tech Stack:** Swift, UIKit `UICollectionViewLayout` (custom), SwiftUI (`TimelineSpine`, `StreamScrubBucketStrip`), XCTest, iPhone 17 Pro simulator (UDID BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF).

## Global Constraints

- Branch: build on `feat/rats-and-mice` (has the X21 prerequisite: `StreamScrubBucketStrip`, `scrubBucketLabel`). No new worktree.
- No direct DB access; no silent fallbacks (fail loud).
- Keep unchanged: the gap-clustering algorithm (`StreamGapCluster`), the continuous zoom ladder + `round(c)` column math (`StreamLayoutEstimate`), the Feed↔Focus handoff, ViewTime heatmap semantics, and the privacy posture (spine renders on-device-only state).
- Preserve the no-overlap / no-overflow layout invariants — existing `StreamGridLayout` tests must stay green.
- Verify each visual task on the iPhone 17 Pro sim via `-LightTablePublishRepro` / the Stream repro rig; unit-test the pure logic.
- No emojis in code/commits. Commit after each task.

---

### Task 1: Extract bucket boundary → position mapping (pure, unit-tested)

**Files:**
- Create: `ios/MyClick/StreamingUI/Stream/StreamBucketBoundaries.swift`
- Test: `ios/MyClickTests/Stream/StreamBucketBoundariesTests.swift`

**Interfaces:**
- Produces: `enum StreamBucketBoundaries { static func boundaryItemIndices(clusterCounts: [Int]) -> [Int]; static func bucketIndex(forItem item: Int, clusterCounts: [Int]) -> Int; static func bucketFractions(clusterCounts: [Int]) -> [CGFloat] }` — boundaries as global item indices, the reverse item→bucket lookup, and boundary positions as 0…1 fractions of total item count (for spine ticks).

- [ ] Step 1: Write failing tests — `[3,2,8]` → boundaryItemIndices `[3,5]` (starts of bucket 1 and 2; bucket 0 starts at 0, omitted); `bucketIndex(forItem:6)` → 2; `bucketFractions` → `[3/13, 5/13]`. Empty + single-bucket edge cases (`[]`→`[]`, `[5]`→`[]`).
- [ ] Step 2: Run tests, verify they fail (type not defined).
- [ ] Step 3: Implement the pure functions (running prefix sums of `clusterCounts`).
- [ ] Step 4: Run tests, verify pass.
- [ ] Step 5: Commit `feat(stream): pure bucket boundary→position mapping`.

### Task 2: Data source vends one continuous section

**Files:**
- Modify: `ios/MyClick/StreamingUI/Stream/StreamGridView.swift` (the `UICollectionViewDiffableDataSource` / `numberOfSections` + `itemCounts` derivation; remove `headerKind` supplementary registration + vending)
- Test: extend `ios/MyClickTests/Stream/StreamGridViewTests.swift` if present, else the layout test in Task 3 covers it.

**Interfaces:**
- Consumes: gap clusters from the view model (unchanged source).
- Produces: a single-section snapshot (all items, feed order) fed to the layout as one `itemCounts` entry `[total]`.

- [ ] Step 1: Read `StreamGridView` fully — find where sections are built from clusters and where the `stream-grid-bucket-header` supplementary view is registered + vended.
- [ ] Step 2: Change the snapshot to one section containing all items in feed order; drop the header supplementary registration/vending.
- [ ] Step 3: Keep the cluster boundaries available to the view model for Tasks 4–5 (via `StreamBucketBoundaries`), computed from the same cluster counts — do NOT lose the boundary data.
- [ ] Step 4: Build for sim; app launches, grid shows all items in one section (headers gone).
- [ ] Step 5: Commit `refactor(stream): vend one continuous grid section (no bucket headers)`.

### Task 3: Layout — continuous single-section grid

**Files:**
- Modify: `ios/MyClick/StreamingUI/Stream/StreamGridLayout.swift` — `prepareGridZone`, `prepareInterpolatedSquareZone`, `prepareMasonryGridZone`; remove `headerAttributes` / `headerKind` / `layoutAttributesForSupplementaryView` and the per-section loop.
- Test: `ios/MyClickTests/Stream/StreamGridLayoutTests.swift` (extend).

**Interfaces:**
- Consumes: `itemCounts = [total]` (Task 2).
- Produces: continuous cell attributes; no supplementary/header attributes.

- [ ] Step 1: Add failing tests — for `total = 13`, `k` columns: exactly `ceil(13/k)` rows, every row except possibly the last is full (no interior ragged row), no two cell frames overlap, none exceed content width (reuse existing overlap/overflow assertions), and `layoutAttributesForSupplementaryView(ofKind: headerKind, …)` returns nil / there are no header attributes.
- [ ] Step 2: Run, verify fail.
- [ ] Step 3: Rewrite the square-zone + masonry-zone to lay out ONE continuous run: global `item` index, `row = item / k`, `col = item % k` (square); masonry packs into the shortest column continuously across the whole feed. Delete the `for (section, …) in itemCounts.enumerated()` header/section-gap loop and the `headerAttributes` dict + supplementary vending. Keep the `round(c)` column math, cell size ramp, focal anchor, and content-height computation.
- [ ] Step 4: Run tests, verify pass (incl. the untouched no-overlap invariant tests).
- [ ] Step 5: Commit `feat(stream): continuous single-section grid layout (no ragged rows)`.

### Task 4: `scrubBucketLabel` from scroll offset

**Files:**
- Modify: `ios/MyClick/StreamingUI/Stream/StreamViewModel.swift` (the `scrubBucketLabel` computation)
- Test: `ios/MyClickTests/Stream/StreamViewModelTests.swift` (or the existing scrub test) — extend.

**Interfaces:**
- Consumes: current scroll fraction/offset + `StreamBucketBoundaries.bucketIndex(forItem:clusterCounts:)` (Task 1); the top-most visible item derived from the continuous layout.
- Produces: the same `scrubBucketLabel` string contract `StreamScrubBucketStrip` already reads.

- [ ] Step 1: Write a failing test — given cluster counts + a scroll position landing on item 6, `scrubBucketLabel` resolves the date of bucket 2 (not a section header).
- [ ] Step 2: Run, verify fail.
- [ ] Step 3: Recompute the active bucket from the top-of-viewport item via `StreamBucketBoundaries` instead of the visible section header; format the label (unchanged copy for now).
- [ ] Step 4: Run tests, verify pass.
- [ ] Step 5: Commit `refactor(stream): resolve scrub bucket from scroll offset, not section header`.

### Task 5: Spine bucket boundary ticks

**Files:**
- Modify: `ios/MyClick/StreamingUI/Stream/TimelineSpine.swift` (add faint ticks at boundary fractions)
- Test: pure geometry already covered by Task 1 `bucketFractions`; visual → sim.

- [ ] Step 1: Feed `StreamBucketBoundaries.bucketFractions(clusterCounts:)` into the spine; render a faint 1–2px tick at each fraction, composited over the ViewTime heatmap (respect the outbound monochrome mode; do not touch a server seam or developed photo).
- [ ] Step 2: Build + run on sim; confirm subtle ticks appear at cluster edges alongside the heatmap and thumb.
- [ ] Step 3: Commit `feat(stream): faint bucket-boundary ticks on the spine`.

### Task 6: Inset the scrub strip to clear the spine

**Files:**
- Modify: `ios/MyClick/StreamingUI/Stream/StreamScrubBucketStrip.swift` (leading inset)

- [ ] Step 1: Add a leading inset equal to the spine column width (+ a small gap) so the strip's left edge starts to the right of the spine; confirm the strip and spine never overlap in both orientations.
- [ ] Step 2: Build + run on sim; confirm no overlap (the 1638 defect Carl flagged).
- [ ] Step 3: Commit `fix(stream): inset scrub strip to clear the left spine`.

### Task 7: Integration verification

- [ ] Step 1: Sim run via the Stream repro rig — grid packs edge-to-edge continuously at multiple zoom levels (no headers, no interior ragged rows, no empty cells); pinch-zoom still smooth (focal anchor intact, no overlap); spine shows ticks; scroll/scrub shows the bubble with the correct date, fading at rest; strip clears the spine.
- [ ] Step 2: Run the full `MyClickTests` Stream suite — all green.
- [ ] Step 3: Adversarial self-review of the diff: no header remnants, gap-clustering/zoom/Feed↔Focus/ViewTime untouched, privacy posture intact, no silent fallbacks.
- [ ] Step 4: Report the tip SHA + proposed build number; leave device install to Carl.
