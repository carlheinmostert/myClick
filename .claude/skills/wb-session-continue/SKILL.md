---
name: wb-session-continue
description: Waveboard session continue — pick up a handed-off workline in a fresh session, enter its worktree, read its handover doc into context, and resume. Use when Carl says "continue the handover", "pick up where we left off", "resume workline X", "wave board continue", or at the start of a fresh session meant to take over paused work.
argument-hint: "[optional branch or workline label to resume]"
---

# wb-session-continue

Resume a handed-off workline. Read the board, find the `Handover` row, enter its
worktree, load its handover doc, and continue. The helper reads the board and
the stored doc; this skill drives the pickup.

## 1. Find the handed-off workline

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) read
```

Scan every wave/lane's rows for `intoInteg == "Handover"`.

- If Carl passed a **branch or label** as an argument, use that row directly.
- If **exactly one** row is in `Handover`, auto-pick it.
- If **several**, use the **AskUserQuestion** tool to let Carl choose (show
  `<label>-<branch>` and the row's notes for each).

## 2. Enter the worktree

**The continue session’s Cursor window must match the handed-off worktree** —
do not resume until the workspace root is that row’s `worktree` (Workspace =
workline). Mid-session switches use the same rule: the **EnterWorktree** tool,
then rename the chat to `<worktree-folder> - <branch>`, before real work.

Read the chosen row's `worktree` path (via `waveboard.py handover-get --branch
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

Render the `members[]` as a table, so this session inherits the branch set
instead of rediscovering it — every branch this workline owns, its role, and
its live merge state:

| branch | role | state |
| --- | --- | --- |
| feat/head-branch | head | open |
| feat/lt-child | spawn | merged |

If the Step 3 `status` call reported `drift: true`, say so plainly before any
other work: it means this worktree is standing on an **unrecorded** branch
that descends from this row. Offer `branch-add` (see **wb-session-stack**) to
record it before continuing.

## 5. Load the handover into context

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) handover-get --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Read the file at the printed `handover` path fully into context. That doc is the
brief for the rest of the work.

## 6. Flip the row back to In progress

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" --status "In progress"
```

## 7. Resume

Surface the `<label>-<branch>` handle for Carl to paste as this session's name,
then pick up the work described in the handover doc.

## Rules

- **Workspace = workline.** This session’s window must be the handed-off row’s
  `worktree` before loading the doc or flipping status. Extends Carl’s
  rename-after-checkout user rule to mid-session workline switches.
- Never start fresh work under an old handover — the doc is the source of what
  to do next.
- Fail loud if the worktree can't be entered or recreated, or the handover doc
  is missing.
