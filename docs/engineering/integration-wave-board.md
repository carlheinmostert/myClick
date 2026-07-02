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

### Linked tests (`linkedTestId`)

When two test ids describe the **same device feedback** (e.g. B2 and A3), set `linkedTestId` on the duplicate so only one fix track runs:

| Field | Meaning |
| --- | --- |
| `linkedTestId` | Optional. Id of the canonical test in the same wave (e.g. `"A3"`). |
| `notes` on linked test | Brief pointer only — full notes live on the canonical test. |

On `build-wave-board.py`, linked tests **inherit status** from the canonical test (when A3 passes, B2 auto-passes on rebuild). The viewer shows **→ see A3** and uses the linked test's status for display and row roll-up. Agents: on Fail, check `linkedTestId` before investigating on a second feature branch.

## Phone build vs merged features

The board answers: *"I'm on build N — are merged features already on my phone, or do I need a new install?"*

| Field | Where | Meaning |
| --- | --- | --- |
| `deviceBuild.number` | wave | The build number on your phone (Settings corner readout / `CFBundleVersion`) |
| `deviceBuild.integTip` | wave | Short SHA of the `integ/*` branch **when you installed** that build |
| `deviceBuild.installedAt` | wave | Optional date (YYYY-MM-DD) |
| `mergedAtSha` | row | Short SHA of integ tip **after** that Tier-1 PR merged |
| `onDeviceBuild` | row | **Computed** by `build-wave-board.py` — do not edit by hand |

**Per-row `onDeviceBuild` values:**

| Value | Meaning |
| --- | --- |
| `On phone` | This merge is included in your recorded phone build |
| `Needs rebuild` | Merged into integ **after** your phone build — request a new install |
| `Not merged` | Still open / not in integ yet |
| *(empty)* | Phone build not recorded yet — banner prompts you |

**When you install from an integ branch**, tell the agent (or edit JSON):

> Wave board: phone build **1104** from integ @ **132083fb**

The agent sets:

```json
"deviceBuild": {
  "number": "1104",
  "integTip": "132083fb",
  "installedAt": "2026-07-02"
}
```

Then runs `python3 scripts/build-wave-board.py` — status columns update automatically.

**When a feature merges to integ after your last install**, `onDeviceBuild` flips to **Needs rebuild** on the next build (no manual row edit unless `mergedAtSha` is missing).

**Build number source:** iOS stamps `CFBundleVersion` from the git commit count via `ios/scripts/generate-build-info.sh` (also shown in-app). You read the number from the phone; the board does not auto-sync it.

**Into integ = Merged** alone does not mean "on your phone" — check the **On your phone?** column or the yellow banner count.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md) · [§11 Tracking which feature you are testing](git-pr-integration-workflow.md#11-tracking-which-feature-you-are-testing)
