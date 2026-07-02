# Integration wave board

**Short name:** Wave board

| What | Where |
| --- | --- |
| **Source of truth (edit this)** | `docs/engineering/integration-wave-board.json` |
| **View** | `docs/engineering/wave-board-viewer.html` |

## Open the board (one command)

From repo root:

```bash
./scripts/open-wave-board.sh
```

That **builds an embedded snapshot**, starts the local server on port **8792** if it is not already running, and prints the URL for the Cursor browser panel:

**http://127.0.0.1:8792/wave-board-viewer.html**

## Reliability — why this should not break like before

| Problem (old pattern) | Fix |
| --- | --- |
| Server not running → blank board | JSON is **embedded into the HTML** on every build; viewer falls back to that snapshot when fetch fails |
| `file://` / preview cannot load JSON | Embedded snapshot works without fetch |
| Forgot to start server | `./scripts/open-wave-board.sh` starts it idempotently |
| JSON edited but viewer stale | Agents run **`python3 scripts/build-wave-board.py`** after every JSON edit (required) |
| Port already in use | Script only starts server if port 8792 is free; otherwise reuses existing |

Header shows **live JSON (server)** when fetch works, or **embedded snapshot (no server required)** when offline.

Manual rebuild after editing JSON:

```bash
python3 scripts/build-wave-board.py
```

## Ask the agent

| You say | Agent does |
| --- | --- |
| **Show the wave board** | Summarize JSON; run `open-wave-board.sh` and give you the URL. |
| **Update the wave board** | Edit JSON → **run build-wave-board.py** → commit both files. |
| **Wave board: integ/… — #573 B2 fail** | Update row in JSON + rebuild embed. |
| **Refresh wave board from GitHub** | Sync PR state into JSON + rebuild. |
| **Open the wave board** | Run `./scripts/open-wave-board.sh`. |

**Status values:** `Pending` · `Pass` · `Fail` · `Blocked` · `Deferred` (per test in `tests[]`; row **Status** column is roll-up)

Each **feature branch = one row**. Tests live in `tests[]` as a bullet list in the viewer. Feedback: *Wave board: B2 fail* updates `tests` where `id` is `B2`.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md)
