# Handover — Stream grid rebuild (bespoke SwiftUI → UICollectionView)

*2026-06-30. For the session that picks up next. The grid rebuild is built, device-proven, and on Carl's phone as **build 1060** behind a dev flag. The architecture is validated; what remains is finishing the re-host, deciding one open feel-question, flipping the flag, and writing docs. **First action next session: get Carl's verdict on build 1060 (below), then continue from "Next steps".***

## Table of contents

- [TL;DR](#tldr)
- [What is on the phone (build 1060)](#what-is-on-the-phone-build-1060)
- [The epic — what happened and why](#the-epic--what-happened-and-why)
- [Branch and key commits](#branch-and-key-commits)
- [Next steps (in order)](#next-steps-in-order)
- [The one open feel-question](#the-one-open-feel-question)
- [Deferred / known items](#deferred--known-items)
- [Watch-outs / hard-won lessons](#watch-outs--hard-won-lessons)
- [References](#references)

## TL;DR

The Stream photo grid was a bespoke **eager** SwiftUI grid (`ScrollView`+`LazyVStack`+`ForEach`, every photo mounted) that **overheated and hung** the phone at the 1-up Feed end (build 1046 device feedback). We rebuilt it on **`UICollectionView`** (Apple's recycling grid engine) fed by our **own E2EE supply** (NOT PhotoKit — privacy boundary). Device-confirmed **"much better and super smooth", heat/hang gone**. Then two Carl-approved model changes landed and were device-validated: a **2-up crop-relax** (true aspect at ≤2 columns; per-photo aspect cached server-blind in the display sidecar like the heart) and **continuous zoom + gap-based adaptive clustering** (the fixed time-rung buckets are gone; zoom no longer snaps). Peek/Focus/gate + select/drag are **re-hosted** onto the new grid. The whole thing lives on branch **`feat/stream-collectionview-grid`** behind the dev flag **`streamUseCollectionViewGrid`** (Settings → Developer → "Stream grid (UICollectionView)", default OFF). One open feel-question remains (the column-count transition step) and the spine/ViewTime re-host + flag-flip + docs are still owed.

## What is on the phone (build 1060)

`.dev` build of `feat/stream-collectionview-grid` @ `a28a57d3`, bundle `camera.myclick.ios.dev`. **Behind the dev flag** (default OFF → old eager grid; ON → new grid). The flag was ON during Carl's testing.

**Works on the new grid (flag ON):** recycled virtualized grid (no heat), continuous zoom that rests at any size (no snap), gap-based clustering (bursts → one cluster with an honest "span · N photos" header; sparse photos flow), 2-up true-aspect crop-relax (square ≥3-up, staggered masonry at 2-up, true-aspect 1-up), peek (tap) / Focus (double-tap) / the Feed↔Focus pinch gate / select-mode tap-to-select / drag-to-paint, and **no zoom-bucket segment in the action card** (the discrete tell is removed).

**Not yet on the new grid (still old-grid-only behind the flag):** the timeline spine + ViewTime heatmap (next to re-host). Heart + matrix render in the new cell/overlay but need a parity glance.

## The epic — what happened and why

Detail lives in commits + the memory + the diagram; this is the arc so the next session has the story:

- **Why:** build 1046 device feedback — the eager grid hung + overheated reaching 1-up (all ~62 large images composite at once). Root cause: it was made eager/non-lazy in build 1023 to fix a "photos go missing" drop bug, killing recycling.
- **Decision (the call):** adopt Apple's grid ENGINE (`UICollectionView`) but NOT `PHCachingImageManager` — our photos are E2EE blobs never in the Photos library, so PhotoKit can't serve them; we feed the recycling grid from our own decrypt→downsample→cache supply. Decision aid: `docs/diagrams/stream-grid-architecture.html` (Library).
- **The overlap saga (3 "fixed → nope" cycles):** early guesses (snapshot count desync; cell self-sizing) were real but NOT the active cause. The true bugs were found only via a **sim-screenshot loop with VARIED-ASPECT seeded content**: (a) an async section-shape race on a feed↔grid zoom re-grain left cells un-framed at the origin; (b) cells self-sized to their image's aspect across a re-grain, so a portrait kept its 4:3 feed shape down in the grid. **Lesson, now a memory:** device-visual bugs need the sim-screenshot loop, not blind install-nope cycles.
- **The model pivot (Carl's insight):** the zoom "collapse on release" was the snap-to-rung; fixed time-windows fight bursty data. Pivoted to **continuous zoom (no snap)** + **gap-based adaptive clustering** (`StreamGapCluster.swift`, rolling-median break, tunables in `StreamClusterTuning`). Device-validated build 1056 ("all tests pass" on real data).
- **Crop-relax + zoom-polish + gesture re-host:** see the commits below.
- **Spin-offs:** Carl set a **framework-first hard rule** (never hand-roll what a framework provides — the grid was the lesson) and commissioned a **codebase audit** (came back clean except the grid itself, plus two small items — see Deferred).

## Branch and key commits

- Branch **`feat/stream-collectionview-grid`**, based on `integ/stream-wave-2` @ `22f12899` (the Stream feature wave the rebuild must preserve). HEAD `a28a57d3` = **build 1060**. UNMERGED. Pushed to origin.
- Milestones: `f948c5bd` zoom ramp · `e9abcee7` peek/select/toolbar (slice 2) · `2a1d188f` overlap/artefact fix · `2bbb5e31` 2-up crop-relax + display-cache aspect · `ec196d12` continuous zoom + gap-clustering · `fb3ba72e` peek/select/drag re-host · `a28a57d3` zoom-polish (rung ladder + segment removed).
- **Dev flag:** `settings.streamUseCollectionViewGrid` (`SettingsView.swift` "Stream grid (UICollectionView)", Developer section, default OFF). **Its caption is STALE** — says "feed level only / zoomed levels still use the old grid," which was true only at slice 0; it now drives the whole zoom range. Fix the caption at flag-flip.

## Next steps (in order)

1. **Carl's verdict on build 1060** (the open feel-question below) — the column-step, the gesture feel (peek/select/drag arbitration, drag-paint reliably painting not scrolling), and the continuous-zoom feel.
2. **(Conditional) the interpolating layout** — only if Carl says the column-count step bugs him (see below).
3. **Re-host the spine + ViewTime heatmap** onto the new grid's scroll (`scrollViewDidScroll` → `applyAutoTrack` + the visible-cell block shares). Fold in the audit's finding #2 (the spine draws one rect-view per photo → a single `Canvas`) and the crop-relax's deferred note (the spine height estimate still assumes a square grid in the masonry zone).
4. **Verify heart + matrix parity** on the new grid.
5. **Flip the flag to default-on**, retire the old eager grid path, remove the toggle, fix the stale caption.
6. **Docs (ship with the promotion):** `data-model.md` gets the new `DisplayCacheRecord.displayAspect` field + the gap-cluster grouping model; write an **ADR** for the grid rebuild. The diagram is already in the Library.
7. **Promote** `integ/stream-wave-2` + `feat/stream-collectionview-grid` toward staging → main (the wave + the rebuild land together).

## The one open feel-question

The zoom-polish removed the discrete rung scaffolding and made the **size** genuinely continuous — but the **column-count transition** (e.g. 3-across → 4-across when you pinch past a boundary) still **steps**. The animate-on-crossing approach that was built (a 0.22s `UIView.animate` in `StreamGridView`) **gets clobbered** by the per-tick `invalidateLayout` of the continuous resize (the review confirmed it — `reflowLayoutForZoomTick`, the next tick re-applies frames outside the animation block). So the column change isn't smooth as-built.

The **proper fix** (deferred pending Carl's verdict): a **continuous interpolating layout** — instead of the column count jumping at a hard threshold, blend each cell's frame between the N-column and (N+1)-column arrangements over a transition band, driven per-tick by the continuous size scalar (the same mechanism as the size, so it can't be clobbered). This is the Apple-grade approach. It is meatier and was intentionally NOT built yet — Carl is feeling build 1060 first to decide whether the continuous size alone is enough or the column step needs the interpolation.

## Deferred / known items

- **Column-transition clobbering** → the interpolating layout above (the headline open item).
- `warmEntireFeed` can drive an O(N²) layout-invalidation storm on a cold feed as aspects backfill (crop-relax review, `nice`).
- Audit finding **#3**: `FloatingToolPill` arm-confirm countdown ring uses a manual 60-step `Task.sleep` loop → should be one `withAnimation` (MIGRATE-LATER, small).
- `displayAspects` equality fingerprint recomputed map-wide per publish (perf `nit`).
- A test-hook (`animatedColumnReflowCount`) is documented as tested but isn't — moot once the animate approach is replaced by interpolation.

## Watch-outs / hard-won lessons

- **Device-visual bugs: use the sim-screenshot loop with VARIED-ASPECT content** — uniform placeholders masked the real bug twice. Don't blind-fix on the device.
- **Framework-first** is now a hard rule (memory). The grid was the cautionary tale.
- **Privacy invariant (load-bearing):** `displayAspect` and the heart `favourite` live ONLY in the local encrypted `DisplayCacheRecord` — never synced, never sent to the relay, never EXIF/XMP, crypto-shredded with the record. The blind relay never sees photo dimensions. Adding aspect was deliberately a LOCAL change, not a protocol change.
- **The sim cannot drive a real pinch *release* or gesture *feel*** — it verifies routing/logic via screenshots; the feel (zoom smoothness, gate weight, paint-vs-scroll) is device-only.
- **Build recipe:** `source ~/.config/myclick/asc.env`, run `generate-build-info.sh` BEFORE `xcodegen generate`, incremental `xcodebuild` Debug for device id `6674E9EC-4824-575C-B891-6366AA311FB7`, `devicectl` install + launch. (`project_device_build_recipe_asc_key`.)
- CFBundleVersion still bakes as `1` (the known #128 cosmetic gap) — the viewfinder build number is correct from `BuildInfo.number`.

## References

- **Memory:** `project_stream_grid_uicollectionview_rebuild` (the rebuild decision + progress), `feedback_prefer_framework_over_custom_components` (the hard rule), `project_device_build_recipe_asc_key`.
- **Diagram:** `docs/diagrams/stream-grid-architecture.html` — Library deep link `docs/library/index.html#docs-diagrams-stream-grid-architecture-html`.
- **Key files:** `ios/MyClick/StreamingUI/Stream/{StreamGridView,StreamGridLayout,StreamGapCluster,StreamViewModel,StreamDisplayCacheStore,StreamZoomLadder,StreamLayoutEstimate}.swift`; `ios/MyClick/Review/LightTable/Pill/StreamToolPillContent.swift`; `ios/MyClick/Settings/SettingsView.swift` (the flag).
- **Suggested next-session skills:** the sim-screenshot verification loop (the discipline that cracked the visual bugs); `myclick-workbench` only if recognition-bench work resurfaces (unrelated); the device-build recipe memory; `manage-issues-intake` if filing the deferred items as backlog.
