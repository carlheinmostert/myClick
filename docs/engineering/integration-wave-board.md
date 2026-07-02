# Integration wave board

*Living management list for **`integ/*` branches** — feature branches stacked on each, PRs, device tests, Tier-2 landing. Replaces `docs/wave-status/wave-status.json` for integration-wave work (2026-07-02).*

## What to call this

| You say | Agent does |
| --- | --- |
| **"Show the wave board"** | Read this file; show **all active integration branches** and each branch's feature stack + open tests. Omit History unless asked. |
| **"Update the wave board"** | Edit after branch/PR/test changes; commit direct-to-`main` when doc-only. |
| **"Wave board: integ/light-table-wave-july — #573 B2 fail"** | Update that integ section; prefer naming the integ branch when you have more than one. |
| **"Wave board: B2 pass"** | Mark B2 Pass on the integ branch Carl is testing (or ask which integ if ambiguous). |
| **"Refresh wave board from GitHub"** | Sync each active integ branch from `gh pr list --base integ/...`; update merge state and backlog. |
| **"Close the wave"** / **"Close integ/light-table-wave-july"** | Move that integ block to [History](#history); remove from Active integration branches. |

**Short name:** **Wave board**  
**File:** `docs/engineering/integration-wave-board.md`

---

## Table of contents

1. [Active integration branches](#active-integration-branches)
2. [Stacks — one section per integ branch](#stacks--one-section-per-integ-branch)
3. [History](#history)
4. [How to evolve this doc](#how-to-evolve-this-doc)

---

## Active integration branches

Every **`integ/*` branch you are currently stacking or device-testing** gets one row here. Add a row when you create a new integ branch; remove it when the wave closes (History).

| Integration branch | Wave id | Status | Tip | Based on `staging` | Device build | Tier-2 PR |
| --- | --- | --- | --- | --- | --- | --- |
| [`integ/light-table-wave-july`](#integlight-table-wave-july) | `light-table-wave-july` | **On device test** | `132083fb` | `3644fc43` | *(not set)* | *(not opened)* |

*Old `integ/*` branches still on GitHub but not listed here are **not active** — revive by adding a row + stack section, or leave archived.*

**Last updated:** 2026-07-02

---

## Stacks — one section per integ branch

Duplicate this block for each row in [Active integration branches](#active-integration-branches).

---

### `integ/light-table-wave-july`

**Install from:** `integ/light-table-wave-july`  
**Wave device-done when:** every device-test row below is `Pass`.

#### Feature branches in this stack

| Label | Feature branch | Tier-1 PR | Into integ | Notes |
| --- | --- | --- | --- | --- |
| A | `feat/light-table-layout-ratios` | [#572](https://github.com/carlheinmostert/myClick/pull/572) | Merged | Layout wave (~50 commits) |
| B | `feat/light-table-streaming-destinations` | [#573](https://github.com/carlheinmostert/myClick/pull/573) | Merged | Matrix rain + publish destinations |

#### Backlog — Tier-1 not merged into this integ yet

| Feature branch | Draft PR → this integ | Status |
| --- | --- | --- |
| — | — | *(empty)* |

#### Device tests

One row per test step. Steps are copied from Tier-1 PR bodies; GitHub checkboxes on #572 / #573 stay in sync.

| Label | Feature branch | PR | Test | Status | Notes |
| --- | --- | --- | --- | --- | --- |
| A | `feat/light-table-layout-ratios` | #572 | A1 — Light Table five-band layout portrait + landscape | Pending | |
| A | ↑ | #572 | A2 — Peanut handles full width on all surfaces | Pending | F14 |
| A | ↑ | #572 | A3 — LT-3 publish picker; F6 Places Done | Pending | |
| B | `feat/light-table-streaming-destinations` | #573 | B1 — Matrix rain on streaming Clicks rows | Pending | |
| B | ↑ | #573 | B2 — Publish bands match streaming Clicks | Pending | |
| S | *(whole stack)* | — | S1 — Launches; no crash Camera / Stream / Light Table | Pending | smoke |

**Status:** `Pending` · `Pass` · `Fail` · `Blocked` · `Deferred`

**On Fail:** fix on the **feature branch** → merge to **this integ branch** again → row back to `Pending`. See [git-pr-integration-workflow.md §13](git-pr-integration-workflow.md#13-device-test-failed-after-merge--fix-forward).

#### Tier 2 — this integ → `staging`

| Field | Value |
| --- | --- |
| **PR** | *(not opened)* |
| **Head** | `integ/light-table-wave-july` |
| **CI** | **Build & test (iOS simulator)** required |
| **Status** | Waiting for device tests Pass |

---

<!-- Copy from here for the next active integ branch:

### `integ/my-next-wave`

**Install from:** `integ/my-next-wave`

#### Feature branches in this stack
| Label | Feature branch | Tier-1 PR | Into integ | Notes |
...

-->

---

## History

Closed integration branches — never delete; record outcome and Tier-2 PR.

| Integration branch | Wave id | Feature branches (summary) | Tier-2 PR | Closed | Outcome |
| --- | --- | --- | --- | --- | --- |
| — | — | — | — | — | *(none yet)* |

---

## How to evolve this doc

1. **New integ branch:** add a row to **Active integration branches**; copy the stack section template; link the row to `#integbranch-name` anchor.
2. **New feature on an integ:** add row under that integ's **Feature branches** + device-test rows from the Tier-1 PR checklist.
3. **Device feedback:** `Wave board: integ/foo — #NNN B2 fail` — update that integ's device-test table only.
4. **Close integ:** move its block to **History**; remove from Active table.
5. **Commit:** doc changes direct-to-`main`. Regenerate Library: `python3 scripts/build-library.py`.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md)
