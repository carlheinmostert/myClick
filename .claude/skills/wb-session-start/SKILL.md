---
name: wb-session-start
description: Waveboard session start — create an isolated worktree, cut a new branch off the right base, move the session into that worktree, and register it as a workline on the wave board. Use when Carl says "start a session", "wave board start", "new workline", "set up a branch for this", or at the top of any substantive piece of work that should be tracked on the board.
argument-hint: "[one-line description of the work]"
---

# wb-session-start

Set a session up as a tracked **workline** on the wave board: a **new isolated
worktree**, a correctly-named **new branch** off the right base, and a
registered row. The helper (`scripts/waveboard.py`) does every board mutation;
this skill orchestrates.

> **Why the commands below run the helper via `git show origin/main:`.**
> `scripts/waveboard.py` lives on `main` only, but these skills run from any
> branch (staging/integ feature branches don't have the file in their tree).
> Invoking it as `python3 <(git show origin/main:scripts/waveboard.py) …` runs
> the one canonical copy from `main` regardless of the branch you're on — single
> source, no per-branch copy to drift. The leading `git fetch origin main -q`
> keeps it current. Every wb-\* skill uses this same idiom.

Plain-English framing for Carl: "Let's give this session its own worktree and
branch on the board — what kind of work, what to call it — then I'll cut a
fresh worktree, cut the branch, move us there, and register it."

## Hard rule — isolation

**Every new session gets a new worktree and a new branch.** Never reuse the
current worktree's existing branch for new work. Never `git switch` inside an
already-checked-out worktree to "start" a session. That cross-contaminates
unrelated dirty trees and mixes worklines.

- Starting a session ≠ continuing a session. Continuation is
  **wb-session-continue** (enter an existing handed-off worktree).
- If the chat happens to be sitting in some other worktree when Carl asks to
  start, treat that path as **context only** — do not cut the new branch there.

## Workspace = workline (hard rule)

**Before substantive work on a workline, the Cursor workspace root MUST be that
row’s `worktree`.** After creating the new tree (step 3), **move into it** with
the **EnterWorktree** tool and rename the chat to `<worktree-folder> -
<branch>` **before** registration or any real work (step 4 — do not skip).
Never leave the session window on the previous workline’s tree while working
the new one. Extends Carl’s rename-after-checkout user rule to mid-session
workline switches.

## Step 0 — registration guard (informational only)

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` on the *current* tree → note it, but it does **not**
  block starting a *new* isolated session elsewhere.
- `registered: true` on the *current* tree → that means this chat is sitting
  inside some other workline. **Do not stop.** Tell Carl plainly that the
  current tree belongs to `<label>-<branch>`, and that the new session will get
  its own worktree/branch so the two stay isolated. Then continue.
- `registered: false` → continue.

## 1. Pick the work type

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

Under that **same confirmation** (not a second prompt), once the branch is
pushed, open the wave on the board — otherwise step 5 registers against a wave
id that does not exist and dies:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) wave-create --id <name>
```

`<name>` is the wave id without the `integ/` prefix; the branch defaults to
`integ/<name>`. It is idempotent, so re-running it on an already-open wave is
safe. It fails loud if the branch was never pushed.

Never assume the base. If anything is ambiguous, ask.

## 2. Name the work

Take the one-line description (from the skill argument or by asking). Slugify it
to `<prefix>/<slug>` (lowercase, hyphens, no punctuation). Propose a sibling
worktree path under `/Users/chm/dev/` using the slug, e.g.
`/Users/chm/dev/myclick-<slug>` (or `myClick-<slug>` only if matching an
existing naming pattern Carl prefers).

**Show Carl before cutting** — a quick confirm, not a form:

- full branch name
- base
- new worktree path

## 3. Create the isolated worktree + branch (fail loud)

Run from any repo checkout that can see the remotes (the current tree is fine
as a *git* handle; the new work lands elsewhere):

```bash
git fetch origin <base>
git worktree add -b <prefix>/<slug> <new-worktree-path> origin/<base>
```

Preconditions — **HALT and ask** rather than papering over:

- If `<new-worktree-path>` already exists, stop and ask for another path.
- If `<prefix>/<slug>` already exists locally or on the remote, stop and ask
  for another name.
- Never `reset`, never stash, never touch the dirty state of the worktree the
  chat happened to be sitting in.
- Never create the new branch by switching inside an occupied worktree.

Fail loud on any git error — do not continue to registration with a
half-created worktree.

### Generate the Xcode project immediately (iOS worktrees)

A fresh worktree has **no `.xcodeproj`** — it is XcodeGen-generated and git-ignored.
Until it exists, SourceKit has no build context, so the editor reports phantom
errors for every file touched in that tree:

```
No such module 'UIKit'          ← UIKit is not missing
Cannot find type 'FaceRecord'   ← same-module type, needs a project to resolve
Cannot infer key path type      ← downstream of the above
```

These look exactly like real compile failures and have already been misread as
such, costing a round trip chasing a build break that did not exist. The tell is
a "missing" system framework: if `UIKit` or `XCTest` is reportedly absent, it is
the project that is missing, not the module.

So generate it as part of creating the worktree — seconds, once:

```bash
(cd <new-worktree-path>/ios && xcodegen generate)
```

Skip only for a worktree that will never hold iOS sources (a docs-only tree).

## 4. Move the session into the new worktree

Use the **EnterWorktree** tool with the new worktree path so this chat's
workspace root becomes the isolated tree. All later steps run there.

Then rename the chat to `<worktree-folder> - <prefix>/<slug>` (user rule).
`git worktree add -b` in step 3 already set the branch — no separate
branch-switch step is needed here, and `SetActiveBranch` is absent from
some harnesses.

## 5. Register the workline

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) register \
  --branch "<prefix>/<slug>" \
  --base "<base>" \
  --merge-target "<target-branch>" \
  --target "<wave-or-lane-id>" \
  --worktree "$PWD"
```

(`$PWD` must now be the new worktree.) `--target` is the wave id for an
integration wave, or `staging` / `main` for a lane. `--merge-target` is
normally the same as `--base` for lanes, or the wave's integration branch for
a wave. The helper is idempotent and prints the assigned label and the
`<label>-<branch>` handle.

Registration records `<prefix>/<slug>` as the row's **head** member — the
first entry in its branch set, not a separate thing from it. If the session
later cuts another branch off this one (a graduated stack item built on its
own branch, or a throwaway probe), that branch does **not** appear on the row
automatically — record it as it is cut:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branch-add \
  --branch "<prefix>/<slug>" --spawn "<the new branch>" --role spawn
```

See **wb-session-stack** for the full pattern (`--role probe` for a spike that
will never merge). An unrecorded spawn is invisible to merge and close.

## 6. Summarise

End with a table:

| Worktree | Branch | Base | Merge target | Wave / lane | Workline | Board commit |
| --- | --- | --- | --- | --- | --- | --- |

Then surface the **session handle** — `<label>-<branch>` — and tell Carl the
chat was renamed to `<worktree-folder> - <branch>` (and the handle, if he
still wants to paste it elsewhere).

## Rules

- **Always isolate.** New session ⇒ new worktree + new branch. Never reuse.
- **Workspace = workline.** **EnterWorktree** + rename **before** register
  or real work — never work the new line from the old window.
- **Never guess the base.** App code → staging; docs → main; bench → main;
  integration wave → the chosen `integ/*`.
- **Fail loud** on path/branch collisions or any git error — ask, never
  auto-recover.
- **Leave the previous worktree alone.** Do not clean, stash, commit, or
  switch it as part of starting the new session.
- The helper is the only thing that writes the board; never hand-edit the JSON.
