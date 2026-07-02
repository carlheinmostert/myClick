# Bug status board

## Table of contents

- [What this is](#what-this-is)
- [Files](#files)
- [View the table](#view-the-table)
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
| `wave-status.json` | Source of truth on `main` — open + closed items, iteration, input needed |
| `viewer.html` | Browser panel — open items by default; toggle **Show history** for closed items |

## View the table

From repo root:

```bash
python3 -m http.server 8791 --directory docs/wave-status
```

Open in Cursor's browser: [http://127.0.0.1:8791/viewer.html](http://127.0.0.1:8791/viewer.html)

## Updating

When Carl gives table feedback or status changes:

1. Edit `wave-status.json` on `main` (status, `inputNeeded`, notes).
2. Increment `iteration` by 1 on any item we debug in that turn.
3. Set `meta.updatedAt` to ISO timestamp.
4. Update the handover doc on `main` for narrative detail.
5. Commit direct-to-main. Refresh the viewer — do **not** paste the table inline in chat.

## History

**Never delete items.** When an item closes (Pass / Superseded / Dropped / Deferred):

```json
"open": false,
"closedAs": "pass",
"closedAt": "2026-07-02T09:00:00+02:00"
```

Closed items are **filtered out of the default HTML view** but remain in JSON forever. Toggle **Show history** in the viewer to see them.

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
