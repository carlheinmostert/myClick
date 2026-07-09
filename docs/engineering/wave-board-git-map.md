# Wave board — Git map

**Short name:** Git map (Map mode on the wave board)

The wave board’s **Status** mode is the workline registry table
([integration-wave-board.md](integration-wave-board.md)). **Map** mode is a
second view on the **same local URL**: a windowed git commit graph of the whole
repo’s branch reality, with the board as an overlay — so work that never got
registered still shows up, and cleanup candidates are visible instead of hidden.

This document is the design contract. It was grilled 2026-07-09. A first
implementation of the v1 slice lives on this branch (`scripts/git_map.py`,
`scripts/wave_board_server.py`, `scripts/open-wave-board.sh`,
`docs/engineering/wave-board-map.html`, `.claude/skills/wb-map-inbox/`).

## Table of contents

- [Why it exists](#why-it-exists)
- [Relationship to the board](#relationship-to-the-board)
- [Surface and modes](#surface-and-modes)
- [Universe of nodes](#universe-of-nodes)
- [Primary visualization: commit graph](#primary-visualization-commit-graph)
- [Edges: ancestry and policy](#edges-ancestry-and-policy)
- [Worktrees and halos](#worktrees-and-halos)
- [Placing unregistered branches](#placing-unregistered-branches)
- [Attention filter](#attention-filter)
- [Branch filters, collapse, and stubs](#branch-filters-collapse-and-stubs)
- [Ancestry vs merge intent](#ancestry-vs-merge-intent)
- [Auto-stamps](#auto-stamps)
- [Protected trunks](#protected-trunks)
- [Popovers and tip labels](#popovers-and-tip-labels)
- [Marks and the inbox](#marks-and-the-inbox)
- [Local server](#local-server)
- [Freshness: Refresh, Fetch, Load PRs](#freshness-refresh-fetch-load-prs)
- [Skill: wb-map-inbox](#skill-wb-map-inbox)
- [v1 slice](#v1-slice)
- [Non-goals (v1)](#non-goals-v1)
- [Prototypes](#prototypes)
- [Open follow-ups](#open-follow-ups)

## Why it exists

The registry answers “what worklines did we formally start?” It does **not**
answer:

- which branches exist on disk or on `origin` but were never registered
- how feature tips actually fork from and merge back into trunks
- which worktree folder owns which line of work
- what is safe to delete vs merely stale vs actively wrong (path mismatch, base drift)

Map mode exists so Carl can **see git reality**, mark judgment (`cull` / `keep` /
`investigate` / `note`), and hand that inbox to a session skill — without the UI
itself deleting anything.

## Relationship to the board

| Layer | Role |
| --- | --- |
| **Git reality** | Ground truth. All remote tips, local-only branches, worktrees, commit ancestry. |
| **Board overlay** | Annotates nodes that are registered worklines (handle, `base`, `mergeTarget`, status, known PRs). |
| **Auto-stamps** | Computed recommendations on top of git (+ optional PR enrichment). |
| **Inbox marks** | Carl’s judgment, persisted locally, read by `wb-map-inbox`. |

The map’s universe is **not** constrained to board rows. The board is paint on
the graph, not the graph’s membership filter.

Canonical board data remains
`docs/engineering/integration-wave-board.json` on **origin/main**, read/written
only via `scripts/waveboard.py` as today.

## Surface and modes

- **One opener, one port** — extend `./scripts/open-wave-board.sh` (today’s
  board server, port **8792**). Do not invent a second bookmark.
- Header modes: **Status** | **Map** (deep-linkable, e.g. hash or query).
- Status mode keeps the existing workline / device-test table.
- Map mode is the commit graph described below.

## Universe of nodes

Include:

- every `origin/*` branch tip
- every **local-only** branch (never pushed), with a clear **local only** chip
- every local git worktree (as annotation on the checkout tip — see
  [Worktrees and halos](#worktrees-and-halos))

Do **not** exclude branches merely because they are absent from the board.
Noise is handled by the [Attention filter](#attention-filter) and Show all —
not by omitting data at load time.

## Primary visualization: commit graph

**Not** a swimlane of branch cards. The primary picture is a classic **vertical
git commit graph** (newest toward the top; branches snake left/right of a
spine) — the shape familiar from `git log --graph`, VS Code Git Graph, GitKraken,
etc.

### Windowing (tips-first envelope)

Default subgraph construction:

1. Take the set of tips in scope (Attention set, or all tips when Show all).
2. For each tip, walk parents until a **trunk** is reached
   (`main`, `staging`, or any `integ/*`) **or** a depth cap is hit.
3. Draw that envelope.
4. **Load more** deepens selected lines beyond the cap.

This preserves fork/merge storytelling for live and stale tips without painting
the entire repository history.

### Columns (layout hint)

Use trunk-oriented columns as a layout aid (main / staging / integ / feature
lanes / unplaced gutter). Columns are a **spatial hint**, not a second product
model — the edges are still real parent links between commits.

## Edges: ancestry and policy

Two edge layers:

1. **Ancestry** — real parent links between commits (the skeleton).
2. **Policy** — declared or inferred relationships drawn differently (e.g.
   dashed): board `base` / `mergeTarget` when registered; for orphans, inferred
   parent from [placement rules](#placing-unregistered-branches).

**Drift** is first-class: when policy says “merges to X” but ancestry / tip
placement disagrees, the investigate stamp and popover call it out.

## Worktrees and halos

- One **commit node** per commit in the envelope; worktrees are not separate
  graph node types.
- Each worktree gets a **color** in a side legend (path + dirty/clean/missing).
- Draw a soft **halo** along that worktree’s **unique** fork→tip path (the
  stretch after it left shared trunk history). Shared trunk edges stay
  neutral — no rainbow on `main`.
- Tip commit also gets a colored **pin** (dashed pin if the board claims a
  worktree path that is missing on disk).

## Placing unregistered branches

For tips with no board row:

1. **Name heuristics** first (e.g. `integ/foo` under that wave; `feat/*` biased
   toward nearby integ tips).
2. **Merge-base** against `main` / `staging` / each `integ/*` second.
3. Still unclear → **unplaced / orphan gutter** (far column). That gutter is a
   feature: mysteries should be obvious.

## Attention filter

Everything is **loaded**. Default Map **view** is **Attention**:

Show a tip (and keep its ancestors so lines don’t float) if any of:

- board-registered
- has a worktree (or board path missing — still attention)
- open PR (only when [PR enrichment](#freshness-refresh-fetch-load-prs) is loaded)
- any auto-stamp
- any inbox mark

**Show all** reveals quiet tips. Optional later views (stamps only / my marks
only) are fine; Attention + Show all are required for v1.

## Branch filters, collapse, and stubs

Client-side on the current snapshot (sessionStorage remembers visibility /
collapse):

- **Side panel Branches** — per-branch show/hide and collapse/expand. Bulk
  tools: Show all, Hide feats, Expand, Collapse, Reset.
- **Collapse** — keep tip + ancestry join only; intermediates hidden; dashed
  link between endpoints.
- **Stubs** — when a hidden tip’s first-parent join sits on a *visible* lineage,
  draw a short spur + mini-label at that join (cap per join, “+N more”
  overflow). Clicking a stub turns the branch on in the panel and redraws.
- **Search** — selecting a branch enters **search focus**: hides other feature
  tips (trunks stay), zooms/highlights the path, and **filters the side panel
  list** to only visible rows. Offshoots of the focused line remain as stubs —
  click a stub to turn that branch on (it reappears in the panel). Exit via
  **Show all** (panel tools or focus banner), search ×, or Escape. Optional
  popover **Focus this branch** does the same hide-others step.

## Ancestry vs merge intent

Two layers; **git reality is primary**:

1. **Ancestry (default story)** — first-parent fork/join in the commit graph
   (“forked from …”). Placement / merge-base is ancestry only.
2. **Merge intent (annotation)** — open PR base (when Load PRs) → else board
   `mergeTarget` (fallback `base`) → else **unknown**. Never treat placement
   parent alone as intent.
3. **Conflict** — if intent ≠ ancestry fork, show a muted dashed policy edge
   (when the target tip is visible) and a small chip (`→ target` + `forked
   from Y`). No loud error banner.

Tip labels and the popover show `→ target` with source hint (`PR #N` / `board`
/ `unknown`).

## Auto-stamps

Three automatic stamps (never collapse “investigate” into “cull”):

| Stamp | Meaning (v1 thresholds) |
| --- | --- |
| **safe cull** | Tip is fully merged into its natural parent (`mergeTarget` if known, else inferred trunk) **and** there is no worktree (or the path is gone). |
| **probably stale** | Not safe-cull; tip age ≥ **30 days**; not board-registered; and (when PR enrichment is loaded) no open PR. If PRs are not loaded, do not require the PR clause — age + not-on-board is enough to soft-stamp, or skip stale until enrichment; **v1 choice: stamp stale on age + not-on-board even without PR data**, and refine the badge copy to “stale (PR unknown)” until Load PRs. |
| **investigate** | Board worktree path missing or mismatched; `baseMismatch`; or policy edge disagrees with ancestry placement. |

Tune the 30-day number after the first week of real use; keep the three-way
split.

## Protected trunks

Never auto-stamp **safe cull** or **probably stale** on:

- `main`
- `staging`
- any `integ/*`

Those tips may still show **investigate** (e.g. bizarre worktree claims).
Manual inbox mark `cull` is allowed on a trunk in the UI, but
`wb-map-inbox act` **refuses** to propose deleting protected trunks. Leftover
integ cleanup after wave close is a dedicated later flow — not the generic
stale rule.

## Popovers and tip labels

- **Tip commits** always show a small name label (branch name + compact chips:
  board handle, stamps, local only, PR when loaded, inbox mark).
- Intermediate commits stay quiet (short subject optional).
- **Click** a commit (especially a tip / pin) opens a **popover card**: worktree
  path, board `base`→`mergeTarget`, PR, auto-stamps, mark buttons, note field.
- Hover-to-mark is out of scope for v1 (too easy to mis-click).

## Marks and the inbox

### Marks

Exactly four:

- `cull`
- `keep`
- `investigate`
- `note` (free text; may accompany another mark)

The UI **never** deletes branches or removes worktrees. Marks only.

### Keying

Each inbox entry is keyed by:

- normalized branch name
- kind: `local` | `remote`
- plus **tip SHA at mark time** (for “tip moved since you marked” warnings on
  refresh)

If the branch disappears, the mark remains as an orphaned inbox entry until
cleared.

### Storage

Local scratch only (never git), alongside stacks/handovers under:

`~/.claude/projects/-Users-chm-dev-myClick/`

Suggested path (implementation may adjust the filename, not the “local scratch
only” rule):

`git-map-inbox.json`

Schema sketch:

```json
{
  "updatedAt": "ISO-8601",
  "entries": [
    {
      "branch": "feat/old-streaming-experiment",
      "kind": "remote",
      "tipAtMark": "55667788…",
      "mark": "cull",
      "note": "optional",
      "markedAt": "ISO-8601"
    }
  ]
}
```

## Local server

Extend the existing wave-board opener process so one server:

1. Serves Status + Map pages (or one page with modes).
2. Exposes read APIs for a **git-map snapshot** (refs, worktrees, envelope
   commits, board overlay, auto-stamps).
3. Accepts **inbox** POST/PATCH/DELETE against the local scratch file.

Git mutations (branch delete, worktree remove) are **out of scope** for the
server.

## Freshness: Refresh, Fetch, Load PRs

| Control | Behavior |
| --- | --- |
| **Refresh** | Rebuild the snapshot from **current local refs** + worktrees + board overlay. No network. |
| **Fetch remotes** | Explicit `git fetch --prune` (or equivalent), then rebuild. Never auto-fetch on every open. |
| **Load PRs** | Optional enrichment via `gh`. Map works without GitHub. Attention’s “open PR” clause applies only when enrichment is loaded. Board-known PR numbers may still show from the overlay before enrichment. |

No background polling in v1.

## Skill: wb-map-inbox

One skill with subcommands (mirrors the “one verb family” style without
sprawling into six skills):

| Subcommand | Job |
| --- | --- |
| `list` | Summarise inbox marks (counts by mark; short table). |
| `show` | Full entries + tip-moved warnings vs current tips. |
| `clear` | Clear selected or all marks (after confirm in chat). |
| `act` | **Propose only** — a plan of git/board actions derived from marks. Nothing runs until Carl confirms line-by-line or says go. |

`act` must refuse protected-trunk deletes even if marked `cull`.

Implementation detail for a later session: the skill may shell to a small helper
or read the JSON directly; it does not need to live inside `waveboard.py`, but
it must obey the same “local scratch never committed” rule.

## v1 slice

Ship in this order after the spec lands:

1. Extend opener / server with git-map snapshot + inbox write API.
2. Map mode: vertical windowed commit graph, tip labels, click popovers.
3. Worktree legend + halos on unique fork→tip paths.
4. Board overlay + Attention / Show all.
5. Auto-stamps (conservative rules above) + protected trunks.
6. Four marks → `git-map-inbox.json`.
7. `wb-map-inbox` with `list` / `show` / `clear` / `act` (propose-only).

Status table behavior stays as today unless a tiny header-mode affordance is
required.

## Non-goals (v1)

- UI or server executing branch deletes / worktree removals
- Auto-fetch or polling
- Force-directed / Network-horizontal layout (vertical only)
- Swimlane-of-cards as the primary Map (rejected in prototyping)
- `register` as a mark verb (skills may later propose register from
  `investigate` / notes — not a fifth mark)
- Folding inbox peek into every `wb-session-update` (nice later; not required)
- Replacing `waveboard.py` or moving the board off `main`

## Prototypes

Throwaway HTML used to lock the visual (not production):

| File | Verdict |
| --- | --- |
| [docs/mockups/wave-board-git-map-prototype.html](../mockups/wave-board-git-map-prototype.html) | **Rejected** as primary UI — card swimlanes did not resonate. |
| [docs/mockups/wave-board-git-map-graph-prototype.html](../mockups/wave-board-git-map-graph-prototype.html) | **Accepted direction** — vertical commit graph, worktree halos, tip labels, click popovers. |

Delete or absorb these when the real Map ships.

## Open follow-ups

- Exact depth-cap default for the tips-first envelope
- Whether “stale (PR unknown)” vs waiting for Load PRs needs copy tuning after
  first real dataset
- Dedicated post-wave `integ/*` prune flow (trunks stay protected from generic
  stale)
- Optional deeper server-side envelope when tip-only nodes can’t reach the
  ancestry join (stubs/collapse already degrade gracefully)
- Light `wb-session-update` peek of inbox counts
- Horizontal layout toggle (explicitly deferred)
