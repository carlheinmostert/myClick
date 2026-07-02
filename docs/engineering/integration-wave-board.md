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

That **builds an embedded snapshot**, ensures the local server on port **8792**, and prints two URLs:

| URL | When to use |
| --- | --- |
| **`VIEW (reliable, no server)`** — `file://…/wave-board-viewer.html` | **Default.** Always works in Cursor Simple Browser. Shows embedded snapshot; no server needed. |
| **`LIVE JSON`** — http://127.0.0.1:8792/wave-board-viewer.html | Auto-refresh every 5s while agents edit JSON. Requires server. |

Open the **file URL** for day-to-day viewing. Use the **http URL** only when you want live updates without re-running the open script.

### Server management (launchd)

The server runs as a macOS **LaunchAgent** so it survives Cursor terminal sessions (ephemeral `nohup` processes were getting **SIGKILL / exit 137** when shells exited).

```bash
./scripts/wave-board-server.sh install   # once per machine / after moving the repo
./scripts/wave-board-server.sh status    # is it running?
./scripts/wave-board-server.sh start     # start or restart
./scripts/wave-board-server.sh stop      # stop
```

`open-wave-board.sh` calls `start` automatically. **Install once** after clone or if the server keeps dying.

## Server reliability

**Root cause (2026-07):** The old pattern started `python3 -m http.server` as a background job in Cursor agent shells. When those shells exited, macOS sent **SIGKILL (exit 137)** to the child — the server died between sessions. Stale `.wave-board-server.pid` files pointed at dead PIDs; port 8792 looked free but nothing was listening → white screen when the viewer tried live fetch first.

| Symptom | Cause | Fix |
| --- | --- | --- |
| Exit 137 in logs | Shell session ended; child killed | **launchd** LaunchAgent (`wave-board-server.sh install`) |
| Server not running on open | Ephemeral nohup died overnight | Same — launchd `KeepAlive` restarts it |
| White / blank board | Live fetch failed before embed rendered | Viewer **boots embedded snapshot first**; file URL always works |
| Stale data with server down | JSON edited but embed not rebuilt | Agents run `build-wave-board.py` after every JSON edit |
| Port 8792 conflict | Another process bound the port | `wave-board-server.sh status`; stop the other process or change `PORT` in both scripts |

**Viewing does not require the server.** The embedded snapshot in `wave-board-viewer.html` is rebuilt on every `open-wave-board.sh` / `build-wave-board.py` run. Header shows **embedded snapshot (no server required)** or **live JSON (server)**.

## Reliability — quick reference

| Problem (old pattern) | Fix |
| --- | --- |
| Server not running → blank board | Embedded snapshot + boot-before-fetch; **file:// URL** |
| Forgot to start server | `open-wave-board.sh` starts launchd server; file URL works anyway |
| JSON edited but viewer stale | **`python3 scripts/build-wave-board.py`** after every JSON edit |
| Port already in use | `wave-board-server.sh status` shows holder; install uses fixed port 8792 |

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

### PR fields (`pr` and `prs`)

A feature row often has one main Tier-1 PR plus follow-up fix PRs on `fix/*` branches.

| Field | Meaning |
| --- | --- |
| `pr` | Primary Tier-1 PR (backward compatible). Usually the first `feat/*` PR into integ. |
| `prs` | Optional array of **all** related PR numbers for this row (main + fixes). Viewer shows every link. |

If `prs` is omitted, the viewer and build script treat `pr` as the only PR. When you add fix PRs, set `prs` explicitly — fix branches are not auto-discovered because their head is `fix/*`, not the feature branch.

On `build-wave-board.py` (when `gh` is available):

- Merges `prs[]` with PRs returned by `gh pr list --head <featureBranch> --base <integrationBranch>`
- Fills `mergedAtSha` from the **latest merged** PR in `prs` (highest number with a merge commit)

Example (row E — stream spine + fixes):

```json
"pr": 577,
"prs": [577, 582, 583, 584, 585]
```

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
