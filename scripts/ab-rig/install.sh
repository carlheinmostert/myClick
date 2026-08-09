#!/usr/bin/env bash
# Install the debug .app on BOTH A-B rig simulators.
# Usage: scripts/ab-rig/install.sh /path/to/MyClick.app
# Sources scripts/ab-rig/.sims.env (written by boot-two-sims.sh) for the UDIDs.
set -euo pipefail
APP_PATH="${1:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HERE/.sims.env"

[ -n "$APP_PATH" ] || { echo "usage: install.sh /path/to/MyClick.app" >&2; exit 1; }
[ -d "$APP_PATH" ] || { echo "install.sh: no app bundle at $APP_PATH" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "install.sh: $ENV_FILE missing — run boot-two-sims.sh first" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENV_FILE"
: "${AB_SIM_A_UDID:?missing AB_SIM_A_UDID in .sims.env}"
: "${AB_SIM_B_UDID:?missing AB_SIM_B_UDID in .sims.env}"

for udid in "$AB_SIM_A_UDID" "$AB_SIM_B_UDID"; do
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || xcrun simctl boot "$udid" || true
  xcrun simctl install "$udid" "$APP_PATH"
  echo "installed on $udid"
done
echo "install.sh: done on both rig sims."
