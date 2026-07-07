---
name: wb-session-handover
description: Waveboard session handover — compact this session into a handoff doc, store it against the workline on the wave board, and mark the row for pickup by a fresh session. Use when Carl says "hand this off", "wave board handover", "write a handoff", "pause this and continue later", or when a session is getting long and the work should move to a fresh context.
argument-hint: "[what the next session should focus on]"
---

# wb-session-handover

Package this session so another can pick it up: produce a handoff doc (via the
existing `handoff` skill), store it against this workline, and mark the row
`Handover`. The helper stores + updates the board; the `handoff` skill writes
the doc.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → run **wb-session-start**'s registration flow first, then
  continue the handover.
- `registered: true` → proceed.

## 1. Produce the handoff doc

Invoke the existing **`handoff`** skill, passing Carl's "what's next" note (the
skill argument) so the doc is tailored to what the next session will focus on.
The `handoff` skill writes the doc to an `mktemp` path — **capture that path**.

## 2. Store it against the workline

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) handover-store \
  --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --from "<the mktemp path from step 1>"
```

This copies the doc into local scratch
(`~/.claude/projects/-Users-chm-dev-myClick/handovers/<branch-slug>.md`), sets
the row status to `Handover`, and records the pointer. It prints the stored
destination.

## 3. Tell Carl how to continue

Say plainly:

> Handed off — open a NEW session and run **wb-session-continue**; this is
> workline `<label>` on `<branch>`.

Surface the `<label>-<branch>` handle so the continuing session can be named to
match.

## Rules

- Don't duplicate content the `handoff` skill already captured — it references
  PRs / plans / diffs by path.
- The stored handover is local scratch only; it never touches git. Only the row
  status + pointer land on the board (via the helper).
- Fail loud if the `handoff` skill produced no doc or `handover-store` errors.
