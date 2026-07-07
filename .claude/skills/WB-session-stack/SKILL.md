---
name: WB-session-stack
description: Waveboard session stack — hold a running list of this session's ideas and to-dos without executing them, and reflect the full stack back as a table after every change. Use when Carl says "stack this", "add to the stack", "park it on the stack", "show the stack", "graduate that", "wave board stack", or wants to collect items in stack mode without building anything yet.
argument-hint: "[what to stack, or 'show' / 'go <id>']"
---

# WB-session-stack

Keep this session's running **stack** — a held list of ideas and to-dos that are
captured but **not executed**. The helper stores the stack locally (no git
write); this skill keeps the feel conversational.

This mirrors Carl's stack-mode discipline: stacking **never executes, builds,
merges, or deploys**. "Looks good" / status acknowledgements are **not** a go.
Only an explicit "go" graduates an item into real work.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → run **WB-session-start**'s registration flow first
  (the stack needs a workline label), then continue.
- `registered: true` → proceed.

## Add an item

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-add --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --text "<the item>" --type "<idea|task|bug|question|…>"
```

The helper assigns the id `<label><n>` (e.g. `K4`) from the workline label.

## Set an item's state

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-set --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --id "<id>" --state "<stacked|graduated|done|dropped>"
```

## List

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-list --branch "$(git rev-parse --abbrev-ref HEAD)"
```

## Reflect the FULL stack after every change

After **any** add / set / graduate, reflect the whole stack back as a markdown
table — this is the load-bearing habit:

| id | item | type | state |
| --- | --- | --- | --- |
| K1 | wire up the cold-start cache | task | stacked |
| K2 | ask Carl about the 24h TTL | question | stacked |

## Graduating (the only path to execution)

On an explicit **"go"** from Carl (a specific id, or "go on all of these"):

1. `stack-set … --state graduated` for each item.
2. Hand the graduated item(s) to the rest of the family / normal build flow —
   this skill itself never builds.
3. Reflect the updated full stack again.

At a meaningful checkpoint (a handover, a close, or on demand) refresh the
board's summary count so the row reflects reality:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --stack-count <total> --stack-building <graduated>
```

Do this at checkpoints only — **not** on every stack edit (stack edits don't
touch the board).

## Rules

- **Stacking never executes.** No builds, no merges, no deploys until an
  explicit "go". Feedback is not a go.
- Always reflect the full stack as a table after a change.
- The stack is local scratch — it never commits to main.
