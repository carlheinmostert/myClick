# Integration wave board

**Short name:** Wave board

| What | Where |
| --- | --- |
| **Source of truth (edit this)** | `docs/engineering/integration-wave-board.json` |
| **View (merged table)** | `docs/engineering/wave-board-viewer.html` |

Cursor Markdown preview **does not render HTML tables** — the board is JSON + a browser viewer (same idea as the old wave-status viewer).

## Open the board

From repo root:

```bash
python3 -m http.server 8792 --directory docs/engineering
```

Then open in the Cursor browser panel: **http://127.0.0.1:8792/wave-board-viewer.html**

You should see **Wave: integ/light-table-wave-july** as one merged row, column headers underneath, then feature/test rows.

## Ask the agent

| You say | Agent does |
| --- | --- |
| **Show the wave board** | Summarize open tests; say *viewer updated* or open viewer URL — do not paste a fake markdown table. |
| **Update the wave board** | Edit `integration-wave-board.json`; commit direct-to-`main` when doc-only. |
| **Wave board: integ/light-table-wave-july — #573 B2 fail** | Set that row's `status` to `Fail`, add `notes`. |
| **Refresh wave board from GitHub** | Sync PR merge state from `gh`, update JSON. |
| **Close integ/light-table-wave-july** | Move wave to `history` in JSON; remove from `waves`. |

**Status values:** `Pending` · `Pass` · `Fail` · `Blocked` · `Deferred`

**On fail:** fix on feature branch → merge to integ again ([workflow §13](git-pr-integration-workflow.md#13-device-test-failed-after-merge--fix-forward)).

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md)
