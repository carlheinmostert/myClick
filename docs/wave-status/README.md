# Bug status board

## Table of contents

- [What this is](#what-this-is)
- [Files](#files)
- [View the table](#view-the-table)
- [JSON fields](#json-fields)
- [Updating](#updating)
- [History](#history)
- [Iteration column](#iteration-column)
- [All sessions](#all-sessions)

## What this is

Centralized bug tracker for **all** myClick working sessions. Lives on **`main`** at `docs/wave-status/wave-status.json`. The coordinator updates JSON on every status change; the HTML viewer renders the table in the browser panel — never inline in chat.

Handover markdown remains the narrative archive; this JSON is the live status board **and** the permanent history.

## Files

| File | Role |
|---|---|
| `wave-status.json` | Source of truth on `main` — open + closed items, iteration, input needed, build numbers, dates |
| `viewer.html` | Browser panel — open items by default; toggle **Show history** for closed items |

## View the table

From repo root:

```bash
python3 -m http.server 8791 --directory docs/wave-status
```

Open in Cursor's browser: [http://127.0.0.1:8791/viewer.html](http://127.0.0.1:8791/viewer.html)

## JSON fields

### `meta`

| Field | Purpose |
|---|---|
| `updatedAt` | ISO timestamp — last board edit. Shown prominently in the viewer header. |
| `build` | Current wave branch build number (git commit count). Wave-level context, not per-item. |
| `branch` / `branchTip` | Active engineering branch and tip commit. |

### Per item

| Field | Purpose |
|---|---|
| `build` | Build number where the fix/feature is enabled. Shown in the **Status** column as a badge (e.g. `Build 1131`). Set on awaiting-verify, fail, in-progress, blocked items when a build exists; `null` when no build applies (e.g. W9 multi-device). |
| `loggedAt` | ISO timestamp — when the item was first logged. Shown on open rows. |
| `statusChangedAt` | ISO timestamp — when status last changed (e.g. moved to awaiting-verify). Shown on open rows. |
| `closedAt` | ISO timestamp — when the item closed. Required on closed items; shown in the **Closed** column in history view. |
| `closedAs` | How it closed: `pass`, `dropped`, `superseded`, `deferred`. |

Use the existing `build` field — do not add a separate `statusBuild` unless an item needs to differ from the fix build for some reason.

## Updating

When Carl gives table feedback or status changes:

1. Edit `wave-status.json` on `main` (status, `build`, `inputNeeded`, notes).
2. Set `build` on any item awaiting device verify so Carl knows which build to test.
3. Set `statusChangedAt` when status changes; set `loggedAt` when first logging a new item.
4. Increment `iteration` by 1 on any item we debug in that turn.
5. Set `meta.updatedAt` to ISO timestamp.
6. Update the handover doc on `main` for narrative detail.
7. Commit direct-to-main. Refresh the viewer — do **not** paste the table inline in chat.

## History

**Never delete items.** When an item closes (Pass / Superseded / Dropped / Deferred):

```json
"open": false,
"closedAs": "pass",
"closedAt": "2026-07-02T09:00:00+02:00",
"build": "1128"
```

Closed items are **filtered out of the default HTML view** but remain in JSON forever. Toggle **Show history** in the viewer to see them with closed date and build in the **Closed** column.

## Iteration column

- **0 out of 3** — first logged; not yet debugged.
- **1 out of 3**, **2 out of 3** — debug passes in progress.
- **3 out of 3** — at budget; escalate to deeper investigation.
- **4 out of 3**, **5 out of 3**, … — over budget; red in the viewer.

`meta.maxIterations` defaults to 3.

## All sessions

- Applies to every session (device feedback, handovers, debug, features).
- Tag each item with `waveId`. Set `meta.activeWaveId` / `meta.activeWaveTitle` for the current wave.
- Cursor rule: `.cursor/rules/wave-status-table.mdc` (`alwaysApply: true`).
- Carl uses **"close"** interchangeably with **"pass"** when closing items — treat "close" as pass unless he explicitly says fail, drop, or defer.
