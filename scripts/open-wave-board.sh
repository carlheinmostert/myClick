#!/usr/bin/env bash
# Open the integration wave board (Status + Map) on a local server.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8792
BIND=127.0.0.1
PIDFILE="${TMPDIR:-/tmp}/myclick-wave-board-server.pid"
LOGFILE="${TMPDIR:-/tmp}/myclick-wave-board-server.log"

cd "$ROOT"

python3 scripts/build-wave-board.py >/dev/null || true

is_up() {
  # Require our health endpoint — a plain http.server on 8792 can serve the
  # Status HTML and look "up" while Map mode is dead.
  body="$(curl -sf --max-time 1 "http://${BIND}:${PORT}/api/health" 2>/dev/null || true)"
  [[ "$body" == *'"wave-board"'* ]]
}

free_port() {
  local pids
  pids="$(lsof -t -nP -iTCP:${PORT} -sTCP:LISTEN 2>/dev/null || true)"
  if [[ -n "$pids" ]]; then
    echo "Freeing port ${PORT} (pids: $pids)…"
    # shellcheck disable=SC2086
    kill $pids 2>/dev/null || true
    sleep 0.4
    pids="$(lsof -t -nP -iTCP:${PORT} -sTCP:LISTEN 2>/dev/null || true)"
    if [[ -n "$pids" ]]; then
      # shellcheck disable=SC2086
      kill -9 $pids 2>/dev/null || true
      sleep 0.2
    fi
  fi
}

if is_up; then
  echo "Wave board server already up on port ${PORT}."
else
  if [[ -f "$PIDFILE" ]]; then
    old="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "${old}" ]] && kill -0 "$old" 2>/dev/null; then
      kill "$old" 2>/dev/null || true
      sleep 0.3
    fi
    rm -f "$PIDFILE"
  fi
  free_port
  : >"$LOGFILE"
  nohup python3 scripts/wave_board_server.py --bind "$BIND" --port "$PORT" \
    >"$LOGFILE" 2>&1 &
  echo $! >"$PIDFILE"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if is_up; then break; fi
    sleep 0.2
  done
  if ! is_up; then
    echo "Server failed to start. See $LOGFILE" >&2
    tail -20 "$LOGFILE" >&2 || true
    exit 1
  fi
  echo "Started wave board server (pid $(cat "$PIDFILE"))."
fi

echo
echo "VIEW (Status):  http://${BIND}:${PORT}/wave-board-viewer.html"
echo "VIEW (Map):     http://${BIND}:${PORT}/wave-board-map.html#attention"
echo "file:// fallback: file://${ROOT}/docs/engineering/wave-board-viewer.html"
echo
echo "Log: $LOGFILE"
