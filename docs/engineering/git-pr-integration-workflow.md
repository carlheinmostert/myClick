# Git and pull-request workflow — two tiers

*Status: Adopted 2026-07-02. Describes how feature work stacks into integration branches and lands on `staging`.*

## Table of contents

1. [Why two tiers](#1-why-two-tiers)
2. [The two tiers](#2-the-two-tiers)
3. [Branch naming](#3-branch-naming)
4. [When to open a draft PR](#4-when-to-open-a-draft-pr)
5. [Draft, ready, merge](#5-draft-ready-merge)
6. [How "done" maps to PR state](#6-how-done-maps-to-pr-state)
7. [Closing superseded PRs](#7-closing-superseded-prs)
8. [Useful commands](#8-useful-commands)
9. [Staging branch protection and CI](#9-staging-branch-protection-and-ci)
10. [Relationship to docs on main](#10-relationship-to-docs-on-main)
11. [Tracking which feature you are testing](#11-tracking-which-feature-you-are-testing)
12. [Does a PR open automatically?](#12-does-a-pr-open-automatically)
13. [Device test failed after merge — fix forward](#13-device-test-failed-after-merge--fix-forward)
14. [Integration wave board](#14-integration-wave-board)

---

## 1. Why two tiers

myClick often ships several related fixes as one device build — a layout wave, a Stream feature stack, a feedback round. If every feature branch opened straight into `staging`, you get merge conflicts, half-tested combinations, and staging moving under your feet while you are still stacking.

The two-tier model separates **stacking** from **shipping**:

- **Tier 1** lets you merge finished feature branches into a shared **integration branch** (`integ/*`) without touching `staging`.
- **Tier 2** is the single PR from that integration branch into **`staging`**, where CI and branch protection gate the merge.

`staging` stays the integration branch for the whole repo (managed-issues, phone builds, Supabase staging). The `integ/*` branches are short-lived umbrellas for one wave or feature set.

---

## 2. The two tiers

| Tier | From | Into | Purpose | CI today |
| --- | --- | --- | --- | --- |
| **1** | `feat/*`, `fix/*`, `docs/*` | `integ/*` | Stack related work; resolve conflicts early | Does **not** run (see [§9](#9-staging-branch-protection-and-ci)) |
| **2** | `integ/*` | `staging` | Ship a tested bundle to the shared integration branch | **Build & test (iOS simulator)** required |

**Typical flow:**

```text
feat/light-table-layout-ratios ──┐
feat/light-table-publish      ──┼──► integ/light-table-layout-wave ──► staging
fix/cfbundleversion           ──┘
```

For a single, small change that does not need stacking, you may still open **Tier 2 directly** (`feat/something` → `staging`). Use judgment: if Carl expects one numbered device test list covering multiple branches, use an `integ/*` branch.

---

## 3. Branch naming

Follow the repo prefixes from CLAUDE.md:

| Prefix | Use |
| --- | --- |
| `feat/` | New behaviour or UI |
| `fix/` | Bug fix |
| `docs/` | Documentation only |
| `chore/` | Tooling, CI, repo hygiene |
| `integ/` | Integration umbrella (Tier 1 target and Tier 2 source) |

Examples: `integ/stream-feature-wave`, `integ/light-table-layout-wave`, `feat/light-table-streaming-destinations`.

---

## 4. When to open a draft PR

Open a **draft PR early** when:

- You want visibility on stacking progress (Tier 1 into `integ/*`).
- The branch builds but is not ready for Carl's device list.
- You are waiting on another branch to merge into the same `integ/*` first.
- Database migrations or Supabase staging apply must land before merge (hold Tier 2 as draft until the DB is ready).

Keep it **draft** until:

- Tier 1: simulator tests pass locally for the combined stack, or you explicitly want a review of the integration diff.
- Tier 2: CI is green (or docs-only skip applies) and you are ready for merge-mode or Carl's explicit merge go-ahead.

Do **not** mark ready just because the code compiles. "Ready" means the next gate in the chain — review, CI, or device test — can actually run.

---

## 5. Draft, ready, merge

```text
[work on branch]
      │
      ▼
 open draft PR  ──►  push commits  ──►  mark "Ready for review"
      │                                        │
      │                                        ▼
      │                              CI green (Tier 2 only)
      │                                        │
      │                                        ▼
      │                              merge (Carl or /manage-issues merge)
      │                                        │
      └────────────────────────────────────────┘
                    close or delete integ/* when done
```

**Tier 1 (`feat/*` → `integ/*`):**

1. Branch `integ/my-wave` from `staging` (or from the current tip of an existing integ branch if extending a wave).
2. Merge or rebase feature branches into it.
3. Open a **draft** PR: base = `integ/my-wave`, compare = `feat/my-slice`.
4. When the slice is in, mark ready if you want a review; merge into `integ/*`.
5. Repeat for each slice.

**Tier 2 (`integ/*` → `staging`):**

1. Open PR: base = `staging`, compare = `integ/my-wave`.
2. Wait for **Build & test (iOS simulator)** on GitHub (self-hosted Mac mini).
3. Carl device-tests from a `.dev` build stamped from this branch (or from staging after merge).
4. Merge when CI is green and Carl gives an explicit merge go-ahead (or merge-mode sweep for queued `awaiting-merge` PRs).

**Never force-push** to `staging` or `main`. Update a PR branch with merge commits or `gh pr update-branch` when behind staging.

---

## 6. How "done" maps to PR state

| What you mean | PR / board state |
| --- | --- |
| Still coding | Draft PR, or no PR yet |
| Slice merged into `integ/*`, wave continues | Tier-1 PR merged; integ branch stays open |
| Wave ready for staging | Tier-2 PR open (draft until CI green) |
| CI green, waiting for Carl | Ready for review; issue `status:awaiting-merge` if tracked |
| Merged to staging, needs device pass | Merged; issue `status:awaiting-validation` |
| Carl passed on device | Issue closed or `status:done` |

Feature "done" is **not** "merged to staging" alone — for iOS work, device verification is the usual last gate unless the change is sim-only or docs-only.

---

## 7. Closing superseded PRs

When a wave is rebuilt on a fresh integ branch or squash-merged elsewhere:

1. Comment on the old PR: which PR or branch superseded it, and whether anything was dropped.
2. Close the PR **without merging** (GitHub: Close pull request).
3. Delete stale remote branches when no longer referenced.

Example: `integ/stream-feature-wave` shipped via a newer `integ/stream-grid-rebuild` — close the old Tier-2 draft with a one-line pointer to PR #546.

---

## 8. Useful commands

**Create integration branch from staging:**

```bash
git fetch origin staging
git checkout -b integ/my-wave origin/staging
git push -u origin integ/my-wave
```

**Tier 1 — draft PR (feature into integ):**

```bash
gh pr create --base integ/my-wave --head feat/my-slice --draft \
  --title "feat(ios): my slice for the wave" \
  --body "Refs #NNN. Tier 1 — stacks into integ/my-wave."
```

**Tier 2 — draft PR (integ into staging):**

```bash
gh pr create --base staging --head integ/my-wave --draft \
  --title "integ: my-wave → staging" \
  --body "Refs #NNN. Tier 2 — device test list in handover."
```

**Mark ready when CI / local tests are satisfied:**

```bash
gh pr ready
```

**Update branch when behind staging (no force-push):**

```bash
gh pr update-branch <pr-number>
```

**Merge (when allowed — CI green, explicit go-ahead):**

```bash
gh pr merge <pr-number> --merge
```

Use **`Refs #NNN`** in the PR body when merge should not auto-close the issue; use **`Fixes #NNN`** only when merge should close it.

---

## 9. Staging branch protection and CI

**Branch protection on `staging`** requires the status check named exactly:

`Build & test (iOS simulator)`

That check comes from [.github/workflows/ios-ci.yml](../../.github/workflows/ios-ci.yml).

**What triggers CI today:**

| Event | Branches |
| --- | --- |
| `pull_request` | `staging`, `main` |
| `push` | `staging` (iOS paths only) |

**Tier 1 PRs (`feat/*` → `integ/*`) do not trigger this workflow** because `integ/**` is not listed under `pull_request.branches`. That is intentional for now: stacking stays lightweight; the author runs the simulator suite locally before merging into `integ/*`.

**Recommended follow-up (not yet applied):** extend the workflow so Tier 1 PRs also report the same check name when iOS files change:

```yaml
on:
  pull_request:
    branches: [staging, main, 'integ/**']
```

Before changing the workflow, confirm branch protection does not need a separate rule for `integ/*` targets and that the self-hosted runner capacity is acceptable for integration PR volume. The check name must stay **`Build & test (iOS simulator)`** — GitHub matches required checks by that exact string.

For **docs-only** or **backend-only** PRs to `staging`, the workflow still runs but completes green immediately when no files under `ios/` changed (change-detection step inside the job).

---

## 10. Relationship to docs on main

Engineering specs, ADRs, and the Library manifest on **`main`** follow the direct-to-main doc flow in CLAUDE.md. This workflow doc lives in the repo for engineers and agents working on branches; when it changes materially, update `docs/library/library.json` and run:

```bash
python3 scripts/build-library.py
```

The PR template at [.github/pull_request_template.md](../../.github/pull_request_template.md) is pre-filled on every new GitHub pull request and points back here for base-branch guidance.

---

## 11. Tracking which feature you are testing

The integration branch is **one app**; each feature keeps its **own PR** so device feedback maps back to the right branch. You do **not** need a separate stack spreadsheet if every slice has a draft PR from day one.

| GitHub view | Meaning |
| --- | --- |
| **Merged** PRs into `integ/my-wave` | Features **in** this phone build (the stack) |
| **Open** draft PRs into `integ/my-wave` | Features **not** in the build yet (backlog) |

**Before installing an `integ/*` build:**

1. On GitHub: `integ/my-wave` → Pull requests → **Merged** — that list is your stack. Link those PR numbers in the Tier-2 PR (`Merged Tier-1 PRs: #580, #581`).
2. Each Tier-1 PR owns its **device test checklist** in the PR body. Tier-2 can link to those PRs instead of copying every step.
3. When something fails, note which PR / test step failed (e.g. "#581 B2 fail") — see [§13](#13-device-test-failed-after-merge--fix-forward).

**Git history:** `git log integ/my-wave --oneline --merges` shows merge commits if you need them locally.

---

## 12. Does a PR open automatically?

**No.** Creating a branch — locally or on GitHub — does **not** open a pull request.

| Action | Opens a PR? |
| --- | --- |
| `git checkout -b feat/my-thing` | No |
| `git push -u origin feat/my-thing` | No |
| GitHub **Compare & pull request** banner after push | Only if you click it |
| `gh pr create --draft …` | Yes |
| The PR template (`.github/pull_request_template.md`) | Pre-fills the form **when you create a PR** — it is not a bot |

**Convention for Carl and agents:** when starting substantive feature work, create the branch **and** open a **draft PR** in the same session (Tier 1 into `integ/*`, or Tier 2 when landing a wave). Say *"branch + draft PR"* explicitly if you want an agent to do both.

Example after pushing a new feature branch:

```bash
gh pr create --base integ/my-wave --head feat/my-slice --draft \
  --title "feat(ios): my slice" \
  --body "Tier 1. Refs #NNN."
```

---

## 13. Device test failed after merge — fix forward

Merging a Tier-1 PR **closes** it and puts that slice on `integ/*`. A failed phone test does **not** mean you unmerge or reopen that PR. It means: **landed once, not verified yet — fix on the feature branch and merge again.**

### Normal path (use this almost always)

1. **Comment** on the merged PR or the Tier-2 PR: what failed (e.g. "#581 — B2: rain missing on empty Click row").
2. **Check out the feature branch** — not `integ/*`:
   ```bash
   git checkout feat/my-slice
   # fix, commit
   git push
   ```
3. **Land the fix on integration** — either:
   - Open a **new draft PR** `feat/my-slice` → `integ/my-wave` (GitHub allows this after the first merge closed), or
   - Local merge: `git checkout integ/my-wave && git merge feat/my-slice && git push`
4. **Reinstall** from `integ/my-wave` and **retest that feature's checklist** (plus a quick smoke pass).
5. When it passes, the feature is verified for this wave. The **original** merge PR stays **Merged**; fixes are additional commits (and optionally a second small Tier-1 PR).

**Do not** try to "reopen" a merged PR for fixes. **Do not** habitually fix on `integ/*` — fixes belong on `feat/*` so history stays per-feature.

### When to revert a merge (rare)

Revert the merge commit on `integ/*` only if the broken slice makes the **whole** build untestable and you need other stacked features without it:

```bash
git checkout integ/my-wave
git revert -m 1 <merge-commit-sha>
git push
```

Fix on `feat/my-slice`, then merge into `integ/*` again when ready. Use this sparingly — most failures are fix-forward.

### How this maps to PR state

| Situation | PR state | Action |
| --- | --- | --- |
| First merge into integ | Tier-1 PR **Merged** (closed) | Expected |
| Device fail | Still **Merged** — fine | Comment; fix on `feat/*` |
| Fix landed | New commits on integ (via merge or new Tier-1 PR) | Retest that feature |
| Device pass | Feature done for this wave | Tier-2 can proceed when whole stack passes |

**One line:** merge closes the PR, not the feature — failed device test means more commits on the feature branch and merge into integ again, not unmerge.

---

## 14. Integration wave board

The **wave board** is the permanent, evolvable management list — **one row per active `integ/*` branch**, with **feature branches listed under each integ**.

| | |
| --- | --- |
| **Spoken name** | **Wave board** |
| **File** | [docs/engineering/integration-wave-board.md](integration-wave-board.md) |
| **Ask** | *Show the wave board* · *Update the wave board* · *Wave board: integ/foo — #573 B2 fail* · *Wave board: phone build 1104 from integ @ 132083fb* |

Multiple integration branches can be active at once (e.g. light-table wave + a recognition wave); each has its own feature-branch table and device-test rows. It **replaces** `docs/wave-status/wave-status.json` for integration-wave device pass tracking.

**Phone build tracking:** record `deviceBuild.number` + `deviceBuild.integTip` when Carl installs from an integ branch. The board computes **On your phone?** per merged feature — **Merged** into integ does not automatically mean on the current phone build. See [integration-wave-board.md § Phone build vs merged features](integration-wave-board.md#phone-build-vs-merged-features).

When an integ lands on `staging`, move it to the board's History section and remove it from the Active integration branches table.
