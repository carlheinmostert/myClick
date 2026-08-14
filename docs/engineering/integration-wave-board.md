# Integration wave board

**Short name:** Wave board

The wave board is the **live registry of every active line of work** in the
repo. It began life tracking only work headed for an integration branch; it now
also tracks standing waves against `staging` and `main`. A family of **wb-\*** session
skills manages a work session's whole lifecycle against it.

## Table of contents

- [What the board is](#what-the-board-is)
- [Where it lives](#where-it-lives)
- [Waves and lanes](#waves-and-lanes)
- [Rows: the wave record](#rows-the-wave-record)
- [The wave letter and the session handle](#the-wave-letter-and-the-session-handle)
- [The read/write protocol](#the-readwrite-protocol)
- [The helper: scripts/waveboard.py](#the-helper-scriptswaveboardpy)
- [The wb-\* skill family](#the-wb-skill-family)
- [The registration guard](#the-registration-guard)
- [Pruning: keeping the registry live](#pruning-keeping-the-registry-live)
- [Local scratch: stack and handovers](#local-scratch-stack-and-handovers)
- [Open the board](#open-the-board)
- [Legacy fields (integration waves)](#legacy-fields-integration-waves)
- [diagram: follow-up](#diagram-follow-up)

## What the board is

Every session that does real work registers itself on the board as one **row**.
That row is a **wave** — the whole context for that session — grouped under the
**integration branch** it targets, or under a standing **lane**. The row records where the work
branches from, where it merges to, its status, its PRs, its device-build state,
its per-test verdicts, and pointers to the session's local stack and any
handover doc. Because the board is regenerated into a self-contained HTML
viewer, anyone can open it and see, at a glance, every line of work in flight
and how far along each is.

The single human-readable source of truth for the schema and the protocol is
this document. The single source of *data* is the JSON (below).

## Where it lives

| What | Where |
| --- | --- |
| **Canonical data (never hand-edit on a feature branch)** | `docs/engineering/integration-wave-board.json` on **origin/main** |
| **Viewer (self-contained HTML snapshot)** | `docs/engineering/wave-board-viewer.html` |
| **The only writer** | `scripts/waveboard.py` |
| **The viewer generator** | `scripts/build-wave-board.py` |
| **The lifecycle skills** | `.claude/skills/wb-session-*/` |

## Waves and lanes

> **Vocabulary.** A **wave** is one *row* — one session's whole context (see
> [Rows](#rows-the-wave-record)). `waves[]` and the `wave-create` command are
> older names for the *groups* rows sit in: an **integration branch** (`integ/*`)
> or a standing **lane**. Field and command names are unchanged; only the prose
> is.

The board's `waves[]` array holds two kinds of entry. The viewer iterates them
generically, so both render with the same table shape.

**Integration wave** — the original meaning. One `integ/*` integration branch,
with feature-branch rows that merge *into* it. A wave is promoted to `staging`
as a unit and closed by the myclick-ci pipeline. Waves carry the phone-build
plumbing (`deviceBuild`, `tip`, `stagingBase`, per-row `onDeviceBuild`).

**Standing lane** — tagged `"kind": "lane"`. A lane is just a **long-lived
target branch with rows**. There are exactly two:

| Lane id | `integrationBranch` | Used by |
| --- | --- | --- |
| `staging` | `staging` | app / engineering code that goes straight to staging (not via an integration wave) |
| `main` | `main` | **documents and bench work** — both merge to main and share this one lane |

Lanes are created on demand by `waveboard.py register` the first time something
targets them; you never hand-add them. A lane row shows **base → merge target**
in place of the wave's "into integ" column, because a lane has no single
integration tip.

**Opening a wave.** A wave is **not** auto-created the way a lane is. A lane is one of exactly two
known ids that anything may conjure on demand; a wave is a deliberate act with
a real branch behind it, so it is opened explicitly with `wave-create`:

```
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) \
  wave-create --id post-2217-wave
```

The rules the command enforces:

- **The `integ/*` branch must already exist on origin.** Push it first
  (`git switch -c integ/<name> origin/staging`, then `git push -u origin
  integ/<name>`). A wave whose branch is not on origin is a wave nothing can
  merge into. If origin cannot be reached at all, the command refuses rather
  than assuming — "could not check" is never treated as "it is there".
  `--skip-branch-check` is the deliberate escape hatch.
- **`staging` and `main` are reserved ids.** They name the standing lanes;
  `wave-create` refuses them outright.
- **The integration branch must start with `integ/`.** That prefix is what
  makes it a wave branch rather than a lane or a feature branch.
- **`--id` alone is enough.** The branch defaults to `integ/<id>`, the status
  to `In progress`, and `stagingBase` to the merge-base of `origin/staging` and
  the integration branch.
- **The new wave carries no `kind` key.** Absence of `kind` is what makes an
  entry a wave rather than a lane, and it is what keeps `prune` away from the
  wave's rows — integration-wave rows are retired by the wave-close flow
  (myclick-ci), never by `prune`.
- **It is idempotent, and it never repoints.** Re-running with the same id and
  branch is a no-op; an id that already names a lane, or a wave pointing at a
  different branch, fails loud rather than being silently overwritten.

New waves are inserted **above** the standing lanes, so `waves[]` (and the
viewer, which renders it in order) keeps waves grouped on top. `wave-create`
opens the group and nothing else — registering the first wave into it stays
a separate `register --target <wave-id>` call.

`waveStatus` is **free text**, deliberately: it carries whatever phrase
describes where the wave actually is ("In progress", "On device test",
"Promoting"), and is not constrained to an enum.

## Rows: the wave record

Every row — under an integration branch or on a standing lane — is one wave, and
carries these fields. The load-bearing
additions for the registry are **`base`** and **`mergeTarget`**.

| Field | Meaning |
| --- | --- |
| `label` | The **wave letter** (A, B, C…), unique within its group |
| `featureBranch` | The branch this wave lives on |
| `base` | The branch this wave was cut **from**. Usually the parent group's target branch; independently overridable. Drives the [registration guard](#the-registration-guard). |
| `mergeTarget` | The branch this wave merges **to**. Usually equal to `base`/the parent target; independently overridable. |
| `intoInteg` | Row status — `In progress`, `Merged`, `Handover`, `Open`, … |
| `worktree` | Absolute path to the session's git worktree |
| `pr` / `prs` | Primary PR and the full PR set (see [legacy fields](#legacy-fields-integration-waves)) |
| `build` | Build number a fix shipped in (when relevant) |
| `handover` | Path to the stored handover doc, when the row is in `Handover` |
| `stack` | `{count, building}` — a cheap summary of the local stack, refreshed at meaningful moments only (never per stack edit) |
| `tests` | Per-test verdicts (`{id, text, status, notes}`) |
| `notes` | Free-text |

`base` and `mergeTarget` are set at register time (defaulting to the parent
wave/lane's `integrationBranch`) and can be changed later with
`update-row --merge-target`. Existing integration-wave rows predate these
fields and are not backfilled; new rows always carry them.

## The wave letter and the session handle

The **wave letter** is the row's label. The **session handle** shown
to the user is `<label>-<featureBranch>` — e.g. `K-feat/recognition-cold-start`.
That handle is what a session pastes as its name so the transcript and the board
line up. (We cannot rename a CCD session programmatically; the skills surface
the handle for the user to paste manually.)

## The read/write protocol

The board is edited by many concurrent sessions, so the protocol is strict:

- **Reads** use `git show origin/main:docs/engineering/integration-wave-board.json`
  after a `git fetch origin main`. The board is read from **origin/main**, never
  from the working-tree copy on a feature branch (that copy drifts and is not
  the registry).
- **Writes** are serialized with retry. Each write: fetch main; create a
  throwaway **detached worktree** at `origin/main`; apply the mutation there;
  regenerate the viewer with `build-wave-board.py`; commit; push to main. On a
  non-fast-forward rejection, reset to the new tip, **re-apply the mutation from
  scratch**, and retry (up to five attempts). The temp worktree is always
  removed in a `finally`.
- **Never edit the working-tree copy** of the board on a feature branch and
  never commit it there. All board changes go through `waveboard.py`, which
  targets main.

This is the same "docs live on main" discipline the rest of the repo follows —
the board is a document, and it is canonical on main.

## The helper: scripts/waveboard.py

`waveboard.py` is the **only** thing that mutates the board. It is Python-3
stdlib-only, deterministic, and safe under concurrency. The skills call it; it
does the mechanics. A global `--dry-run` flag does everything except
commit/push and prints the resulting board — use it for testing so the live
board is never polluted.

**Invocation is branch-independent.** The file lives on `main` only, but the
skills run from any branch (a staging- or integ-based feature branch has no
`scripts/waveboard.py` in its tree). So the skills run the canonical copy
straight from `main`:

```
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) <subcommand> …
```

One source of truth on `main`, no per-branch copy to drift, works from every
worktree. The commands below show the plain form for readability; in the skills
they all use this `git show origin/main:` idiom.

| Subcommand | Job |
| --- | --- |
| `read` | Print the canonical board JSON (from origin/main). |
| `status --worktree P --branch B` | Print `{registered, workline, target, base, mergeTarget, rowStatus, baseMismatch}` — `workline` is the helper's legacy field name for the wave's letter label. `baseMismatch` is true only when the row's `base` is provably **not** an ancestor of the branch — the guard's trip wire. |
| `next-label --target ID` | Next free uppercase letter for that wave/lane. |
| `wave-create --id ID [--integration-branch B] [--status S] [--staging-base SHA] [--skip-branch-check]` | **Idempotent.** Open a new integration wave so `register --target ID` can find it. Branch defaults to `integ/<ID>`, status to `In progress`, `stagingBase` to the merge-base of `origin/staging` and the integration branch. Refuses a branch that is not on origin (and an origin it could not reach), the reserved ids `staging`/`main`, a branch without the `integ/` prefix, and any attempt to repoint an existing wave. Inserts above the standing lanes. Prints `{id, integrationBranch, created}`. |
| `register --branch --base --merge-target --target ID [--label L] --worktree P` | **Idempotent.** Updates the existing row if the branch is already registered (never duplicates); otherwise prunes, creates the standing lane if `--target` is `staging`/`main` and missing, assigns the next label, and appends the row. Prints the label and the `<label>-<branch>` handle. |
| `update-row (--branch\|--label) [--status] [--pr] [--build] [--merge-target] [--handover] [--stack-count] [--stack-building] [--test "ID:STATUS:notes"] [--worktree]` | Mutate present fields on the matching row. |
| `prune` | Drop **standing-lane** rows whose branch is merged into its `mergeTarget` (or gone from origin) or whose `worktree` path no longer exists. Integration-wave rows are untouched. |
| `handover-store --branch --from P` | Copy the handoff doc into local scratch, mark the row `Handover`, record the pointer. |
| `handover-get --branch` | Print the stored handover path + row status. |
| `stack-add / stack-list / stack-set` | Manage the **local** per-session stack. These do **not** commit to main — they only touch local scratch. The board's `stack` count is refreshed separately via `update-row --stack-count/--stack-building` at meaningful moments. |

Every load-bearing step fails loud with an actionable message; nothing degrades
silently.

## The wb-\* skill family

Six skills manage a session's lifecycle against the board. They orchestrate;
`waveboard.py` does the mechanics. Each skill's **Step 0 is the registration
guard** (below).

| Skill | Job |
| --- | --- |
| **wb-session-start** | Pick the worktree, pick the work type (App code → staging/feat; Integration branch → chosen `integ/*`/feat; Document → main/docs; Bench → main/chore), take a one-line description, slugify it to `<prefix>/<slug>`, cut the branch fail-loud off the confirmed base, and register the wave. Ends with a summary table and the `<label>-<branch>` handle to paste as the session name. |
| **wb-session-update** | Gather what changed (status / PR / build / test) and call `update-row`. Show the updated row. |
| **wb-session-close** | Confirm, prune this branch's lane row (or mark it merged), and offer to remove the worktree and archive the session. |
| **wb-session-handover** | Invoke the existing `handoff` skill to produce the doc, store it with `handover-store`, and tell the user how to continue in a fresh session. |
| **wb-session-continue** | Find `Handover` rows, enter the right worktree, read the stored handover into context, continue, and flip the row back to `In progress`. |
| **wb-session-stack** | Manage the local per-session stack conversationally — after any change, reflect the full stack back as a table. **Stacking never executes/builds until an explicit "go";** feedback is not a go. |

## The registration guard

Every wb-\* skill runs the same Step 0 before doing anything:

```
python3 scripts/waveboard.py status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- **`baseMismatch` true** → STOP. The branch was forked off the wrong base;
  warn the user and do not proceed.
- **`registered` false** → run the wb-session-start registration flow first,
  then continue the requested action.
- **`registered` true** → proceed.

This keeps every session honestly represented on the board and catches
branches cut from the wrong place before work compounds on them.

## Pruning: keeping the registry live

The registry is **live**: it should reflect only work that is actually in
flight. `waveboard.py prune` (also run automatically before a fresh `register`)
removes a **standing-lane** row when either:

- its `featureBranch` is merged into its `mergeTarget` (an ancestor check; a
  branch missing from origin counts as "gone"), or
- its `worktree` path no longer exists on disk.

Integration-wave rows are **not** pruned here — those are retired by the
wave-close flow in the myclick-ci pipeline (which now calls wb-session-close /
`waveboard.py prune` rather than hand-editing the board).

## Local scratch: stack and handovers

Two per-session artifacts live under
`~/.claude/projects/-Users-chm-dev-myClick/` and never touch git:

- **Stacks** — `stacks/<branch-slug>.json`, schema
  `{workline, branch, items:[{id, text, type, state, link, ts}]}` — `workline`
  is the legacy key for the wave's letter label. Item ids are
  `<label><n>`. Managed by the `stack-*` subcommands. The board only ever sees a
  summary count.
- **Handovers** — `handovers/<branch-slug>.md`, a copy of the handoff doc
  produced by the `handoff` skill, pointed to by the row's `handover` field.

`branch-slug` is the branch name with `/` replaced by `_`.

## Open the board

From repo root:

```bash
./scripts/open-wave-board.sh
```

That builds an embedded snapshot, ensures the local server on port **8792**, and
prints a `file://` URL (always works, no server) and a live `http://` URL
(auto-refresh while agents edit). See the server-management notes at the bottom
of this doc's history for launchd details. Manual rebuild after any change:

```bash
python3 scripts/build-wave-board.py
```

## Legacy fields (integration waves)

The integration-wave machinery is unchanged. In brief:

- **Status values** (per test in `tests[]`): `Pending` · `Pass` · `Fail` ·
  `Blocked` · `Deferred`. The row Status column is a roll-up.
- **`pr` / `prs`** — `pr` is the primary Tier-1 PR; `prs` is the full array of
  related PR numbers (main + fixes). Fix branches (`fix/*`) are not
  auto-discovered — set `prs` explicitly.
- **`linkedTestId`** — when two test ids describe the same device feedback, the
  duplicate inherits the canonical test's status on rebuild.
- **Phone-build tracking** — `deviceBuild.{number,integTip,installedAt}` on the
  wave and the computed per-row `onDeviceBuild` answer "is this merge on my
  phone, or do I need a new install?" `onDeviceBuild` is computed by
  `build-wave-board.py` — do not edit it by hand.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md).

## diagram: follow-up

A polished house-standard diagram of the registry (waves + lanes + the wb-\*
lifecycle) is a separate follow-up, not built here. When it lands it belongs in
the Library under "How it works".
