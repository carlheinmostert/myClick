#!/usr/bin/env bash
# Build embedded snapshot, ensure local server, print viewer URL for Cursor browser panel.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8792
DIR="$ROOT/docs/engineering"
URL="http://127.0.0.1:${PORT}/wave-board-viewer.html"
PID_FILE="$ROOT/.wave-board-server.pid"
LOG_FILE="$ROOT/.wave-board-server.log"

health_check() {
  curl -sf --max-time 2 "$URL" 2>/dev/null | grep -q 'Integration wave board'
}

stop_our_server() {
  if [[ -f "$PID_FILE" ]]; then
    local pid
    pid="$(cat "$PID_FILE")"
    if kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      sleep 0.2
    fi
    rm -f "$PID_FILE"
  fi
}

start_server() {
  nohup python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIR" \
    >>"$LOG_FILE" 2>&1 &
  echo "$!" > "$PID_FILE"
  disown 2>/dev/null || true
}

python3 "$ROOT/scripts/build-wave-board.py"

if health_check; then
  echo "$URL"
  exit 0
fi

if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port $PORT in use but wave board not responding — restarting our server." >&2
  stop_our_server
  if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "ERROR: Port $PORT is held by another process. Stop it or change PORT in this script." >&2
    exit 1
  fi
fi

start_server
for _ in 1 2 3 4 5 6 7 8 9 10; do
  sleep 0.25
  if health_check; then
    echo "$URL"
    exit 0
  fi
done

echo "ERROR: Wave board server failed to start at $URL" >&2
echo "See $LOG_FILE" >&2
exit 1
