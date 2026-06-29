# Handover — Timeline Spine (ADR-0022 / #508 / PR #518): device feel-test + merge

*2026-06-29. For the session that picks up the Timeline Spine. The build is done; what remains is the on-device feel-test and the merge.*

## Table of contents

- [TL;DR](#tldr)
- [What it is (ADR-0022, locked)](#what-it-is-adr-0022-locked)
- [State (done)](#state-done)
- [Next session should](#next-session-should)
- [Watch-outs](#watch-outs)
- [References](#references)

## TL;DR
The Timeline Spine — the ~46pt vertical scrubber down the LEFT edge of the Stream — is built, all four slices, and now MERGED to staging (PR #518, feat/timeline-spine, merge commit 583f1c1c, 2026-06-29 16:45 UTC), 1666/1666 tests green. It did NOT make the 2026-06-29 staging->main prod promotion (PR #519, which captured build 1012 / 1d1a6bdf before #518 landed) — so it is NOT yet on main/prod. The design is locked in ADR-0022 (founder-approved; flip to ACCEPTED) and tracked by #508. The Streaming UI (where the Spine lives) is DEBUG-gated, so the un-feel-tested Timeline is low prod risk — but what remains is the device feel-test, slice by slice (Slice A first), before the NEXT staging->main promotion carries it forward, plus dialing the on-device visual tunables.

## What it is (ADR-0022, locked)
Redefines the Spine from an inert seen/unseen strip with a dead drag handle into two things at once: (1) a true scrollbar — drag the thumb, the feed scrolls; (2) a ViewTime attention heatmap — a black-to-blue glow showing where attention actually went, from on-device-only behavioural data that is server-invisible by construction. Six-part design: top = Now / bottom = oldest; heatmap = ViewTime (black = never, brighter blue = more); relative scaling to the viewer's own most-viewed photo; zoomed-out buckets average their ViewTime; the handle is a viewport-proportional thumb that scrolls; ViewTime accrues only while the Stream is on-screen AND the app is active AND the device is unlocked, split across on-screen photos by screen-area share.

## State (done)
- PR #518 — feat/timeline-spine @ c88d79db -> base staging. MERGED to staging (merge commit 583f1c1c, 2026-06-29 16:45 UTC). NOT in the 2026-06-29 staging->main prod promotion (PR #519 captured build 1012 / 1d1a6bdf before #518 landed), so NOT yet on main/prod. The Streaming UI it lives in is DEBUG-gated, so an un-feel-tested Timeline is low prod risk — but the device feel-test is still owed before the next staging->main promotion carries it forward.
- Slice A scroll-wire (StreamView.swift, TimelineSpine.swift + TimelineSpineGeometry); Slice B ViewTime sampler (ViewTimeSampler/ViewTimeAccrual/ViewTimeGates, StreamViewModel.swift); Slice C viewTime: Double on DisplayCacheRecord (StreamDisplayCacheStore.swift); Slice D black-to-blue heatmap (ViewTimeHeatmap.swift, spineMarks/spinePeak).
- 1666/1666 tests (1609 baseline + 57 new). Privacy invariants confirmed: no sync, never in EXIF/XMP, no PROTOCOL.md change.

## Next session should
1. The Timeline is ALREADY on staging (merge 583f1c1c) un-feel-tested. Feel-test it (Slice A first) before the next prod promotion carries it forward; revert from staging if the feel is wrong. The Streaming UI is DEBUG-gated, so this is low prod risk in the meantime, but the feel-test is owed before the next staging->main promotion.
2. Build to a phone; feel-test Slice A — drag-to-scroll: thumb tracking, viewport-proportional height (short zoomed-in / tall zoomed-out), and the drag-vs-auto-track guard. Device-only feel.
3. Then B (does attention glow on photos you dwell on?), C (field persists and crypto-shreds with the record), D (black-to-blue ramp readable against the dark UI).
4. Dial the section-7 on-device tunables: colour-ramp gamma (default 0.7), the black-to-blue RGB stops, the thumb grabbable floor (6%). Prefer an off-device feel prototype over converging through the build-to-phone loop.
5. data-model.md on main: add the viewTime: Double on-device-store note (the build left only a code comment).
6. Flip ADR-0022 to ACCEPTED on main.

## Watch-outs
- Drag-scroll at zoomed-out cluster levels is a graceful no-op (cluster rows have no scrollTo anchors) — per ADR Slice-A scope; revisit only if cluster-level scroll is wanted.
- The feel is the whole point and is device-only — do not try to converge it through the build-to-iPhone loop alone.

## References
ADR-0022 (docs/adr/0022-timeline-spine-viewtime-heatmap.md), issue #508, PR #518. Component: ios/MyClick/StreamingUI/Stream/TimelineSpine.swift, mounted at StreamView.swift.
