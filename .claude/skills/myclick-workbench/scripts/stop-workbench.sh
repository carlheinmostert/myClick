#!/usr/bin/env bash
# Stop the workbench servers (Verdict :8081 + HTML harness :8080).
set -uo pipefail
LOG_DIR="${TMPDIR:-/tmp}/myclick-workbench"
killed=0
for port in 8080 8081; do
  pids="$(lsof -nP -iTCP:$port -sTCP:LISTEN -t 2>/dev/null || true)"
  if [[ -n "${pids:-}" ]]; then kill $pids 2>/dev/null || true; killed=1; fi
done
# Sweep the runner by name too, in case it bound a different port.
if pkill -f 'TestBenchRunner .* --server' 2>/dev/null; then killed=1; fi
rm -f "$LOG_DIR/verdict.pid" "$LOG_DIR/harness.pid" 2>/dev/null || true
[[ $killed -eq 1 ]] && echo "Stopped workbench servers." || echo "No workbench servers were running."
