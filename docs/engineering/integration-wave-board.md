# Integration wave board

*The living management list for an active `integ/*` stack — features, PRs, device tests, and landing status. Replaces `docs/wave-status/wave-status.json` for integration-wave work (2026-07-02).*

## What to call this

| You say | Agent does |
| --- | --- |
| **"Show the wave board"** | Read this file and present the active wave tables (open items only by default). |
| **"Update the wave board"** | Edit this file after branch/PR/test changes; commit direct-to-`main` when doc-only. |
| **"Wave board: #573 B2 fail"** | Set test row B2 to Fail, note PR #573, increment iteration if repeating. |
| **"Wave board: B2 pass"** | Mark B2 Pass; check if wave ready for Tier 2. |
| **"Refresh wave board from GitHub"** | Sync PR merge state / open Tier-1 PRs from `gh`, then update this file. |
| **"Close the wave"** | Move active wave to [History](#history); clear active section for the next `integ/*`. |

**Short name:** **Wave board**  
**File:** `docs/engineering/integration-wave-board.md`

---

## Table of contents

1. [Active wave](#active-wave)
2. [Tier 1 — features in the stack](#tier-1--features-in-the-stack)
3. [Smoke — whole build](#smoke--whole-build)
4. [Tier 2 — land on staging](#tier-2--land-on-staging)
5. [Backlog — not in this build yet](#backlog--not-in-this-build-yet)
6. [History](#history)
7. [How to evolve this doc](#how-to-evolve-this-doc)

---

## Active wave

| Field | Value |
| --- | --- |
| **Wave id** | `light-table-wave-july` |
| **Integration branch** | `integ/light-table-wave-july` @ `132083fb` |
| **Based on** | `origin/staging` @ `3644fc43` |
| **Install from** | `integ/light-table-wave-july` |
| **Device build** | *(fill when installed — Settings → About)* |
| **Wave status** | **On device test** — Tier 1 merged; Tier 2 not opened |
| **Last updated** | 2026-07-02 |

**Merged Tier-1 PRs (stack inventory):** [#572](https://github.com/carlheinmostert/myClick/pull/572), [#573](https://github.com/carlheinmostert/myClick/pull/573)

---

## Tier 1 — features in the stack

One row per **test step** (not per branch). Source of truth for steps: the Tier-1 PR body on GitHub.

| Label | Feature branch | PR | PR merge | Test | Status | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| A | `feat/light-table-layout-ratios` | [#572](https://github.com/carlheinmostert/myClick/pull/572) | Merged | A1 — Light Table five-band layout portrait + landscape | Pending | |
| A | ↑ | ↑ | ↑ | A2 — Peanut handles full width on all surfaces | Pending | F14 in layout wave |
| A | ↑ | ↑ | ↑ | A3 — LT-3 publish picker shows new Clicks; F6 Places Done | Pending | |
| B | `feat/light-table-streaming-destinations` | [#573](https://github.com/carlheinmostert/myClick/pull/573) | Merged | B1 — Clicks list/hub: matrix rain on streaming rows | Pending | |
| B | ↑ | ↑ | ↑ | B2 — Light Table publish: bands match streaming Clicks | Pending | |

**Status values:** `Pending` · `Pass` · `Fail` · `Blocked` · `Deferred`

**On Fail:** fix on the feature branch → merge to `integ/*` again → set row back to `Pending` → add note with date/iteration. Do not unmerge the PR. See [git-pr-integration-workflow.md §13](git-pr-integration-workflow.md#13-device-test-failed-after-merge--fix-forward).

**Wave device-done when:** every Tier-1 row and smoke row is `Pass`.

---

## Smoke — whole build

| Test | Status | Notes |
| --- | --- | --- |
| S1 — App launches; no crash on Camera / Stream / Light Table | Pending | |

---

## Tier 2 — land on staging

| Field | Value |
| --- | --- |
| **PR** | *(not opened)* |
| **Base** | `staging` |
| **Head** | `integ/light-table-wave-july` |
| **CI** | **Build & test (iOS simulator)** required before merge |
| **Status** | Waiting for Tier-1 + smoke Pass |

Open Tier-2 draft PR when Carl is ready; paste links to merged Tier-1 PRs in the body.

---

## Backlog — not in this build yet

Open Tier-1 PRs targeting this `integ/*` (not merged) or features planned for a later merge.

| Feature branch | Draft PR | Status |
| --- | --- | --- |
| — | — | *(empty)* |

---

## History

Closed waves stay here — never delete rows; set wave status to `Landed` / `Dropped` / `Superseded`.

| Wave id | Integration branch | Tier-2 PR | Closed | Outcome |
| --- | --- | --- | --- | --- |
| — | — | — | — | *(none yet)* |

---

## How to evolve this doc

1. **New wave:** copy the Active wave + Tier 1 table structure; new `wave id` + `integ/*` branch; move previous wave to History.
2. **New Tier-1 slice:** add rows to Tier 1 (tests from that PR's checklist); add branch to stack inventory line.
3. **Device session:** Carl gives feedback as `#573 B2 fail` — update Status + Notes only unless scope changes.
4. **After Tier-2 merge:** move wave to History; set Tier-2 PR link and outcome `Landed on staging`.
5. **Commit:** doc changes direct-to-`main` (see CLAUDE.md). Regenerate Library: `python3 scripts/build-library.py`.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md)
