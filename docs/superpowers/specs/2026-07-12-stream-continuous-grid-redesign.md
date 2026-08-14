# Stream feed — continuous grid + off-grid bucket indication

## Table of contents

1. [Status](#status)
2. [Problem](#problem)
3. [Design](#design)
4. [Components](#components)
5. [Behaviour](#behaviour)
6. [Edge cases](#edge-cases)
7. [Non-goals](#non-goals)
8. [Open items](#open-items)
9. [Testing](#testing)

## Status

Proposed — design approved by Carl 2026-07-12 (supersedes the X21 "bucket label emphasis" tweak). Awaiting spec review, then implementation plan.

## Problem

In the zoomed Stream grid, each time-cluster is a real `UICollectionView` **section** with a one-line header (`stream-grid-bucket-header`) pinned above it. Because every bucket is its own section, it cannot flow into the previous one: the prior bucket's last row is left ragged (empty cells), then a header line, then the next bucket restarts at the left edge. The result is interstitial date labels between photos and wasted empty cells — the grid never reads as one continuous surface.

## Design

Move bucket indication **off the grid entirely** (chosen over an in-grid seam or Apple-style day headers):

1. **Grid → one continuous section.** Photos pack edge-to-edge at every zoom; no per-bucket sections, no header rows, no empty cells. Zoom changes photo size only.
2. **Floating date bubble (keep existing).** `StreamScrubBucketStrip` already appears on scroll/scrub, shows the current bucket's date label, and settles ~0.3 s after motion stops. It stays; only the label copy is polished.
3. **Spine boundary ticks (new).** `TimelineSpine` gains faint tick marks at each gap-cluster edge, riding alongside the existing ViewTime heatmap + scrollbar thumb. No labels on the spine — the bubble carries the date. This provides at-rest boundary awareness.

`StreamGapCluster` remains the single source of truth for where boundaries are; it simply stops driving `UICollectionView` sections and instead feeds (a) the spine tick positions and (b) the current-bucket label.

## Components

- `StreamGridLayout` — remove `headerKind` supplementary-view attributes and the section-per-bucket layout; lay out one continuous section of uniform cells. This is the bulk of the change and net-removes code.
- `StreamGridView` — drop the header supplementary-view registration/vending; data source vends a single section.
- `StreamGapCluster` — unchanged algorithm; its cluster boundaries now feed the spine + label instead of section identity.
- `TimelineSpine` — add faint boundary ticks at cluster edges (derived from the same gap-cluster boundaries), composited with the heatmap. Purely additive render; no server seam, no developed-photo access (ADR-0022 §3 preserved).
- `StreamScrubBucketStrip` — unchanged behaviour; light copy pass on the label. **Must clear the left spine:** on build 1638 the strip's left edge overlaps the spine column at the top-left (Carl, 2026-07-12), which reads badly. The strip should be inset to start to the right of the spine (or the spine composites cleanly above it) so the two never collide.
- `scrubBucketLabel` (`StreamViewModel`) — recompute "which bucket is at the top of the viewport" from the continuous layout (scroll offset → cluster) instead of from the visible section header.

## Behaviour

- **At rest:** pure grid. No date chrome. Spine shows the heatmap + faint boundary ticks.
- **On scroll or spine-scrub:** the bubble appears with the current bucket's date and fades ~0.3 s after motion stops (existing `StreamScrubBucketStrip` contract).
- **Label copy:** Apple-style — relative for recent ("Today", "Yesterday", a weekday + date like "Sun 8 Jul"), absolute for older. Exact wording finalised in [Open items](#open-items).

## Edge cases

- Stream short enough to fit on screen (no scroll): the bubble never appears; the spine ticks still show the divisions.
- Empty stream: unchanged empty state.
- Single bucket: no ticks (one continuous run); bubble shows that one date on scroll.

## Non-goals

- No change to the gap-clustering algorithm, the continuous zoom ladder, the Feed↔Focus handoff, or the ViewTime heatmap semantics.
- No change to any server seam, data model, or the privacy posture (spine still renders on-device-only state).

## Open items

- **Bucketing decision (2026-07-12, settled).** Buckets are now **day-periods**, not gap-clusters: **Morning 05:00–12:00**, **Afternoon 12:00–17:00**, **Evening 17:00–05:00 next day** (anything before 05:00 folds into the prior day's Evening). This replaces the gap-clustering as the source of bucket boundaries — the spine ticks, the floating date bubble, and the scroll→bucket resolution all divide on these fixed day-periods. Read the `StreamGapCluster` references above as "the bucket-boundary source", now the day-period divider rather than the gap-clustering algorithm.
- **Same-wave companions.** Two related changes ship in this same wave: (a) the per-photo state mnemonic — an **unseen dot** that becomes a **heart once seen**, and a **crossed-eye + heart** once the photo is hidden; and (b) the scrub-strip-must-clear-the-spine fix (the build-1638 overlap noted in [Components](#components)) — both land together with the continuous grid, not as a later pass.
- Exact bubble label wording (relative vs absolute thresholds; whether a period shows a time or a date range).
- Whether this rides its own feature branch / build, separate from the current `feat/rats-and-mice` device-test wave (recommended: a wave of its own).

## Testing

- **Sim:** the grid renders as one continuous section — no header supplementary views, no ragged rows / empty cells at any zoom. Spine shows boundary ticks at cluster edges. `scrubBucketLabel` resolves the correct bucket from scroll offset (unit-testable, no host).
- **Device:** scroll/scrub → bubble appears with the right date and fades; at rest the grid is pure and the spine ticks are visible-but-subtle; short streams show ticks with no bubble.
