---
name: wb-session-close
description: Waveboard session close — retire this session's wave from the board once its branch is merged or abandoned, optionally remove the worktree and archive the session. Use when Carl says "close this session", "close the wave", "wrap up the wave", "this is done", "clean up the board", or after a branch has merged and the session's work is finished.
argument-hint: "[optional note on the outcome]"
---

# wb-session-close

Retire a finished wave: drop it from the board, and optionally tidy the worktree
and archive the session. The helper does the board mutation; this skill confirms
each destructive step with Carl first.

## What a wave is — and why closing one matters

A wave is one row on the wave board, and it is the whole context for one Claude
session; it targets an integration branch (`integ/<name>`) or a standing
`staging` / `main` lane, which is shipping mechanics rather than part of the
wave itself. **Everything that came up in this wave gets dealt with in this
wave.** Closing is where that is collected on: every open branch and every open
stack item is finished, explicitly declared out of scope with a reason, or
dropped — quietly moving something to a future wave is not one of the options.
That is what makes a close feel like finishing rather than like shuffling a
backlog.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → nothing to close; tell Carl this session isn't on the
  board and stop.
- `registered: true` → proceed.

## 1. Confirm with Carl

Show the wave (status, merge target, worktree) and confirm he wants to close it.
Note the `target` from the guard output: **only waves on a standing lane**
(target `staging` / `main`) are pruned here. A wave targeting an integration
branch is retired when that whole integration branch is closed out by the
myclick-ci flow, not by this skill — if this is one of those, say so and stop
unless Carl explicitly wants the wave marked merged.

## 2. Check every branch this wave owns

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
| it is abandoned — out of scope, and here's why | `branch-set --spawn <branch> --status abandoned` |
| it was only ever a spike | `branch-set --spawn <branch> --role probe` |
| it is still live work | leave the wave open; do not close the session |

There is deliberately no "carry it to the next wave" row in that table. A branch
either lands, is abandoned with a reason, was only ever a probe, or the wave
isn't finished yet.

**Always record `--status merged` once a branch is confirmed merged, even if
`close-check` already shows it clear.** GitHub commonly deletes the branch on
merge, and once a branch is gone from both origin and this machine, git can
never again prove it was merged — `--status merged` is the only thing that
lets a later `close-check`/`prune` still see it as resolved instead of
blocking forever (see step 4).

Retire nothing while anything is blocked. The wave is the only record that
these branches belong together, so pruning it strands them.

Re-run `close-check` after the dispositions; continue only on exit 0.

## 3. Disposition every open item on the wave's stack

Branches are only half of what the wave is holding. Pull its stack and account
for everything still open on it — `stacked` and `graduated` items:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-list --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Show them to Carl as the standard table (see **wb-session-stack**) and take a
disposition on **each one**. There are exactly three answers:

| Disposition | What it means | What to run |
| --- | --- | --- |
| **finish it** | it gets built and verified before the wave closes — the close waits | leave it open, do the work, then `stack-set --id <id> --state verified` once its board test passes |
| **out of scope, with a reason** | a deliberate decision that this wave is not the place for it, said out loud and written down | `stack-set --id <id> --state dropped` and put the reason in the note Carl gives you |
| **drop it** | it turned out not to matter, or a later item superseded it | `stack-set --id <id> --state dropped` |

The last two land in the same `dropped` state — the helper has no separate
"out of scope" state — and that is fine, because what distinguishes them is the
**reason**, and the reason is the part that must exist. An out-of-scope call
with no reason recorded is just a silent carry-forward wearing a different hat.

**"Move it to the next wave" is not on that list, and never is.** Everything
that came up in this wave is dealt with in this wave; an item may not be carried
forward silently, and there is no "leftovers" pile for the next session to
inherit. If Carl genuinely wants a thing kept alive as work in its own right,
that is him asking for a *new wave started deliberately* — not a leftover, and
not something this close does on its own.

The same applies to anything a `built` item is still waiting on: `built` means
ready for testing, not finished. Either get Carl's verdict now and move it to
`verified`, or take one of the two dispositions above. Do not close a wave with
untested `built` items sitting silently in it — say plainly what is untested and
let him decide.

Refresh the board's summary count so the closed wave's last recorded state is
honest:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --stack-count <total> --stack-building <still graduated>
```

## 4. Drop the wave from the board

For a standing-lane wave whose branch is merged (or whose worktree will be
removed), prune it:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) prune
```

`prune` drops a standing-lane wave once every branch reads as merged, abandoned,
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

## 5. Offer to remove the worktree

Ask first. If yes, use the **ExitWorktree** tool to leave and remove this
session's worktree. (Removing the worktree path is itself a prune trigger on the
next `prune`.)

## 6. Offer to archive the session

Only after an explicit "yes" from Carl, archive the CCD session with the
**archive_session** tool. Never archive on your own initiative.

## Rules

- Confirm before every destructive step (prune, worktree removal, archive).
- **Check `close-check` before ever pruning.** A wave with any blocked branch is
  not ready to retire, whatever its head branch looks like.
- **Everything raised in this wave is dealt with in this wave.** Every open
  branch and every open stack item is finished, declared out of scope with a
  reason, or dropped. **Never carry an item forward to a future wave** — not in
  a note, not in a handover, not silently.
- **This skill never merges.** "It's finished and should land" is Carl's call,
  made outside this flow — the gate only blocks a close until every branch is
  accounted for; it never merges one itself.
- Never prune a wave that targets an integration branch here — that's the
  integration branch's own close-out flow (**myclick-ci**).
- Fail loud if `prune` errors; never claim a close that didn't happen.
