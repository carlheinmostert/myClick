---
name: myclick-workbench
description: Spin up, sync, and read the myClick on-device face-recognition test bench (a.k.a. "the workbench" / "the bench" / the "Verdict server"). Use when Carl asks to open/start/spin the workbench or bench, start the Verdict server, look at recognition results, add or sync input photos or a new roster into the bench, re-run the batch, or run the bench CI / threshold sweep.
---

# myClick workbench (face-recognition test bench)

Local bench that runs sample photos through the viewfinder + post-shutter recognition
pipelines, matches every detected face against the dev roster, draws boxes, writes JSON
sidecars, and serves an HTML harness for browsing results and recording ground-truth
verdicts. Single known set = the roster; every non-roster face is `stranger`.

## How to drive it (interactive by default)

When Carl asks to spin/open the workbench **without specifying**, do NOT just run blindly —
parameterise it with him first:

1. **Check for new code & announce it.** Run `scripts/check-updates.sh`. If it says
   `NEW CODE`, tell Carl plainly: "there are N new commits on staging (… titles …) the
   bench hasn't been built on."
2. **Ask the two questions** (skip a question only if his request already answered it):
   - **Pull the new code + rebuild?** (only worth asking if there *is* new code) → `--pull`
   - **Re-process the photos (fresh batch)?** or just open the last run? → default `--run`
     vs `--no-run`
3. **Then spin** `scripts/spin-workbench.sh` with the chosen flags, report the two URLs,
   and summarise the run.

If Carl's phrasing already specifies (e.g. "spin with a fresh build and re-evaluate" →
`--pull --run`; "just open the last results" → `--no-run`), run it directly, no asking.

```bash
scripts/spin-workbench.sh [--pull] [--run | --no-run] [--open]
```

| Flag | Meaning |
|------|---------|
| `--pull` | Refresh bench to the latest `origin/staging` recognition code, then rebuild |
| `--run` (default) | Run a **fresh batch**, then serve Verdict server + harness |
| `--no-run` / `--serve-only` | Don't reprocess — just (re)start the harness to BROWSE the last run |
| `--open` | Open the browser when ready |

- **Workbench (browse + verdicts):** http://localhost:8080/web/
- **Verdict server (persists approve/correct):** http://localhost:8081 (only with `--run`;
  recording verdicts needs it, and it reprocesses)

## The model — where things live

| Thing | Location | Notes |
|-------|----------|-------|
| **Source of truth** for inputs | MAIN checkout `ios/testbench/` | Carl manages `input/` photos + `fixtures/roster.json` here |
| `input/*.JPG/.HEIC/.png` | gitignored | real faces — never committed; don't travel via git |
| `fixtures/roster.json` | gitignored | real names + face templates; synced from device |
| **Build + run + serve** | warm worktree `.claude/worktrees/bench-warm` (branch `staging-eval`) | has the warm Swift `.build`; **always run here, never from the main checkout** |
| Run outputs | `bench-warm/.../runs/<ts>/` | gitignored; latest tracked in `runs/index.json` |

The script mirrors `input/` and copies `roster.json` from **main → warm** every run, so
**Carl edits in the main checkout** and the bench picks it up automatically. Photos
gitignored in both places is why they don't show in main's Finder by default — that's
expected, not data loss.

## Non-negotiable rules

- **When you reprocess, it's always a FRESH run.** `--run` stops stale processes, rebuilds,
  and runs a new batch (the runner's `--server` mode batches *then* serves) — never a stale
  run. `--no-run` doesn't reprocess at all; it only re-serves the last run for browsing.
- **Match threshold is 0.40** (`Matcher.defaultThreshold`). Recognition quality is
  enrolment quality — fix near-misses with better/more captures, not by dropping the
  threshold.
- **Fail loud.** If roster or input is missing, the script aborts with a clear message —
  don't paper over it.
- **Multi-session:** writing gitignored photos/roster into the main checkout is safe;
  never run `git checkout/reset/commit` against the main checkout.

## Adding photos or a new roster

- **More test photos:** drop them in MAIN `ios/testbench/input/`, then re-spin.
- **New roster:** on device, Settings → Developer → **Export roster** → AirDrop the
  `roster.json` into MAIN `ios/testbench/fixtures/`, then re-spin.

## Reading results

`summarize-run.py` (run automatically) prints a per-photo post-shutter table. To read it
yourself: `runs/<ts>/manifest.json` has `entries` + `rosterNames`; each `<photo>.json`
sidecar has `viewfinder[]` and `postshutter[]` arrays of faces, each
`{decision: recognised|stranger, name, bestPerson, score, bestScore, box}`.

## Stopping / other modes

```bash
.claude/skills/myclick-workbench/scripts/stop-workbench.sh      # kill both servers
```

For the result schema, CI regression (`--ci`), threshold sweep, and troubleshooting, see
[REFERENCE.md](REFERENCE.md).
