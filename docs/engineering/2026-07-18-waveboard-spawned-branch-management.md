# Wave board — spawned-branch management

> **For the implementer:** this changes the wave board's data model, its helper
> (`scripts/waveboard.py`), its viewer generator (`scripts/build-wave-board.py`),
> and the `wb-session-*` skills that drive them. The board JSON is committed to
> `main` and the helper is its only sanctioned writer — every change here goes
> through the helper, never a hand-edit. The schema change is **additive**: an
> existing row without the new field must keep working unchanged, because 39 live
> rows and a generated viewer read the old shape today.

**Goal:** make a workline's *spawned* branches — the extra branches cut when a
stacked item graduates to its own build — first-class members of that workline,
so they are visible on the board, addressable by the helper, and impossible to
lose when the session merges or closes.

**Architecture:** one row keeps one **head** branch (`featureBranch`, unchanged)
and gains a `branches[]` list holding the head plus every spawned child, each
with its own merge target, role and status. Row lookup matches **any** member
branch, not just the head. Close becomes a fail-closed gate that refuses to
retire a row while any member is neither merged nor dispositioned. A `reconcile`
command adopts the branches that already exist on disk unowned.

**Tech stack:** Python 3 (`scripts/waveboard.py`, `scripts/build-wave-board.py`),
JSON (`docs/engineering/integration-wave-board.json`), generated HTML viewer,
Markdown skill definitions (`wb-session-*`).

## Global constraints

- **The helper is the only writer.** Never hand-edit
  `integration-wave-board.json`. The helper regenerates the embedded viewer and
  pushes; hand-edits drift and get lost.
- **Additive schema only.** A row with no `branches[]` reads as a single
  implicit head member. No migration pass rewrites the 39 live rows; entries
  materialise lazily on first write to a row.
- **Nothing merges on a close instruction.** The close gate *blocks*; it never
  merges. Merging stays behind an explicit go, per the standing rule that a
  status acknowledgement is not authorisation.
- **Fail loud.** A drifted row, an unknown branch, or a failed adoption surfaces
  as an error, never a silent no-op. This is the failure mode the whole change
  exists to remove.
- **Board writes are serial.** Concurrent `update-row` clobbers silently and
  exits 0. Any batch adoption in `reconcile` applies as a single mutation, not a
  loop of writes.

## Table of contents

1. [Context — what breaks today](#1-context--what-breaks-today)
2. [The shape](#2-the-shape)
3. [Row lookup matches any member](#3-row-lookup-matches-any-member)
4. [Helper commands](#4-helper-commands)
5. [Skill changes](#5-skill-changes)
6. [Reconcile — adopting what already exists](#6-reconcile--adopting-what-already-exists)
7. [The viewer](#7-the-viewer)
8. [Risks and landmines](#8-risks-and-landmines)
9. [Verification](#9-verification)
10. [Out of scope](#10-out-of-scope)
11. [Relates to](#11-relates-to)

## 1. Context — what breaks today

A wave board row holds exactly one branch, in `featureBranch`. A workline that
cuts a second branch has nowhere to record it.

That happens routinely. When a stack item graduates and gets built, the build is
often cut on its own branch off the workline's branch. This is confirmed
parentage, not a naming coincidence — measured on 2026-07-18:

- `feat/lt-live-photo-timer` descends from `feat/live-photo-output` (row U)
- `feat/lt-attention-rollup-sync` descends from `feat/light-table-attention-badge`
  (row T)
- `af/af70-build` descends from `feat/gdpr-popi-wave-1` (row AJ)

Three failures follow.

**Spawned branches are invisible.** Eleven `feat/lt-*` branches exist; ten are
unmerged and none are on the board. Nine `af/*` branches (workline AF) merged to
integ without the board ever knowing. Four `feat/gdpr-popi-wave-1-81x` branches
likewise.

**The row silently points at a branch its worktree has left.** Row T records
`feat/light-table-attention-badge` while its worktree sits on
`feat/lt-attention-rollup-sync`. Row U records `feat/live-photo-output` while its
worktree sits on `feat/lt-live-photo-layout`. Merge and close both act on the
stale name.

**Close and prune only ever check the head.** `_prune_lane_rows` tests
`row["featureBranch"]` against `mergeTarget`. Children are never checked, never
merged, never mentioned. The row retires and takes the only pointer to them with
it.

There is also an unspoken half-convention worth resolving: some children *were*
given their own top-level rows (`feat/lt-roster-auto-rerender` is row AA,
`feat/lt-show-anyway-scrub` is AC, `feat/lt-embedded-video-loupe` is AD) while
their siblings got nothing. This spec replaces that inconsistency with one rule.

## 2. The shape

`featureBranch` stays exactly as it is — the head branch, still the row's
identity for every existing reader. The row gains `branches[]`:

```json
{
  "label": "U",
  "featureBranch": "feat/live-photo-output",
  "branches": [
    { "branch": "feat/live-photo-output",
      "role": "head",  "mergeTarget": "integ/light-table-wave-july",
      "status": "open" },
    { "branch": "feat/lt-live-photo-layout",
      "role": "spawn", "mergeTarget": "feat/live-photo-output",
      "status": "open", "stackId": "U7" },
    { "branch": "feat/lt-live-photo-fix",
      "role": "probe", "mergeTarget": null,
      "status": "abandoned" }
  ]
}
```

**Roles.** Exactly one `head` per row — the workline's main branch, the one
`featureBranch` names. A `spawn` is a child meant to land. A `probe` is a spike,
bench run or debug branch that never merges and never blocks a close; making
this an explicit role is what stops the gate becoming noise Carl learns to route
around.

**Status.** `open`, `merged`, or `abandoned`. Merged state is *derived from git*
wherever git can answer it (`is_ancestor(branch, mergeTarget)`); the stored value
records intent git cannot know — that a branch was deliberately abandoned. A
stored `merged` is never trusted over git.

**Merge target, per branch.** A spawn defaults to its parent's branch; the head
defaults to the wave's `integrationBranch`. Both are overridable, because both
patterns are already in the history: the `af/*` family merged straight to integ,
while workline V merged into `feat/general2`.

**`stackId`** optionally links a branch back to the stack item that spawned it.
The stack and the branch list are otherwise unrelated — the stack is local
scratch that never commits, the board is committed to `main` — and this is the
only thread between them.

**Lazy materialisation.** A row with no `branches[]` is read as a single
implicit head member synthesised from `featureBranch` + `mergeTarget`. The list
is written only when a row first gains a real member. Nothing rewrites the 39
live rows.

## 3. Row lookup matches any member

This is the single highest-leverage change. `find_row` currently matches on
`featureBranch` alone:

```python
if branch is not None and row.get("featureBranch") == branch:
```

It must match any member branch. Today, the moment a session moves onto a
spawned branch, every
`update-row --branch "$(git rev-parse --abbrev-ref HEAD)"` fails with
`no row found for '<branch>' — register it first`. That error is exactly how
rows T and U came to point at branches their worktrees had left: the update had
nowhere to land, so the row simply stopped tracking reality.

The same change makes the registration guard useful. `status` gains:

- `member` — which member branch you are standing on, and its role
- `drift` — true when `HEAD` is an **unrecorded branch that descends from a
  member** of some row. That is the alarm that does not exist today: it catches
  a spawn the moment you are standing on it, before the close gate has to.

## 4. Helper commands

| Command | Job |
| --- | --- |
| `branch-add` | Record a spawn against a row. Idempotent. `--branch <any member>` to address the row, `--spawn <new>`, `--role spawn\|probe`, `--merge-target`, `--stack-id`. |
| `branch-set` | Change a member's `role` or `status` — how a branch is marked abandoned or reclassified as a probe. |
| `branches` | List a row's members with **live** merge state read from git, not from the stored status. |
| `close-check` | The gate. Prints every member that is neither merged nor dispositioned. Exits non-zero if any remain. |
| `reconcile` | Map unowned branches to their parent row and propose adoption (§6). |

`prune` changes meaning: a row retires only when **every** member is merged or
abandoned. Its current head-only test becomes an all-members test. A row with an
open spawn is never pruned, even if its head merged cleanly — which is precisely
the case that loses work today.

`register` needs no change. It is tempting to have it write the head member
eagerly, but that contradicts lazy materialisation above: `row_members`
synthesises the head on read, so storing it at registration would rewrite every
new row to hold a derivable value. The head materialises for real on the first
`branch-add`, which is the first moment the row holds something that cannot be
derived.

## 5. Skill changes

**wb-session-stack** — the origin of the problem, so the origin of the fix. When
a graduated item is built on its own branch, record it:

```bash
python3 <(…waveboard.py) branch-add --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --spawn "<new-branch>" --role spawn --stack-id "<item id>"
```

The six-column stack table keeps its shape. It is a load-bearing habit and
widening it to carry a branch column would cost more than it returns; branch
membership surfaces in `branches`, in the close gate, and on the viewer.

**wb-session-close** — runs `close-check` before anything else. Any member that
is neither merged nor dispositioned means **HALT**: print the members, retire
nothing, and ask for a disposition per branch (merge it, abandon it, or leave the
row open). It never merges on its own. Re-run close once the list is clear.

**wb-session-start** — registration writes the head member.

**wb-session-handover** — the stored handoff carries the member list, so a fresh
session inherits the children instead of rediscovering them.

**wb-session-continue** — reports the member list on pickup, and runs the same
drift check.

**wb-session-update** — no change needed; it inherits the fix from §3.

**myclick-ci** — the wave-close flow that retires rows respects the same
all-members gate rather than its own head-only check.

**wb-worktree-sweep** — must not offer to remove a worktree whose branch is an
unmerged member of a live row. Its classifier already fails toward keep; this
adds membership as an explicit keep reason so the table says *why*.

**Move the skills into the repo.** `wb-session-*` currently live in
`~/.claude/skills/` as plain directories, outside version control. Move them to
`myClick/.claude/skills/` and symlink `~/.claude/skills/wb-session-*` at them,
matching how the homefit skills are symlinked out of their own repo. Do this
*first*, so every skill edit in this spec lands with history behind it rather
than being reconstructed later from one Mac's filesystem.

## 6. Reconcile — adopting what already exists

Twenty-plus branches are already unowned. `reconcile` maps them to their parent
row and proposes adoption; nothing is adopted without confirmation.

**Parentage cannot be `is-ancestor` alone.** Every branch cut off an integration
branch has dozens of "ancestors", so a naive ancestor test claims almost every
row as a parent. The discriminator is whether the child shares commits with a
candidate parent **beyond** their common integration point:

```
merge_base(parent, child) != merge_base(integrationBranch, child)
```

When those two are equal, the child and the candidate merely share the
integration branch and are unrelated. When they differ, the child genuinely
descends from that parent's work. Where several candidates survive, the one with
the *newest* merge-base wins — the closest parent, not the most distant ancestor.

This test, run against the live repo, correctly identified the Live Photo,
attention-badge and GDPR children, and correctly left the
`chore/help-review-*-preview` branches unowned.

Worktree nesting and name prefixes (`af/*` under workline AF) are used only as a
**tiebreak and as a display hint**, never as the primary signal — a branch whose
name suggests a parent it does not descend from must not be adopted on the
strength of its name.

Output is a table: branch, proposed parent row, live merge state, and proposed
role. Adoption applies as a **single** board mutation, not a write per branch.

## 7. The viewer

`scripts/build-wave-board.py` regenerates
`docs/engineering/wave-board-viewer.html` from the JSON on every helper write. It
must render members under their row — otherwise the board still *looks*
single-branch and the whole change is invisible where it is actually read.

Minimum: each row shows its members indented beneath it with role and live merge
state; a row with an unmerged spawn is visibly distinct from a clean row. This
follows the house monochrome rule for app UI, with status colour limited to the
two sanctioned exceptions (green verified, red delete).

## 8. Risks and landmines

- **The skills are duplicated, and the copies have drifted.** `wb-session-*`
  exist twice: in the repo at `.claude/skills/` (on `main`) *and* at
  `~/.claude/skills/` as plain directories. Measured 2026-07-18, three of the six
  differ — `start` (144 vs 172 lines), `handover` (60 vs 99), `continue`
  (77 vs 86) — with the **user copies ahead** in every case, carrying the
  "Workspace = workline" and worktree-isolation rules the repo copies never
  received. `myclick-ci` is duplicated too, currently in sync. Until this is
  collapsed to one copy, an edit lands on whichever copy the agent opened and the
  drift widens. Reconciling it is the first task in §5, deliberately ahead of
  every skill edit here.

  One divergence needs a decision rather than a copy: the newer `continue` uses
  `move_agent_to_root` (cursor-app-control MCP) where the repo copy uses
  `EnterWorktree`. The latter is portable; the former is Cursor-specific and
  absent from some harnesses. Taking the user copy wholesale would adopt a tool
  some sessions cannot call.
- **Concurrent board writes clobber silently and exit 0.** Reconcile's adoption
  must be one mutation. Verify against `origin/main` after any batch.
- **A close gate that fires too often gets routed around.** This is why `probe`
  is a first-class role: throwaway branches must be dispositionable in one word,
  or the gate becomes noise.
- **Derived merge state can disagree with stored status.** Git always wins for
  `merged`; the stored value is authoritative only for `abandoned`.
- **`git branch --merged` answers about the local ref.** All merge tests use
  `origin/<branch>` against `origin/<target>` after an explicit fetch, matching
  what `_prune_lane_rows` already does.

## 9. Verification

1. **Additive schema** — read the live board before and after a `branch-add`;
   every row untouched by the write is byte-identical, and the viewer regenerates
   without error.
2. **Lookup by member** — from a worktree standing on a spawned branch,
   `update-row --branch "$(git rev-parse --abbrev-ref HEAD)"` finds the row.
   Today this fails; that failure is the regression test.
3. **Drift alarm** — check out an unrecorded branch cut off a member and confirm
   `status` reports `drift: true`.
4. **Close gate** — a row with one open spawn refuses to prune and names the
   spawn. Mark the spawn abandoned; the row then prunes.
5. **Probe never blocks** — a `probe` member leaves close clear.
6. **Reconcile precision** — run against the live repo and confirm it claims the
   Live Photo, attention-badge and GDPR children, and does *not* claim the
   `chore/help-review-*-preview` branches.
7. **Serial writes** — after a batch adoption, diff the local board against
   `origin/main` and confirm no row was clobbered.

## 10. Out of scope

- **Merging anything.** This spec makes spawned branches visible and blocks their
  silent loss. Actually merging them stays a separate, explicitly authorised act.
- **Retro-fixing the 20+ orphans' content.** `reconcile` adopts them onto rows;
  it does not judge whether their code should land.
- **Child rows on the board.** Considered and rejected: the board is at 39 rows
  and labels are at AK, and a spawn is a slice of one workline rather than a
  workline of its own.
- **Widening the stack table.** Its six columns stay as they are.

## 11. Relates to

- [Wave board](integration-wave-board.md) — the board this changes
- `scripts/waveboard.py` — the helper, sole writer of the board
- `scripts/build-wave-board.py` — the viewer generator
- `wb-session-start` / `-stack` / `-close` / `-handover` / `-continue` — the
  skills that drive it
- [myclick-ci](../../CLAUDE.md) — the wave-close flow that retires rows
