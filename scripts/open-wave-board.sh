#!/usr/bin/env bash
# Build embedded snapshot, ensure local server, print viewer URL for Cursor browser panel.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8792
DIR="$ROOT/docs/engineering"
URL="http://127.0.0.1:${PORT}/wave-board-viewer.html"

python3 "$ROOT/scripts/build-wave-board.py"

if ! lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  python3 -m http.server "$PORT" --directory "$DIR" >/dev/null 2>&1 &
  echo "$!" > "$ROOT/.wave-board-server.pid"
  sleep 0.3
fi

echo "$URL"
