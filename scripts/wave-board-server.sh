#!/usr/bin/env bash
# Persistent wave board HTTP server via macOS launchd (user LaunchAgent).
# Serves docs/engineering on 127.0.0.1:8792 for live JSON refresh in the viewer.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8792
LABEL="com.myclick.wave-board"
PLIST_DEST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
DIR="${ROOT}/docs/engineering"
LOG_FILE="${ROOT}/.wave-board-server.log"
URL="http://127.0.0.1:${PORT}/wave-board-viewer.html"
DOMAIN="gui/$(id -u)"

health_check() {
  curl -sf --max-time 2 "$URL" 2>/dev/null | grep -q 'Integration wave board'
}

is_launchd_loaded() {
  launchctl print "${DOMAIN}/${LABEL}" &>/dev/null
}

write_plist() {
  mkdir -p "$(dirname "$PLIST_DEST")"
  cat >"$PLIST_DEST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>-m</string>
    <string>http.server</string>
    <string>${PORT}</string>
    <string>--bind</string>
    <string>127.0.0.1</string>
    <string>--directory</string>
    <string>${DIR}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>StandardOutPath</key>
  <string>${LOG_FILE}</string>
  <key>StandardErrorPath</key>
  <string>${LOG_FILE}</string>
  <key>WorkingDirectory</key>
  <string>${DIR}</string>
</dict>
</plist>
EOF
}

cmd_install() {
  write_plist
  launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
  launchctl bootstrap "$DOMAIN" "$PLIST_DEST"
  echo "Installed launchd agent → ${PLIST_DEST}"
  cmd_status
}

cmd_uninstall() {
  launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
  rm -f "$PLIST_DEST"
  echo "Uninstalled ${LABEL}"
}

cmd_start() {
  if [[ ! -f "$PLIST_DEST" ]]; then
    cmd_install
    return $?
  fi
  if is_launchd_loaded; then
    launchctl kickstart -k "${DOMAIN}/${LABEL}" 2>/dev/null || true
  else
    launchctl bootstrap "$DOMAIN" "$PLIST_DEST"
  fi
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    sleep 0.25
    if health_check; then
      echo "Wave board server OK → ${URL}"
      return 0
    fi
  done
  echo "ERROR: Server did not become healthy. See ${LOG_FILE}" >&2
  return 1
}

cmd_stop() {
  if is_launchd_loaded; then
    launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
  fi
  echo "Stopped ${LABEL}"
}

cmd_status() {
  echo "Label:    ${LABEL}"
  echo "Plist:    ${PLIST_DEST}"
  echo "Repo:     ${ROOT}"
  echo "Port:     ${PORT}"
  if is_launchd_loaded; then
    echo "Launchd:  loaded"
  else
    echo "Launchd:  not loaded"
  fi
  if lsof -nP -iTCP:"${PORT}" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Port:     listening"
  else
    echo "Port:     not listening"
  fi
  if health_check; then
    echo "Health:   OK"
    echo "URL:      ${URL}"
  else
    echo "Health:   FAIL (viewer still works via embedded snapshot / file://)"
  fi
}

case "${1:-status}" in
  install) cmd_install ;;
  uninstall) cmd_uninstall ;;
  start) cmd_start ;;
  stop) cmd_stop ;;
  status) cmd_status ;;
  *)
    echo "Usage: $0 {install|uninstall|start|stop|status}" >&2
    exit 1
    ;;
esac
