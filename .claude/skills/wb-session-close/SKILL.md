---
name: wb-session-close
description: Waveboard session close — retire this session's workline from the board once its branch is merged or abandoned, optionally remove the worktree and archive the session. Use when Carl says "close this session", "wrap up the workline", "this is done", "clean up the board", or after a branch has merged and the session's work is finished.
argument-hint: "[optional note on the outcome]"
---

# wb-session-close

Retire a finished workline: drop its board row, and optionally tidy the worktree
and archive the session. The helper does the board mutation; this skill confirms
each destructive step with Carl first.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → nothing to close; tell Carl this session isn't on the
  board and stop.
- `registered: true` → proceed.

## 1. Confirm with Carl

Show the row (status, merge target, worktree) and confirm he wants to close it.
Note the `target` from the guard output: **only standing-lane rows** (target
`staging` / `main`) are pruned here. An integration-**wave** row is retired by
the myclick-ci wave-close flow, not this skill — if this is a wave row, say so
and stop unless Carl explicitly wants the row marked merged.

## 2. Check every branch the workline owns

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) close-check \
  --branch "$(git rev-parse --abbrev-ref HEAD)"
```

**Only exit 0 means clear — proceed to the prune. Any other exit code means
HALT.** Do not treat "not 1" as "clear"; the two non-clear outcomes are not
interchangeable:

- **Exit 1 — blocked.** At least one member is unresolved. Show Carl the
  blocked members and ask for a disposition on each (table below).
- **Exit 2 (or anything else) — script error, not a verdict.** A mistyped
  `--branch`/`--label`, an unreadable board, or a git/network failure. This is
  not "probably fine" — show Carl the error verbatim and stop. Fix the
  underlying problem (re-run, check the branch name, check connectivity) and
  re-run `close-check` before doing anything else. Never prune on the strength
  of a non-zero exit you have not identified as exit 1.

| Disposition | What to run |
| --- | --- |
| it is finished and should land | he merges it (this skill never merges), then record it: `branch-set --spawn <branch> --status merged` |
| it is abandoned | `branch-set --spawn <branch> --status abandoned` |
| it was only ever a spike | `branch-set --spawn <branch> --role probe` |
| it is still live work | leave the row open; do not close the session |

**Always record `--status merged` once a branch is confirmed merged, even if
`close-check` already shows it clear.** GitHub commonly deletes the branch on
merge, and once a branch is gone from both origin and this machine, git can
never again prove it was merged — `--status merged` is the only thing that
lets a later `close-check`/`prune` still see it as resolved instead of
blocking forever (see step 3).

Retire nothing while anything is blocked. The row is the only record that
these branches belong to this workline, so pruning it strands them.

Re-run `close-check` after the dispositions; continue only on exit 0.

## 3. Drop the row

For a standing-lane workline whose branch is merged (or whose worktree will be
removed), prune it:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) prune
```

`prune` drops a standing-lane row once every member reads as merged, abandoned,
or a probe, or (with no unresolved member left) once its `worktree` path is
gone. "Merged" here is proven one of two ways: **live**, git can still see the
branch and its ancestry into `mergeTarget`; or **recorded**, the branch is
gone from both origin and this machine (the normal outcome of merge-then-
delete) AND its member carries `--status merged` from step 2. A branch that is
simply gone, with no such record, is **not** treated as merged — it reads
"unknown" and blocks, same as always. That is the one thing to get right here:
a gone-and-unrecorded branch is not proof of anything, only a gone-and-recorded
one is. By this point every member has already been merged or dispositioned in
step 2, so there is no "not yet merged, mark it some other way" case left to
handle here — that's exactly what the gate is for.

## 4. Offer to remove the worktree

Ask first. If yes, use the **ExitWorktree** tool to leave and remove this
session's worktree. (Removing the worktree path is itself a prune trigger on the
next `prune`.)

## 5. Offer to archive the session

Only after an explicit "yes" from Carl, archive the CCD session with the
**archive_session** tool. Never archive on your own initiative.

## Rules

- Confirm before every destructive step (prune, worktree removal, archive).
- **Check `close-check` before ever pruning.** A row with any blocked member is
  not ready to retire, whatever its head branch looks like.
- **This skill never merges.** "It's finished and should land" is Carl's call,
  made outside this flow — the gate only blocks a close until every member is
  accounted for; it never merges one itself.
- Never prune an integration-wave row here — that's the wave-close flow's job.
- Fail loud if `prune` errors; never claim a close that didn't happen.
