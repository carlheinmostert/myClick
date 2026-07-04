---
name: wave-board
description: Manage the integration wave board — edit integration-wave-board.json on main via the docs worktree, rebuild the embedded viewer, commit direct-to-main, and open localhost:8792. Use when Carl says "wave board", "update the wave board", "show/open the wave board", gives device feedback like "Wave board: I2 pass" or "B2 fail", records a phone build, adds a feature row, or asks to refresh board state from GitHub.
---

# wave-board

Tracks **which features are in integ, what to test on device, and whether your phone build includes each merge.** One feature branch = one row; tests are letter-prefixed ids (`A1`, `H2`, `S1`).

Human-readable overview: [`docs/engineering/integration-wave-board.md`](../../../docs/engineering/integration-wave-board.md).

## Source of truth

| What | Path |
| --- | --- |
| **Edit this** | `docs/engineering/integration-wave-board.json` |
| **Viewer (embedded snapshot)** | `docs/engineering/wave-board-viewer.html` |
| **Rebuild script** | `python3 scripts/build-wave-board.py` |

**After every JSON edit, run the rebuild.** It embeds JSON into the HTML, syncs `linkedTestId` statuses, refreshes `wave.tip` / `mergedAtSha` from git+gh, and **recomputes `onDeviceBuild`** — then writes both files.

## Primary workflow — docs on `main`

The wave board is a **document**. Per CLAUDE.md, documents commit **direct to `main`** — not left only in feature worktrees.

| Location | Typical path | Branch | Role |
| --- | --- | --- | --- |
| **Docs worktree (canonical)** | `/Users/chm/dev/myclick-docs-wave-board` (or equivalent main docs checkout) | **`main`** | Edit, rebuild, commit here; **launchd serves http://127.0.0.1:8792** from this checkout |
| **Feature / integration worktree** | e.g. `/Users/chm/dev/WT_General` | `feat/*`, `integ/*` | May **draft** JSON locally for convenience; change is **not done** until landed on `main` |

### Standard edit cycle (always prefer this)

Work in the **docs worktree on `main`**:

1. Edit `docs/engineering/integration-wave-board.json`
2. Run `python3 scripts/build-wave-board.py` (from docs worktree root)
3. Commit **both** `integration-wave-board.json` and `wave-board-viewer.html` to **`main`** (when Carl asks to commit, or as part of a direct-to-main docs commit)
4. Open or confirm localhost — see below

**Do not** treat a feature-worktree edit as complete. If you edited JSON in a feature worktree, the fix is still **land on `main`** in the docs worktree (see recovery below).

### Localhost :8792

- Port **8792** is bound to the docs worktree's `docs/engineering/` directory via `com.myclick.wave-board` launchd — **no separate deploy step**
- **Stale localhost** = changes not committed/pulled on **`main`** in the docs worktree yet (or launchd serving an old checkout)
- **Do not assume** the current feature workspace serves localhost

### Open the board

From **docs worktree** root only (feature worktrees may lack this script):

```bash
./scripts/open-wave-board.sh
```

Opens **http://127.0.0.1:8792/wave-board-viewer.html** (live JSON) or the embedded file URL (offline-safe). Prefer opening in Cursor's browser panel per project rules.

If the script is missing in the current workspace, run it from `/Users/chm/dev/myclick-docs-wave-board` or tell Carl where to open.

### Recovery — edited only in a feature worktree

If JSON was edited in a feature/integration worktree by mistake:

1. Copy or replay the JSON changes into the docs worktree on **`main`**
2. Run `python3 scripts/build-wave-board.py` **in the docs worktree** (git refs for tip/mergedAtSha may differ from the feature checkout)
3. Commit both files to **`main`**
4. Discard or abandon the duplicate edit in the feature worktree — **`main` is canonical**

This is a **recovery path**, not the normal workflow.

## JSON schema (essentials)

```json
{
  "meta": { "updatedAt": "YYYY-MM-DD", ... },
  "waves": [{
    "id": "light-table-wave-july",
    "integrationBranch": "integ/light-table-wave-july",
    "waveStatus": "On device test",
    "deviceBuild": { "number": "1175", "integTip": "0fe294c8", "installedAt": "YYYY-MM-DD" },
    "tier2PR": null,
    "backlog": [],
    "rows": [{
      "label": "H",
      "featureBranch": "feat/app-notifications-foundation",
      "pr": 599,
      "intoInteg": "Merged | In progress | Open | null",
      "mergedAtSha": "abc12345",
      "notes": "",
      "tests": [{
        "id": "H1",
        "text": "What to verify on device",
        "status": "Pending | Pass | Fail | Blocked | Deferred",
        "notes": "optional build/context",
        "linkedTestId": "A3"
      }],
      "onDeviceBuild": "computed — do not edit"
    }]
  }],
  "history": []
}
```

### Row conventions

- **One feature branch per row** — next free letter label (`A`…`Z`; `S` = smoke stack row)
- **`tests[]`** — stable ids (`H1`, `H2`…); status is per-test; row Status column is roll-up in viewer
- **`linkedTestId`** — duplicate test tracks same device feedback; put full notes on canonical test; rebuild inherits status to linked test. On Fail, check link before investigating on a second branch
- **`onDeviceBuild`** — **never hand-edit**; values: `On phone`, `Needs rebuild`, `Not merged`, `Unknown`, or empty
- **`mergedAtSha`** — set when known; build script can fetch from `gh pr view` if `pr` is set

## Workflows

### Update test status (most common)

Triggered by: *"Wave board: I2 pass"*, *"B2 fail — still narrow"*, *"update wave board"*.

1. Find the wave (usually the active one) and row/test by id or branch — **in docs worktree on `main`**
2. Set `tests[].status` (and `notes` if Carl gave detail)
3. If Fail on a test with `linkedTestId`, update the **canonical** test instead (or both notes, one status source)
4. Set `meta.updatedAt` to today
5. Run `python3 scripts/build-wave-board.py` in docs worktree
6. Commit both files to **`main`** when Carl asks (or as part of agreed direct-to-main docs commit)
7. Briefly confirm what changed

If you started in a feature worktree, **land the same edit on `main`** before calling it done.

### Record phone build

Triggered by: *"Wave board: phone build 1175 from integ @ 0fe294c8"*.

1. Set `wave.deviceBuild`: `number`, `integTip` (short SHA at install), `installedAt` — in docs worktree on `main`
2. Rebuild — `onDeviceBuild` columns refresh automatically
3. Commit to **`main`** when Carl asks

### Add a row (new feature in wave)

1. Pick next letter label; set `featureBranch`, `pr` (or null), `intoInteg`, `notes` — in docs worktree on `main`
2. Add `tests[]` with ids, text, `status: "Pending"`
3. Do **not** set `onDeviceBuild` or `mergedAtSha` unless already merged
4. Rebuild; commit to **`main`** when Carl asks

### Refresh from GitHub

Triggered by: *"Refresh wave board from GitHub"*.

1. Run rebuild in docs worktree on `main` (fetches `mergedAtSha` for rows with `pr`, refreshes `tip`)
2. Manually adjust `intoInteg` / PR numbers if gh data is stale
3. Rebuild again; commit to **`main`** when Carl asks

### Show / summarize

Triggered by: *"Show the wave board"*.

1. Read JSON from docs worktree on `main` (or feature worktree if drafting — note if not yet on `main`)
2. Summarize open Fails, Blocked, Needs rebuild count, pending tests
3. Run `./scripts/open-wave-board.sh` from docs worktree; give URL

## User phrases → actions

| Carl says | Agent does |
| --- | --- |
| **Show / open the wave board** | Summarize JSON from `main`; run `open-wave-board.sh` from docs worktree; URL |
| **Update the wave board** | Edit JSON in docs worktree on `main` → rebuild → commit when asked |
| **Wave board: H2 pass** | Set test `H2` status (+ notes) on `main` → rebuild → commit when asked |
| **Wave board: E2 fail — …** | Set Fail + notes on `main`; check `linkedTestId` |
| **Wave board: phone build N from integ @ sha** | Update `deviceBuild` on `main` → rebuild |
| **Add row for feat/foo** | New letter row + tests on `main` → rebuild |
| **Refresh wave board from GitHub** | Rebuild on `main` + fix `intoInteg`/PR fields → rebuild |

## Don'ts

- **Don't hand-edit `onDeviceBuild`** — always run `build-wave-board.py`
- **Don't skip rebuild** after JSON edits — viewer embed goes stale
- **Don't treat feature-worktree edits as done** — wave board changes belong on **`main`**
- **Don't use dual-worktree copy as the primary path** — edit and commit in the docs worktree on `main`
- **Don't fix linked tests on duplicate branches** — follow `linkedTestId` to canonical row
- **Don't commit unless Carl asked** — but when he does, commit from docs worktree direct to **`main`**
- **Don't open external browser** — use Cursor browser panel

## Committing (when asked)

Wave board files are **documents**. When Carl asks to commit:

1. Commit from **docs worktree on `main`** (direct-to-main per CLAUDE.md — no feature-branch round-trip)
2. Commit **both** `integration-wave-board.json` and `wave-board-viewer.html` together
3. Message should mention what changed (e.g. "wave board: I2 pass, phone build 1175")
4. After commit, localhost :8792 reflects the change once the docs worktree is on that commit (pull if needed)

## Example invocations

```
Wave board: I2 pass on build 1184
```

→ Docs worktree on `main`: row I, test I2 → Pass, notes with build → rebuild → commit when asked.

```
Update wave board — feat/General merged to integ, PR 601
```

→ Docs worktree on `main`: row I `intoInteg: "Merged"`, `pr: 601`, rebuild fetches `mergedAtSha` → commit when asked.

```
Open the wave board
```

→ `./scripts/open-wave-board.sh` in `/Users/chm/dev/myclick-docs-wave-board` → http://127.0.0.1:8792/wave-board-viewer.html

```
Wave board: B2 fail — same as A3
```

→ On `main`: set B2 `linkedTestId: "A3"` if missing; update A3 status/notes; rebuild (B2 inherits status).

## Encodes

- `feedback_open_in_cursor` (browser panel, not external Safari)
- Session learnings: JSON source of truth on **`main`**, docs worktree + launchd for localhost :8792, feature worktrees draft-only until landed on `main`
