---
name: wb-session-start
description: Waveboard session start — pick a worktree, choose the work type, cut a correctly-named branch off the right base, and register the session as a workline on the wave board. Use when Carl says "start a session", "wave board start", "new workline", "set up a branch for this", or at the top of any substantive piece of work that should be tracked on the board.
argument-hint: "[one-line description of the work]"
---

# wb-session-start

Set a session up as a tracked **workline** on the wave board: the right
worktree, a correctly-named branch off the right base, and a registered row.
The helper (`scripts/waveboard.py`) does every board mutation; this skill
orchestrates.

> **Why the commands below run the helper via `git show origin/main:`.**
> `scripts/waveboard.py` lives on `main` only, but these skills run from any
> branch (staging/integ feature branches don't have the file in their tree).
> Invoking it as `python3 <(git show origin/main:scripts/waveboard.py) …` runs
> the one canonical copy from `main` regardless of the branch you're on — single
> source, no per-branch copy to drift. The leading `git fetch origin main -q`
> keeps it current. Every wb-\* skill uses this same idiom.

Plain-English framing for Carl: "Let's give this session a home on the board —
which worktree, what kind of work, what to call it — then I'll cut the branch
and register it."

## Step 0 — registration guard (every wb-\* skill runs this)

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP.** The current branch was forked off the wrong
  base. Tell Carl plainly and do not proceed.
- `registered: true` → this session already has a workline; there is nothing to
  start. Show the row and surface its `<label>-<branch>` handle; stop.
- `registered: false` → continue with the flow below.

## 1. Pick the worktree

Use the **AskUserQuestion** tool. Offer, in order:

1. The **current worktree** (`$PWD`) — first and pre-selected.
2. Up to **3 most-recently-active** session worktrees, by last commit date.
   Exclude `agent-*` worktrees and anything stale.
3. **Other** — let Carl paste a path.

Discover candidates:

```bash
git worktree list --porcelain
```

For each non-`agent-*` worktree, read its last-commit time
(`git -C <path> log -1 --format=%ct`) and rank freshest first.

If Carl picks a worktree other than the current one, move the session with the
**EnterWorktree** tool (pass the chosen path). All later steps run there.

## 2. Pick the work type

Use **AskUserQuestion**. The choice fixes the base branch and the branch prefix:

| Work type | Base | Prefix | Target lane/wave |
| --- | --- | --- | --- |
| **App code** | `staging` | `feat/` | staging lane |
| **Integration wave** | chosen `integ/*` | `feat/` | that wave |
| **Document** | `main` | `docs/` | main lane |
| **Bench** | `main` | `chore/` | main lane |

For **Integration wave**, ask a **second AskUserQuestion**: list recent `integ/*`
branches (freshest first, freshest pre-selected) plus **Other**.

```bash
git branch -r --sort=-committerdate --list 'origin/integ/*' | head -n 6
```

If Carl types a name that does not exist, offer to **create it off `staging`**
(`git fetch origin staging` then `git switch -c integ/<name> origin/staging`,
push it) — only after he confirms.

Never assume the base. If anything is ambiguous, ask.

## 3. Name the work

Take the one-line description (from the skill argument or by asking). Slugify it
to `<prefix>/<slug>` (lowercase, hyphens, no punctuation). **Show the full
branch name and base to Carl before cutting** — a quick confirm, not a form.

## 4. Cut the branch (fail loud)

Preconditions — **HALT and ask** rather than papering over:

- If the working tree is **dirty**, stop and ask. Never `reset`, never stash
  silently, never auto-carry changes.
- If the current throwaway branch already **has commits** that aren't on the
  base, stop and ask — those commits would be orphaned.

Then:

```bash
git fetch origin <base>
git switch -c <prefix>/<slug> origin/<base>
```

If the session was on a throwaway `claude/*` branch, delete it after switching
(only once it is safely unreferenced).

Fail loud on any git error — do not continue to registration with a
half-created branch.

## 5. Register the workline

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) register \
  --branch "<prefix>/<slug>" \
  --base "<base>" \
  --merge-target "<target-branch>" \
  --target "<wave-or-lane-id>" \
  --worktree "$PWD"
```

`--target` is the wave id for an integration wave, or `staging` / `main` for a
lane. `--merge-target` is normally the same as `--base` for lanes, or the wave's
integration branch for a wave. The helper is idempotent and prints the assigned
label and the `<label>-<branch>` handle.

## 6. Summarise

End with a table:

| Worktree | Branch | Base | Merge target | Wave / lane | Workline | Board commit |
| --- | --- | --- | --- | --- | --- | --- |

Then surface the **session handle** — `<label>-<branch>` — and tell Carl to
paste it as the session name. Say plainly that we can't rename the session
programmatically, so this is a manual paste.

## Rules

- **Never guess the base.** App code → staging; docs → main; bench → main;
  integration wave → the chosen `integ/*`.
- **Fail loud** on a dirty tree, orphan commits, or any git error — ask, never
  auto-recover.
- The helper is the only thing that writes the board; never hand-edit the JSON.
