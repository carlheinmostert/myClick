#!/usr/bin/env bash
# Build embedded snapshot, ensure local server, print viewer URLs for Cursor Simple Browser.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8792
DIR="$ROOT/docs/engineering"
HTML="${DIR}/wave-board-viewer.html"
HTTP_URL="http://127.0.0.1:${PORT}/wave-board-viewer.html"
FILE_URL="file://${HTML}"

python3 "$ROOT/scripts/build-wave-board.py"

# Primary: file URL always shows the board (embedded snapshot). Server is optional (live JSON).
echo "VIEW (reliable, no server): ${FILE_URL}"
echo "LIVE JSON (auto-refresh):   ${HTTP_URL}"

# Prefer launchd — survives Cursor terminal sessions; nohup-only processes get SIGKILL (exit 137).
if "$ROOT/scripts/wave-board-server.sh" start >/dev/null 2>&1; then
  exit 0
fi

# Fallback: one-shot daemon if launchd unavailable (e.g. first run before install).
PID_FILE="$ROOT/.wave-board-server.pid"
LOG_FILE="$ROOT/.wave-board-server.log"

health_check() {
  curl -sf --max-time 2 "$HTTP_URL" 2>/dev/null | grep -q 'Integration wave board'
}

if health_check; then
  exit 0
fi

if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port $PORT in use but wave board not responding." >&2
  echo "Run: ./scripts/wave-board-server.sh status" >&2
  exit 1
fi

nohup python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIR" \
  >>"$LOG_FILE" 2>&1 &
echo "$!" >"$PID_FILE"
disown 2>/dev/null || true

for _ in 1 2 3 4 5 6 7 8; do
  sleep 0.25
  if health_check; then
    echo "Ephemeral server started (install launchd for persistence):" >&2
    echo "  ./scripts/wave-board-server.sh install" >&2
    exit 0
  fi
done

echo "WARNING: Live server unavailable — open the VIEW (file) URL above; data is embedded." >&2
exit 0
