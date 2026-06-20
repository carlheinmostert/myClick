# myClick workbench — reference

## Table of contents

1. [Runner CLI](#runner-cli)
2. [Result schema](#result-schema)
3. [Roster schema](#roster-schema)
4. [CI regression](#ci-regression)
5. [Threshold sweep](#threshold-sweep)
6. [Manual workflow](#manual-workflow)
7. [Troubleshooting](#troubleshooting)

---

## Runner CLI

Swift Package executable at `bench-warm/ios/testbench/runner`. Single positional arg = the
testbench root (use `..` from the runner dir).

| Invocation | Behaviour |
|------------|-----------|
| `swift run TestBenchRunner ..` | Run one batch pass, write a new `runs/<ts>/`, exit. |
| `swift run TestBenchRunner .. --server` | Run a batch pass **first**, then start the Verdict server on `localhost:8081` and block. |
| `swift run TestBenchRunner .. --ci` | Re-run pipelines on ground-truth-labelled photos, compare to expected, exit 0 (pass) / 1 (regression). |

`main.swift` order: `--ci` → CIReporter; else `--server` → BatchRunner.run() then
VerdictServer; else → BatchRunner.run() only.

## Result schema

Per run: `runs/<ts>/`
- `manifest.json` — `{ entries: [{photo, sidecarPath, viewfinderImagePath, postshutterImagePath, testCase}], rosterNames: [..], timestamp }`
- `<photo>.json` sidecar — `{ hash, photo, viewfinder: [face], postshutter: [face] }`
- `<photo>_viewfinder.jpg`, `<photo>_postshutter.jpg` — boxes drawn
- `runs/index.json` — `{ runs: [ "<ts>", ... ] }`; **last entry = newest**

`face` = `{ box: [x,y,w,h] (normalised), decision: "recognised"|"stranger", name, score, bestPerson, bestScore }`.
`score`/`name` reflect the winning match; `bestPerson`/`bestScore` are the top candidate
even when below threshold (so a `stranger` still shows who it was closest to).

The HTML harness (`web/index.html`) is served at the testbench root so its relative
`fetch` of `runs/` and `web/` resolve. Serve root must be the testbench dir.

## Roster schema

`fixtures/roster.json` = JSON **array** of people: `[{ id, name, captures: [embedding, ...] }]`.
Continuous-harvest enrolment yields several captures per person (e.g. 6). More good
captures → higher match scores. `embedding.json.example` is a zero-filled single-embedding
example for plumbing tests only.

## CI regression

```bash
cd .claude/worktrees/bench-warm/ios/testbench/runner
swift run TestBenchRunner .. --ci
```

Reads `ground-truth/<hash>.json` (committed verdicts), re-runs both pipelines on those
photos (must still be in `input/`), and exits non-zero on any decision regression. Use as
a gate after pipeline changes.

## Threshold sweep

The batch also emits a `sweep.json` sidecar (ThresholdSweep) — recognition counts across a
range of thresholds, for picking/justifying the 0.40 default. `summarize-run.py` skips it.

## Manual workflow

If the script is unavailable, from repo root:

```bash
MAIN="$(pwd)"; WARM="$MAIN/.claude/worktrees/bench-warm"
# 1. sync inputs main -> warm
rsync -a --delete --include='.gitkeep' --include='*.JPG' --include='*.jpg' \
  --include='*.HEIC' --include='*.heic' --include='*.png' --exclude='*' \
  "$MAIN/ios/testbench/input/" "$WARM/ios/testbench/input/"
cp "$MAIN/ios/testbench/fixtures/roster.json" "$WARM/ios/testbench/fixtures/roster.json"
# 2. stop stale, build, run+serve, harness
lsof -nP -iTCP:8081 -sTCP:LISTEN -t | xargs -r kill
cd "$WARM/ios/testbench/runner" && swift build && \
  nohup swift run TestBenchRunner .. --server >/tmp/verdict.log 2>&1 &
cd "$WARM/ios/testbench" && nohup python3 -m http.server 8080 >/tmp/harness.log 2>&1 &
open http://localhost:8080/web/
```

## Troubleshooting

- **Warm worktree missing:** `git -C "$MAIN" worktree add "$WARM" staging-eval && git -C "$WARM" reset --hard origin/staging-eval` (the `reset` is required — `worktree add` checks out a stale local ref).
- **Port already in use:** `stop-workbench.sh`, then re-spin.
- **Server binds but harness shows old run:** reload the browser — the harness reads `runs/index.json` on load; newest run is the last entry.
- **All faces `stranger` at ~0.0:** roster is the zero-filled example, not a real export. Re-export from device.
- **Photos "missing" from main Finder:** they're gitignored; they live wherever they were dropped. They never sync via git between worktrees — that's by design (real face data).
- **Build slow / cold:** the warm worktree keeps a ~140 MB `.build`. Don't delete it; that's what makes re-runs fast.
