#!/usr/bin/env bash
# Spin the Stage 0 inpaint bench from THIS feature worktree (feature/remove_people).
#
# Unlike the standard workbench (which runs from the warm `staging-eval` worktree), the
# person-removal inpaint stage + Core ML model packages live only on this branch, so the
# bench runs in-place here. Syncs the human-managed inputs (photos + roster) from the MAIN
# checkout, builds the runner, runs a FRESH batch with `--server --inpaint`, and serves the
# Verdict server (:8081) + HTML harness (:8080). Fail-loud, no silent fallbacks.
#
# Usage: spin-inpaint-bench.sh [--stop] [--open] [-- <extra runner args>]
#   --stop        Kill the harness + Verdict server and exit.
#   --open        Open the harness in the browser when ready.
#   Extra args after `--` pass straight to the runner, e.g.:
#     spin-inpaint-bench.sh -- --inpaint-dilate 16 --inpaint-compute cpugpu
set -euo pipefail

STOP=0; OPEN_BROWSER=0; EXTRA=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stop)  STOP=1 ;;
    --open)  OPEN_BROWSER=1 ;;
    --)      shift; EXTRA+=("$@"); break ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "FATAL: unknown flag '$1' (extra runner args go after '--')" >&2; exit 1 ;;
  esac
  shift
done

# --- Resolve this worktree (BENCH) and the MAIN checkout (inputs source of truth) ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH="$(cd "$SCRIPT_DIR/../../.." && pwd)"          # scripts -> testbench -> ios -> worktree root
GIT_COMMON_DIR="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)"
MAIN="$(dirname "$GIT_COMMON_DIR")"
TB_BENCH="$BENCH/ios/testbench"
TB_MAIN="$MAIN/ios/testbench"
LOG_DIR="${TMPDIR:-/tmp}/myclick-inpaint-bench"; mkdir -p "$LOG_DIR"

stop_servers() {
  for pf in verdict harness; do
    [[ -f "$LOG_DIR/$pf.pid" ]] && kill "$(cat "$LOG_DIR/$pf.pid")" 2>/dev/null || true
    rm -f "$LOG_DIR/$pf.pid"
  done
  # Belt-and-braces: free the ports even if a pid file was lost.
  for port in 8080 8081; do
    lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | xargs -r kill 2>/dev/null || true
  done
}

if [[ $STOP -eq 1 ]]; then
  echo "Stopping inpaint bench servers ..."
  stop_servers
  echo "Stopped."
  exit 0
fi

# --- Preconditions (fail loud) ---
[[ -f "$TB_BENCH/models/LaMa512.mlpackage/Manifest.json" || -d "$TB_BENCH/models/LaMa512.mlpackage" ]] \
  || { echo "FATAL: no LaMa512.mlpackage at $TB_BENCH/models/ — regenerate with scripts/convert-lama.sh" >&2; exit 1; }
[[ -f "$TB_MAIN/fixtures/roster.json" ]] || { echo "FATAL: no roster at $TB_MAIN/fixtures/roster.json" >&2
  echo "  Export from device (Settings > Developer > Export roster) and AirDrop it there." >&2; exit 1; }
shopt -s nullglob
inputs=("$TB_MAIN"/input/*.JPG "$TB_MAIN"/input/*.jpg "$TB_MAIN"/input/*.HEIC "$TB_MAIN"/input/*.heic "$TB_MAIN"/input/*.png)
[[ ${#inputs[@]} -gt 0 ]] || { echo "FATAL: no input photos in $TB_MAIN/input/ — drop some in there first." >&2; exit 1; }

echo "MAIN checkout : $MAIN"
echo "Inpaint bench : $BENCH  (branch $(git -C "$BENCH" branch --show-current))"

# --- 1. Sync human-managed inputs MAIN -> this bench (main is the source of truth) ---
echo "Syncing ${#inputs[@]} input photo(s) + roster -> inpaint bench ..."
mkdir -p "$TB_BENCH/input" "$TB_BENCH/fixtures"
rsync -a --delete \
  --include='.gitkeep' --include='*.JPG' --include='*.jpg' \
  --include='*.HEIC' --include='*.heic' --include='*.png' --exclude='*' \
  "$TB_MAIN/input/" "$TB_BENCH/input/"
cp "$TB_MAIN/fixtures/roster.json" "$TB_BENCH/fixtures/roster.json"
# The dev-account embedding is a persisted local fixture that lives in the warm bench
# worktree (never in MAIN). The runner fail-loud aborts without it, so source it from
# MAIN if present, else the warm bench.
EMB_WARM="$MAIN/.claude/worktrees/bench-warm/ios/testbench/fixtures/embedding.json"
if [[ -f "$TB_MAIN/fixtures/embedding.json" ]]; then
  cp "$TB_MAIN/fixtures/embedding.json" "$TB_BENCH/fixtures/embedding.json"
elif [[ -f "$EMB_WARM" ]]; then
  cp "$EMB_WARM" "$TB_BENCH/fixtures/embedding.json"
else
  echo "FATAL: no dev-account embedding.json in MAIN or the warm bench ($EMB_WARM)." >&2
  echo "  It is a local untracked fixture — copy one into $TB_MAIN/fixtures/embedding.json." >&2
  exit 1
fi

# --- 2. Stop any stale servers (fresh-run rule: never reuse a stale run) ---
stop_servers

# --- 3. Build the runner (release: the fp32 LaMa fill is compute-heavy) ---
echo "Building TestBenchRunner ..."
( cd "$TB_BENCH/runner" && swift build -c release )

# --- 4. HTML harness on :8080 ---
echo "Launching HTML harness (:8080) ..."
( cd "$TB_BENCH" && nohup python3 -m http.server 8080 >"$LOG_DIR/harness.log" 2>&1 & echo $! >"$LOG_DIR/harness.pid" )

# --- 5. Verdict server: FRESH batch with --inpaint, then serves :8081 ---
echo "Launching Verdict server (fresh --inpaint batch + :8081) ..."
( cd "$TB_BENCH/runner" && nohup swift run -c release TestBenchRunner .. --server --inpaint "${EXTRA[@]+"${EXTRA[@]}"}" \
    >"$LOG_DIR/verdict.log" 2>&1 & echo $! >"$LOG_DIR/verdict.pid" )
printf 'Waiting for fresh inpaint batch + Verdict server (fp32 LaMa fills are slow) '
bound=0
for _ in $(seq 1 300); do
  if lsof -nP -iTCP:8081 -sTCP:LISTEN >/dev/null 2>&1; then bound=1; printf ' up.\n'; break; fi
  printf '.'; sleep 2
done
[[ $bound -eq 1 ]] || { printf '\nFATAL: Verdict server never bound :8081 — see %s/verdict.log\n' "$LOG_DIR" >&2
  tail -30 "$LOG_DIR/verdict.log" >&2 || true; exit 1; }

# --- 6. Report ---
echo
echo "Inpaint bench : http://localhost:8080/web/   (three-up mask | LaMa | MI-GAN per photo)"
echo "Verdict srv   : http://localhost:8081        (Good/Usable/Bad -> feedback/)"
echo "Logs          : $LOG_DIR/{verdict,harness}.log"
echo "Stop          : $0 --stop"
if [[ $OPEN_BROWSER -eq 1 ]]; then open "http://localhost:8080/web/" && echo "(opened in browser)"; fi
