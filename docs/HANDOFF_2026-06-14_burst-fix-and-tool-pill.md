# Handover brief — burst-crash memory fix + floating tool pill (2026-06-14)

## Table of contents

1. [Status at a glance](#status-at-a-glance)
2. [The one branch that bundles everything](#the-one-branch-that-bundles-everything)
3. [Feature 1 — burst-crash memory fix (build 444)](#feature-1--burst-crash-memory-fix-build-444)
4. [Feature 2 — floating tool pill](#feature-2--floating-tool-pill)
5. [Viewfinder bug fixes](#viewfinder-bug-fixes)
6. [Branch and worktree map](#branch-and-worktree-map)
7. [Device-test checklist (next steps)](#device-test-checklist-next-steps)
8. [Parked and related](#parked-and-related)

## Status at a glance

Two features are built, committed, and full-suite-green (769 tests, 0 failures on the iPhone 17 Pro simulator), and **both are device-test-pending** — they were finished while the test iPhone was remote with Carl, so nothing has been run on a real device, nothing is deployed, and nothing is merged to staging. This brief is the resume point.

## The one branch that bundles everything

**`feat/floating-tool-pill` @ `4ce3fd0`** (worktree `.claude/worktrees/pill-build`). It forked off `feat/lt-burst-wave`, so it already contains the burst-crash memory fix (build 444) **and** the floating tool pill **and** the two viewfinder bug fixes. Building this one branch for the device covers all of it.

## Feature 1 — burst-crash memory fix (build 444)

The rapid-fire-with-a-face Jetsam crash was three stacked memory accumulators, found and fixed in sequence:

- **(a) Decoded ~48 MB originals** piling up in the review tray → released after the pocket persists (build 440).
- **(b) CoreImage rotation-context intermediate cache** → `cacheIntermediates: false` on `RecognitionEngine`'s rotation/upright contexts (build 441).
- **(c) The dominant one — the obscured render was IOSurface/GPU-backed.** `SegmentationObscurer`/`EllipseObscurer` returned `createCGImage` on the Metal-backed context, so the render lived in GPU memory; the save then read it several times (encode render JPEG, encode original PNG, draw thumbnail) and pinned the surface per photo. It stacked in the `CoreImage` + `IOSurface` VM categories (resident, while malloc stayed flat) and Jetsam-killed at ~3 GB. **Fix (build 444):** `renderObscured` / `cpuBackedCopy` in `ObscurerSupport.swift` copy the render into heap memory before returning, so the GPU surface frees per photo; plus a leaf-level `autoreleasepool` in `ImageCodec.encode`. The cap-1 persist permit (build 443 — `persistToPocket` awaited inside the permit) bounds live originals.

**The device A/B bench is the unverified part.** Script: `/tmp/run-ab-bench.sh` — it waits for the device, installs, runs `-CaptureBurstProbe -ObscurerGPUBacked` (the old GPU path = reproduce the climb) then `-CaptureBurstProbe` (the fix = expect flat), and pulls `capture-burst-probe.json` with a `coreImageMB` / `ioSurfaceMB` / `mallocHeapMB` split. The probe now mirrors the live save's consume path (encode render + original + thumbnail) so it reproduces the climb camera-off. The simulator cannot reproduce this (macOS swaps and uses a different CoreImage backend; iOS compresses-then-Jetsams) — device only. Root-cause was found by a multi-agent workflow plus three adversarial verifiers.

## Feature 2 — floating tool pill

A shared, mode-aware floating pill (Carl's locked design). Sliders icon; floats above the zoom transform; drag = move; release → snap to the nearest edge and auto-dim; single tap = flip a reversible toggle; hold-to-commit (a ring fills, release at full) plus the undo window for destructive finalizers; more than one tool → long-press fans out a tray and finalizers commit as tray items. Three surfaces, each with its own saved position (viewfinder, Light Table strip, Light Table loupe); the position is normalized so it adapts to size and orientation.

Light Table tools:

- **Shred table (up-glyph)** — bulk crypto-shred the undecided negatives only; the drying line (kept prints) is **sacred** and structurally unreachable; hold-to-commit.
- **Manual obscure** — toggle, **default off**, state shared across strip and loupe; turning it on makes placement modal (this fixes the bug where manual-obscure triggered accidentally while browsing). Zoomed-out: place a coarse centered mask on the thumbnail, double-tap to open the loupe and fine-tune the same mask.
- **Develop (down-glyph)** — finish the keepers to Apple Photos and shred their originals; hold-to-commit.
- **Markers** — toggle, **default on**, shows the obscuring footprint only and never reveals the faces underneath.

The up/down swipe glyphs appear next to Shred and Develop only (they mirror the per-photo swipe axis: up = discard, down = keep/finish). The viewfinder mounts the pill framework but has no tool yet (Normal Mode is a separate, unbuilt feature, out of scope). All four privacy invariants were confirmed by adversarial review.

**Device-verify-pending:** the pill's coordinate basis and its position/snap in **landscape** — the simulator can't show orientation-true device geometry, so this is the main thing to eyeball on a real phone.

## Viewfinder bug fixes

Also committed in `4ce3fd0`:

1. **The Light Table button lost its last-photo glyph.** Root cause (the hypothesized burst-memory reorder was disproved): the count-badge work gated the whole button behind on-table-count > 0, so it vanished when the table emptied. Fixed by also showing it whenever a last thumbnail exists.
2. **Landscape roll.** The button thumbnail now counter-rotates with `model.glyphRotation` so the picture stays upright as the phone turns. Device-verify the actual roll (the simulator can't fire real rotation).

## Branch and worktree map

- `feat/floating-tool-pill` @ `4ce3fd0` — worktree `.claude/worktrees/pill-build` — **the bundle to build for the device.**
- `feat/lt-burst-wave` @ build 444 — worktree `.claude/worktrees/wave-integrate` — the memory-fix lineage the pill branch forked from.
- `main` — documents only (this brief, ADR-0008, the protocol amendment).

## Device-test checklist (next steps)

When the iPhone is back on the Mac:

1. Build `feat/floating-tool-pill` for the device and install.
2. Re-arm `/tmp/run-ab-bench.sh` for the memory A/B verdict — confirm the CoreImage + IOSurface categories stop climbing and the peak lands near ~700 MB instead of ~3 GB.
3. Carl drives: the rapid-fire-with-a-face burst (memory fix), the pill across all three surfaces including landscape, and the two viewfinder fixes.
4. Then consolidate the verified work toward staging.

## Parked and related

- **ADR-0008** (pocket per-item metadata sidecars, replacing the monolithic `journal.enc`) landed on main and PROTOCOL §8.8/§8.9 were amended — the design is done, the implementation is pending; it unlocks parallel pocket writes and resolves issue #247.
- Open follow-ups: issues #245 / #246 (memory-fix test debt) and #247 (journal serialization), plus the persist-cost ideas (reuse the live render; store the camera's compressed original bytes instead of re-encoding PNG).
- Standing rules captured this session: design every UI affordance for both landscape and portrait; keep tech concepts in normal-size prose (heavy inline-code renders small and hard to read).
