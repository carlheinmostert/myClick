#!/usr/bin/env bash
# Spin up the myClick face-recognition test bench ("the workbench").
# Syncs human-managed inputs from the MAIN checkout into the warm bench worktree,
# (optionally) refreshes the recognition pipeline code, (optionally) runs a FRESH batch,
# and serves the Verdict server (:8081) + HTML harness (:8080).
# Fail-loud, no silent fallbacks. See ../SKILL.md and ../REFERENCE.md.
#
# Usage: spin-workbench.sh [--pull] [--run | --no-run | --serve-only] [--open]
#   --pull        Refresh the bench's recognition code to origin/staging before building
#                 (stashes local bench edits, resets, restores). Default: keep current code.
#   --run         Run a FRESH batch, then serve (Verdict server + harness). DEFAULT.
#   --no-run      Don't reprocess: just (re)start the harness to BROWSE the latest run.
#   --serve-only  Alias for --no-run.
#   --open        Open the workbench in the browser when ready.
#
# Defaults (no flags): keep current code, run a fresh batch. The skill (../SKILL.md) asks
# Carl about --pull / --no-run when he hasn't specified, and tells him if there's new code.
set -euo pipefail

PULL=0; RUN=1; OPEN_BROWSER=0
for a in "$@"; do
  case "$a" in
    --pull)             PULL=1 ;;
    --run)              RUN=1 ;;
    --no-run|--serve-only) RUN=0 ;;
    --open)             OPEN_BROWSER=1 ;;
    -h|--help)          sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "FATAL: unknown flag '$a' (see --help)" >&2; exit 1 ;;
  esac
done

# --- Resolve the MAIN checkout (works from any worktree via the shared git dir) ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIT_COMMON_DIR="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)"
MAIN="$(dirname "$GIT_COMMON_DIR")"
WARM="$MAIN/.claude/worktrees/bench-warm"
TB_MAIN="$MAIN/ios/testbench"
TB_WARM="$WARM/ios/testbench"
LOG_DIR="${TMPDIR:-/tmp}/myclick-workbench"; mkdir -p "$LOG_DIR"

# --- Preconditions (fail loud) ---
[[ -d "$WARM" ]] || { echo "FATAL: warm bench worktree missing at $WARM" >&2
  echo "  Recreate: git -C \"$MAIN\" worktree add \"$WARM\" staging-eval && git -C \"$WARM\" reset --hard origin/staging" >&2
  exit 1; }
[[ -f "$TB_MAIN/fixtures/roster.json" ]] || { echo "FATAL: no roster at $TB_MAIN/fixtures/roster.json" >&2
  echo "  Export from device (Settings > Developer > Export roster) and AirDrop it there." >&2; exit 1; }
shopt -s nullglob
inputs=("$TB_MAIN"/input/*.JPG "$TB_MAIN"/input/*.jpg "$TB_MAIN"/input/*.HEIC "$TB_MAIN"/input/*.heic "$TB_MAIN"/input/*.png)
[[ ${#inputs[@]} -gt 0 ]] || { echo "FATAL: no input photos in $TB_MAIN/input/ — drop some in there first." >&2; exit 1; }

echo "MAIN checkout : $MAIN"
echo "Warm bench    : $WARM   (pull=$PULL run=$RUN)"

# --- 0. Optionally refresh the recognition pipeline code ---
if [[ $PULL -eq 1 ]]; then
  echo "Refreshing pipeline code -> origin/staging ..."
  git -C "$WARM" fetch -q origin
  stashed=0
  if ! git -C "$WARM" diff --quiet || ! git -C "$WARM" diff --cached --quiet; then
    echo "  stashing local bench edits first ..."
    git -C "$WARM" stash push -u -m "spin-workbench autostash" >/dev/null && stashed=1
  fi
  git -C "$WARM" reset --hard origin/staging
  if [[ $stashed -eq 1 ]]; then
    git -C "$WARM" stash pop >/dev/null 2>&1 || echo "  NOTE: local bench edits left in stash (conflict on pop) — 'git -C \"$WARM\" stash list'"
  fi
fi

# --- 1. Sync human-managed inputs MAIN -> warm bench (main is the source of truth) ---
echo "Syncing ${#inputs[@]} input photo(s) + roster -> warm bench ..."
mkdir -p "$TB_WARM/input" "$TB_WARM/fixtures"
rsync -a --delete \
  --include='.gitkeep' --include='*.JPG' --include='*.jpg' \
  --include='*.HEIC' --include='*.heic' --include='*.png' --exclude='*' \
  "$TB_MAIN/input/" "$TB_WARM/input/"
cp "$TB_MAIN/fixtures/roster.json" "$TB_WARM/fixtures/roster.json"

# --- 2. Stop any stale servers (fresh-run rule: never reuse a stale run) ---
"$SCRIPT_DIR/stop-workbench.sh" >/dev/null 2>&1 || true

# --- 3. Build when we're going to run, or when code was refreshed ---
if [[ $RUN -eq 1 || $PULL -eq 1 ]]; then
  echo "Building TestBenchRunner ..."
  ( cd "$TB_WARM/runner" && swift build )
fi

# --- 4. HTML harness on :8080 (always — it renders the results) ---
echo "Launching HTML harness (:8080) ..."
( cd "$TB_WARM" && nohup python3 -m http.server 8080 >"$LOG_DIR/harness.log" 2>&1 & echo $! >"$LOG_DIR/harness.pid" )

if [[ $RUN -eq 1 ]]; then
  # --- 5a. Verdict server: runs a FRESH batch, then serves on :8081 ---
  echo "Launching Verdict server (fresh batch + :8081) ..."
  ( cd "$TB_WARM/runner" && nohup swift run TestBenchRunner .. --server >"$LOG_DIR/verdict.log" 2>&1 & echo $! >"$LOG_DIR/verdict.pid" )
  printf 'Waiting for fresh batch + Verdict server '
  bound=0
  for _ in $(seq 1 120); do
    if lsof -nP -iTCP:8081 -sTCP:LISTEN >/dev/null 2>&1; then bound=1; printf ' up.\n'; break; fi
    printf '.'; sleep 2
  done
  [[ $bound -eq 1 ]] || { printf '\nFATAL: Verdict server never bound :8081 — see %s/verdict.log\n' "$LOG_DIR" >&2; tail -20 "$LOG_DIR/verdict.log" >&2 || true; exit 1; }
else
  # --- 5b. Browse-only: no batch, no Verdict server ---
  echo "Browse-only (--no-run): serving the latest EXISTING run; not reprocessing."
  echo "  (To record approve/correct verdicts you need the Verdict server, which reprocesses — re-run with --run.)"
fi

# --- 6. Report ---
echo
"$SCRIPT_DIR/summarize-run.py" "$TB_WARM" || true
echo
echo "Workbench   : http://localhost:8080/web/"
[[ $RUN -eq 1 ]] && echo "Verdict srv : http://localhost:8081  (approve/correct -> ground-truth/)"
echo "Logs        : $LOG_DIR/{verdict,harness}.log"
if [[ $OPEN_BROWSER -eq 1 ]]; then open "http://localhost:8080/web/" && echo "(opened in browser)"; fi
