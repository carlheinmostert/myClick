---
name: wb-session-handover
description: Waveboard session handover — compact this session into a handoff doc, store it against this session's wave on the wave board, and mark the wave for pickup by a fresh session. Use when Carl says "hand this off", "wave board handover", "write a handoff", "pause this and continue later", or when a session is getting long and the work should move to a fresh context.
argument-hint: "[what the next session should focus on]"
---

# wb-session-handover

Package this session so another can pick it up: produce a handoff doc (via the
existing `handoff` skill), store it against this session's wave, and mark that
wave `Handover`. The helper stores + updates the board; the `handoff` skill
writes the doc.

**A handover moves the same wave to a fresh session — it never splits one.** The
next session inherits this wave whole: its branch set, its open stack, its
pending tests. Handing off is not a way to shed items, and nothing gets deferred
to a "next wave" on the way out; everything raised in this wave is still dealt
with in this wave, just by a session with more room left.

## Workspace = wave (hard rule)

**Before substantive work or `handover-store` on a wave, the Cursor
workspace root MUST be that wave’s `worktree`.** If you discover you’re in a
different worktree (e.g. spine O while device-feedback is on R), use the
**EnterWorktree** tool on the target worktree and rename the chat to
`<worktree-folder> - <branch>` first. Never hand off from the wrong window.

This extends Carl’s user rule (rename after feature-branch checkout) to
**mid-session wave switches** — same rename format, required before
handover or real work on the other wave.

## Step 0 — registration guard

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → run **wb-session-start**'s registration flow first, then
  continue the handover.
- `registered: true` → proceed.

## Step 0b — enter the wave’s worktree before handing off

Resolve the wave being handed off (branch from `$PWD` / Carl’s target). Read its
`worktree` via:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) handover-get --branch "$(git rev-parse --abbrev-ref HEAD)"
```

(or `status` / board read if `handover-get` is empty — use the wave’s
`worktree` field).

- If the wave’s `worktree` **equals** `$PWD` (same resolved path) → proceed.
- If it **differs** → **before** producing or storing the handover:
  1. Use the **EnterWorktree** tool with that `worktree`
  2. Rename the chat to `<worktree-folder> - <branch>`
  3. Re-run the Step 0 registration guard from the new root
- If you would call `handover-store` while `$PWD` ≠ the wave’s `worktree` →
  **FAIL LOUD**. Do not store. Tell Carl the session window is still on the
  wrong wave and switch first.

Never hand off wave R while the session window is still on wave O’s
worktree.

## 1. Produce the handoff doc

First, pull this wave's branch set so it can be folded into the doc:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branches \
  --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Invoke the existing **`handoff`** skill, passing Carl's "what's next" note (the
skill argument) so the doc is tailored to what the next session will focus on
— and include the `branches` output above (every member branch, its role, and
its live merge state) in the doc, so the next session **inherits the wave's
branch set rather than rediscovering it**. Carry the wave's **open stack items**
into the doc for the same reason: they are the next session's to finish or
dispose of, and a handover that quietly drops them is how items go missing.
The `handoff` skill writes the doc to an `mktemp` path — **capture that path**.

## 2. Store it against the wave

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) handover-store \
  --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --from "<the mktemp path from step 1>"
```

This copies the doc into local scratch
(`~/.claude/projects/-Users-chm-dev-myClick/handovers/<branch-slug>.md`), sets
the wave's status to `Handover`, and records the pointer. It prints the stored
destination.

## 3. Tell Carl how to continue

Say plainly:

> Handed off — open a NEW session and run **wb-session-continue**; this is
> wave `<label>` on `<branch>`.

Surface the `<label>-<branch>` handle so the continuing session can be named to
match.

## Rules

- **Workspace = wave.** Never `handover-store` (or handoff doc work) from a
  window whose root ≠ the wave’s `worktree`. Switch + rename first; fail loud
  otherwise.
- **A handover moves the wave, it never trims it.** Open stack items travel with
  it; they are not quietly written off on the way to a fresh session.
- Don't duplicate content the `handoff` skill already captured — it references
  PRs / plans / diffs by path.
- The stored handover is local scratch only; it never touches git. Only the
  wave's status + pointer land on the board (via the helper).
- Fail loud if the `handoff` skill produced no doc or `handover-store` errors.
