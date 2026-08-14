---
name: wb-session-continue
description: Waveboard session continue — pick up a handed-off wave in a fresh session, enter its worktree, read its handover doc into context, and resume. Use when Carl says "continue the handover", "pick up where we left off", "resume wave X", "wave board continue", or at the start of a fresh session meant to take over paused work.
argument-hint: "[optional branch or wave label to resume]"
---

# wb-session-continue

Resume a handed-off wave. Read the board, find the wave in `Handover`, enter its
worktree, load its handover doc, and continue. The helper reads the board and
the stored doc; this skill drives the pickup.

## What a wave is

A wave is one row on the wave board, and it is the whole context for one Claude
session; it targets an integration branch (`integ/<name>`) or a standing
`staging` / `main` lane, which is shipping mechanics rather than part of the
wave itself. Picking a wave up means taking on **everything** that is open on
it — its branch set, its stack, its pending tests. Everything that came up in
this wave still gets dealt with in this wave: for each open item, this session
finishes it, explicitly declares it out of scope with a reason, or drops it.
Nothing gets shunted to a future wave, and the close is meant to feel like
finishing.

## 1. Find the handed-off wave

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) read
```

Scan every integration branch and lane on the board for a wave with
`intoInteg == "Handover"`.

- If Carl passed a **branch or label** as an argument, use that wave directly.
- If **exactly one** wave is in `Handover`, auto-pick it.
- If **several**, use the **AskUserQuestion** tool to let Carl choose (show
  `<label>-<branch>` and the wave's notes for each).

## 2. Enter the worktree

**The continue session’s Cursor window must match the handed-off worktree** —
do not resume until the workspace root is that wave’s `worktree` (Workspace =
wave). Mid-session switches use the same rule: the **EnterWorktree** tool,
then rename the chat to `<worktree-folder> - <branch>`, before real work.

Read the chosen wave's `worktree` path (via `waveboard.py handover-get --branch
<branch>`, which returns `handover`, `rowStatus`, `worktree`, `label`).

Use the **EnterWorktree** tool with that path. If the path is **gone**, offer to
recreate the worktree from the branch:

```bash
git fetch origin <branch>
git worktree add <path> <branch>
```

— then enter it and rename the chat to `<worktree-folder> - <branch>`.

## 3. Registration guard (now that we're in the worktree)

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → unexpected for a handed-off branch; run
  **wb-session-start**'s registration flow, then continue.
- `registered: true` → proceed.

## 4. Show the branch set

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branches --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Render the `members[]` as a table, so this session inherits the wave's branch
set instead of rediscovering it — every branch this wave owns, its role, and
its live merge state:

| branch | role | state |
| --- | --- | --- |
| feat/head-branch | head | open |
| feat/lt-child | spawn | merged |

If the Step 3 `status` call reported `drift: true`, say so plainly before any
other work: it means this worktree is standing on an **unrecorded** branch
that descends from this wave. Offer `branch-add` (see **wb-session-stack**) to
add it to the wave's branch set before continuing.

## 5. Load the handover into context

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) handover-get --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Read the file at the printed `handover` path fully into context. That doc is the
brief for the rest of the work.

## 6. Flip the wave back to In progress

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" --status "In progress"
```

## 7. Resume

Surface the `<label>-<branch>` handle for Carl to paste as this session's name,
then pick up the work described in the handover doc.

## Rules

- **Workspace = wave.** This session’s window must be the handed-off wave’s
  `worktree` before loading the doc or flipping status. Extends Carl’s
  rename-after-checkout user rule to mid-session wave switches.
- Never start fresh work under an old handover — the doc is the source of what
  to do next.
- **You inherit the whole wave, leftovers included.** Its open stack items are
  this session's to finish, declare out of scope with a reason, or drop — not
  to pass on again.
- Fail loud if the worktree can't be entered or recreated, or the handover doc
  is missing.
