---
name: wb-worktree-sweep
description: Wave Board worktree sweep — enumerate EVERY git worktree (session, agent, throwaway wb-write-* scratch, and sibling myclick-* dirs), classify each as keep or a merged/orphan/stale removal candidate, show the table, and remove only what Carl approves — then reconcile the board with prune. Use when Carl says "clean up worktrees", "worktree cleanup", "sweep worktrees", "prune the worktrees", "too many worktrees", "kill dead/orphan worktrees", or notices worktree bloat.
argument-hint: "[optional: 'merged only' | --stale-days N]"
---

# wb-worktree-sweep

The janitor for the ~90 git worktrees this repo accumulates. Where
`wb-session-close` retires the one wave it is run from, this sweeps ALL
worktrees at once. The brain is `waveboard.py sweep` — read-only, read from
origin/main; this skill renders its verdict, takes Carl's confirmation, and does
the removal. It NEVER deletes without an explicit pick from Carl.

## What it touches — and what it never does

- Sweeps `.claude/worktrees/*`, the nested throwaway `wb-write-*` board-write
  scratch dirs, AND the sibling `/Users/chm/dev/myclick-*` working dirs.
- Fails toward KEEP. A worktree is only ever OFFERED when it is clearly dead:
  **merged** (branch reachable from staging/main, including squash-merged PRs
  via `gh`), **orphan** (throwaway `wb-write-*` scratch, or a git worktree whose
  directory is gone), or **stale** (fully pushed, untouched > 14 days, and not a
  live wave on the board).
- Never a candidate: the primary checkout, `main`/`staging`/prod, THIS session's
  worktree, a locked worktree, anything with uncommitted real work, anything
  holding commits that exist on no remote, or the worktree of a not-yet-merged
  wave registered on the board. (Auto-stamped build files — `BuildInfo.swift`,
  `BuildNumber.xcconfig`, `PendingChanges.swift` — do not count as real dirt.)

A worktree whose branch is an **unmerged member** of a live wave's branch set is
always a keep, and the table must say so. Removing it strands the branch: the
worktree path is a prune trigger, and pruning the wave deletes the only record
that the branch belonged to it.

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "<path>" --branch "<branch>"
```

`registered: true` — or `drift: true`, which means it is an unrecorded spawn —
is a keep. Offer `branch-add` for the drift case rather than removal.

## 1. Run the sweep (read-only, removes nothing)

From the session worktree:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) \
  sweep --self "$PWD"
```

Optional: append `--stale-days N` to move the 14-day stale cutoff. It fetches,
classifies every worktree, and prints JSON: `counts`, `candidateSizeH`,
`ghAvailable`, `candidates[]` (path, rel, branch, class, reason, ageDays, sizeH,
hasBoardRow, mergedPr), and a light `kept[]`.

If `ghAvailable` is false, say so plainly: squash-merged branches whose remote
was already deleted may be under-counted this run (they still surface later as
stale). Don't hide the gap.

## 2. Show Carl the table

Render `candidates[]` most-valuable-first (merged/orphan before stale, larger
first), numbered:

```
#  worktree                             branch                    class   age   size  why
1  .claude/worktrees/polish-integ-…     claude/polish-integ-…     merged  21d   47M   merged into main
2  ../myclick-help-projection-proof     chore/help-projection-…   merged  12d   42M   PR #691 merged
3  …/scratchpad/lp-envelope-wt          (detached)                orphan   -    0K    worktree dir gone
```

Lead with a one-line summary: "N candidates, X total to reclaim. K kept (live /
dirty / recent / on the board)." Offer to print the `kept[]` set with its
reasons if he wants to audit what was spared.

## 3. Wait for an explicit pick

NEVER auto-remove. Ask:

> "Remove all N? A subset (e.g. `1-5,8`)? `merged only` / `orphan only`? Or skip?"

Carl may want to inspect one first — surface `git -C "<path>" log --oneline -5`
and `git -C "<path>" status` on demand. Only paths in THIS sweep's `candidates[]`
are removable; never accept an arbitrary path.

## 4. Remove the approved set

For each approved candidate, run from the session worktree (never from inside the
worktree being removed):

```bash
git worktree remove --force "<path>"   # --force is safe: the sweep already excluded real dirt
git branch -D "<branch>"               # only if it has a local branch; tolerate "branch not found"
```

- Orphan whose directory is already gone: if `remove` errors, collect it and run
  `git worktree prune` once at the end to clear the dead registration.
- Any removal that fails (locked, in use elsewhere) → surface the error inline
  and skip it; never abort the whole run over one item.

## 5. Reconcile the board

Removing a worktree orphans any standing-lane wave that pointed at it. Drop those:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) prune
```

## 6. Report

End with: worktrees removed, disk reclaimed (sum the removed `sizeH`), remaining
worktree count (`git worktree list | wc -l`), and any per-item failures with
their error text.

## Safety rules

- Describe, then let Carl pick. Nothing is removed without his explicit list.
- The removable set is ONLY this run's `candidates[]`. If the tree changed since,
  re-run the sweep — don't act on a stale list.
- `git worktree remove`, never `rm -rf` — keep git's metadata consistent. Never
  delete the parent `.claude/worktrees/` dir itself.
- A merged + clean worktree can belong to a PAUSED session. Carl's confirmation
  is the gate; if unsure whether a session is mid-work, ask before removing it.
- Don't `git gc` / `git prune` afterwards — offer it as a separate follow-up.
- Local-only chore: no WhatsApp / iMessage, and no board mutation beyond the
  final `prune`.

## Encodes

- The wave-board worktree model (`waveboard.py`, the `wb-session-*` family),
  extended with the bulk sweep the family lacked (sibling to `wb-session-close`).
- homefit-cleanup-worktrees' classify → show → confirm → remove discipline,
  made board-aware: live waves are protected, and the board reconciles via
  `prune`.
- The build-stamp reality: `BuildInfo.swift`, `BuildNumber.xcconfig`, and
  `PendingChanges.swift` are auto-generated, so a worktree dirty only in those is
  treated as clean.
