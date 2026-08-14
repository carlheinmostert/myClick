---
name: wb-session-update
description: Waveboard session update — record what changed on this session's wave (status, PR number, build number, a test verdict) onto the wave board. Use when Carl says "update the wave board", "mark this merged", "log build N", "record PR #NNN", "mark test X pass/fail", or after a meaningful change to the current line of work.
argument-hint: "[what changed — e.g. 'PR 612 opened' / 'build 1502' / 'K3 pass']"
---

# wb-session-update

Push what changed onto this session's wave — its row on the wave board. The
helper does the mutation; this skill gathers the change and confirms.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP.** Warn Carl the branch was forked off the wrong
  base; do not proceed.
- `registered: false` → run **wb-session-start**'s registration flow first, then
  come back and continue this update.
- `registered: true` → proceed.

## 1. Gather what changed

From the argument or by asking briefly. Map to helper flags:

| You heard | Flag |
| --- | --- |
| the wave's status ("merged", "in progress", "open", "handover") | `--status "<value>"` |
| a PR number | `--pr <n>` (also folds into `prs[]`) |
| a build number a fix shipped in | `--build <n>` |
| merge target changed | `--merge-target <branch>` |
| a test verdict | `--test "ID:STATUS[:notes]"` (STATUS ∈ Pending/Pass/Fail/Blocked/Deferred) |
| a stack-count refresh | `--stack-count N --stack-building M` |

## 2. Apply

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  [--status …] [--pr …] [--build …] [--test "…"] [--merge-target …]
```

(You can address the wave by `--label` instead of `--branch` if you prefer.
`update-row` is the helper's command name — the row it updates is this wave.)

## 3. Show the updated wave

The helper prints the wave's JSON after a successful update. Reflect the change
back to Carl in one line, plain English (e.g. "wave K now Merged, PR #612
logged, K3 marked Pass"). If a device build was involved, this is a natural place to
also post the scoped test/feedback table for that build.

## Rules

- Only mutate fields that actually changed — the helper touches present flags
  only.
- The board is canonical on main; never hand-edit the JSON. The helper is the
  only writer.
- Fail loud: if `update-row` errors (e.g. this branch has no wave on the board),
  surface it — don't pretend it worked.
