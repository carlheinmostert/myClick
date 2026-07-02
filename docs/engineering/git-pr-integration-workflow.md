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

The integration branch is **one app**; each feature keeps its **own label** so device feedback maps back to the right branch.

**Before installing an `integ/*` build:**

1. Fill the **Stacked in this build** table in the Tier-2 PR (labels A, B, C… — branch name and draft PR link per row).
2. Copy each feature's test steps into the **Device test checklist**, prefixed with the label (`A1`, `A2`, `B1`…).
3. When something fails on device, note the label (e.g. "B2 fail") — fix on that feature's branch, merge into `integ/*` again, reinstall, retest that section.

**Tier-1 draft PRs** should carry their own small test list for the slice. When the feature merges into `integ/*`, those steps become section B (or C…) in the integration PR.

**Git history:** `git log integ/my-wave --oneline --merges` shows which feature branches were merged and when.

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
