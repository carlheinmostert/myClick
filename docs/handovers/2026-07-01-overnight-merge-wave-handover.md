# Handover — Overnight merge wave (2026-07-01)

*2026-07-01. An autonomous overnight session finished the Stream grid rebuild wave and prepared two more merges. Everything targeted **staging** — nothing touched main or prod, no database migrations were applied, and nothing was installed to Carl's phone. This document is the pick-up point: one wave is **merged and done**, two are **staged and held for Carl** (one on a DB step, one on a device check). **First action next session: work the "What's waiting on Carl" checklist below.***

## Table of contents

- [TL;DR](#tldr)
- [Task A — Stream grid rebuild (MERGED)](#task-a--stream-grid-rebuild-merged)
- [Task B — Feedback wave (HELD on migrations)](#task-b--feedback-wave-held-on-migrations)
- [Task C — Landscape camera fix (HELD for device verification)](#task-c--landscape-camera-fix-held-for-device-verification)
- [Guardrails held](#guardrails-held)
- [What's waiting on Carl](#whats-waiting-on-carl)
- [References](#references)

## TL;DR

Three pieces of work moved tonight, all aimed at **staging** (never main, never prod):

- **A — Stream grid rebuild: MERGED to staging** (PR #546, CI green in ~3 minutes). The bespoke eager SwiftUI grid is gone; the UICollectionView engine fed by our own end-to-end-encrypted supply is now the default, with the old grid kept as a one-toggle fallback. 1954 tests pass. The only thing owed is a device build so Carl can feel two sim-only pieces (the matrix backdrop and the re-hosted timeline spine).
- **B — Feedback wave: staged and HELD.** The whole 19-item wave rebased cleanly onto staging (zero conflicts), 1964 tests pass, pushed to `origin/merge/feedback-wave`. It is a **draft** PR (#547), deliberately not merged, because its three database migrations could not be applied overnight (the Supabase MCP was down all night and the CLI can only safely see prod, which must not be touched). Merging the code ahead of its database would break the My Clicks hub and the photographer-request flow.
- **C — Landscape camera fix: staged and HELD.** Rebased onto staging, the two conflicts resolved by hand (kept staging's restructured pill components and re-applied "Model B" — no glyph rotation anywhere in the chrome). Build succeeds, 1962/1962 tests pass including every orientation suite. Pushed to `origin/merge/landscape-fix`. Not merged, no PR — it is held for a **device check** because the two things it changes are device-truth flips that a simulator cannot confirm.

## Task A — Stream grid rebuild (MERGED)

**Status: merged to staging. PR #546. CI green (~3 min). Done.**

This closes out the Stream grid rebuild epic. What landed:

- The **UICollectionView engine** (Apple's recycling grid) fed by **our own end-to-end-encrypted supply** — not PhotoKit, because our photos are encrypted blobs that never enter the Photos library, so PhotoKit cannot serve them.
- **Continuous zoom** (rests at any size, no snap) with **gap-based clustering** (bursts collapse into one honest cluster header; sparse photos flow).
- **2-up crop-relax** (true aspect at two columns or fewer; square at three or more).
- **Column re-pack** — build 1061, accepted.
- **Matrix backdrop** — dark peek glyphs when peeking, full-screen light glyphs at the wide end.
- **Re-hosted timeline spine + ViewTime heatmap** onto the new grid.
- The **dev flag flipped DEFAULT-ON** (`streamUseCollectionViewGrid`). The legacy eager grid is retained as a one-toggle fallback (Settings → Developer).

**1954 tests pass.** ADR-0031, the data-model note, and the Library entry were already on main from the epic's earlier work.

**Owed (Carl):** a device build (next build number 1062) so you can feel two pieces that are only sim-verified so far — the **matrix backdrop** and the **re-hosted spine**. The **2-across masonry-crossing blend** (the visual seam when the layout crosses from masonry into the 2-across arrangement) is parked as backlog issue **#545**; it is a polish item, not a blocker.

## Task B — Feedback wave (HELD on migrations)

**Status: staged, draft PR #547, HELD. Do not merge until the migrations are applied.**

The full feedback wave (the `integ/feedback-wave-full` integration branch) was **rebased onto staging with zero conflicts**, **1964 tests pass**, and pushed to `origin/merge/feedback-wave` at commit **`45c19007`**. It is open as **draft PR #547** and held.

**Why it is held.** The wave ships **three staging migrations** that could not be applied overnight:

- **0058** — request/approve photographer gating. This one is **sensitive but grandfathers** existing state (it does not retroactively lock anyone out).
- **0059** — recognised counts.
- **0060** — a covering index.

The **Supabase MCP was down all night**, and the Supabase **CLI can only safely reach prod** — the staging *branch* database is not visible via the CLI, and prod must not be touched. So there was no safe path to apply the migrations to staging overnight.

**The risk if merged early.** Merging the code ahead of its database would break the **My Clicks hub** and the **photographer-request RPCs** — the app would call functions/columns that do not yet exist on the staging DB.

**To finish (Carl):**

1. Apply the migrations, in order **0058 → 0059 → 0060**, to the **STAGING project `gjwsgizrruxhviuffhqj` ONLY** — never prod (`wmfunnzchykqkkeuqmev`).
2. Run `get_advisors` to confirm the schema is clean.
3. Mark **#547 ready**, let CI run, **merge**.
4. **Close the slice PRs #533–#542** (they are subsumed by the integration branch).

## Task C — Landscape camera fix (HELD for device verification)

**Status: staged, no PR, HELD for a device check. Do not merge until the two flips are confirmed on-device.**

The landscape fix (`fix/landscape-preview-fill-orientation`) was **rebased onto staging**. It had **two conflicts**, both resolved by hand:

- In **FloatingToolPill** and **StreamToolPillContent**, the resolution **keeps staging's restructured pill components** AND **re-applies Model B** — every `glyphRotation` / `.rotationEffect` was removed from the chrome. A grep confirms only **two historical comments** mentioning rotation remain (no live rotation code).

**Build succeeds. 1962/1962 tests pass**, including all orientation suites:

- CameraOrientationTests 34/34
- Pipeline 14/14
- ViewfinderModelTests 37/37
- PillPersistence 8/8

Pushed to `origin/merge/landscape-fix` at commit **`81c9b73f`**. **Not merged, no PR, no device build.**

**Why it is held.** The fix changes two **device-truth flips** that a simulator cannot verify:

- **Shutter edge side** (which edge the shutter sits on in landscape).
- **Selfie preview up/down** orientation.

Both must be confirmed on Carl's iPhone before merge, via **Settings → Developer → Camera orientation diagnosis → Cycle preview orientation**.

**Ordering note.** If **B is merged before C**, then **C needs a re-rebase** — the two share these files: `MyClickApp`, `LightTableView`, `FloatingToolPill`, `ToolCard`, `RingNavShell`, `ViewfinderModel`, `ViewfinderView`. Rebase C onto staging again after B lands.

## Guardrails held

- **Nothing merged to main or prod.** The only merge was A → staging.
- **No database migrations applied.** The three staging migrations were blocked (MCP down, CLI prod-only) and left for Carl.
- **No installs to Carl's phone.**

## What's waiting on Carl

A short checklist to clear the night's work:

1. **B — Feedback wave:** apply the three staging migrations (0058 → 0059 → 0060) to **staging `gjwsgizrruxhviuffhqj` only**, run `get_advisors`, then mark **#547** ready, CI, **merge**, and **close #533–#542**.
2. **C — Landscape fix:** device-verify the two flip binaries (shutter edge side; selfie preview up/down) via Settings → Developer → Camera orientation diagnosis → Cycle preview orientation, then **merge** (**re-rebase first if C lands after B**).
3. **A — Stream grid (optional):** cut a device build (1062) to feel the **matrix backdrop** and the **re-hosted spine** on real hardware.
4. **staging → main promotion** remains a separate, deliberate step — it carries a **privacy review** for the photographer-gating item (migration 0058).

## References

- **Stream grid rebuild epic:** `docs/handovers/2026-06-30-stream-grid-uicollectionview-rebuild-handover.md`
- **Stream feature wave + feedback stack origin:** `docs/handovers/2026-06-30-stream-feature-wave-and-feedback-stack-handover.md`
- **ADR-0031** — Stream grid on UICollectionView (already on main)
- **PRs:** #546 (A, merged), #547 (B, draft/held), #545 (backlog — masonry-crossing blend)
- **Held branches:** `origin/merge/feedback-wave` (`45c19007`), `origin/merge/landscape-fix` (`81c9b73f`)
