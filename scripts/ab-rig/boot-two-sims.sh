#!/usr/bin/env bash
# Boot the two A-B rig simulators (device-truth law: iPhone 17 Pro sim), creating
# them on first run, and record their UDIDs to scripts/ab-rig/.sims.env for the
# driver + install.sh. Idempotent: re-running reuses existing devices.
set -euo pipefail
DEVICE_TYPE="${AB_DEVICE_TYPE:-iPhone 17 Pro}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HERE/.sims.env"

# Newest available iOS runtime identifier (e.g. com.apple.CoreSimulator.SimRuntime.iOS-18-0).
RUNTIME="$(xcrun simctl list runtimes --json \
  | python3 -c 'import json,sys; rs=[r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and "iOS" in r["name"]]; print(sorted(rs,key=lambda r:r["version"])[-1]["identifier"])')"

ensure_sim() {
  local name="$1" udid
  udid="$(xcrun simctl list devices --json \
    | python3 -c "import json,sys; d=json.load(sys.stdin)['devices']; print(next((x['udid'] for rs in d.values() for x in rs if x['name']=='$name'), ''))")"
  if [ -z "$udid" ]; then
    udid="$(xcrun simctl create "$name" "$DEVICE_TYPE" "$RUNTIME")"
    echo "created $name ($udid)" >&2
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true   # already-booted is fine
  echo "$udid"
}

A_UDID="$(ensure_sim ab-rig-A)"
B_UDID="$(ensure_sim ab-rig-B)"
open -a Simulator

cat > "$ENV_FILE" <<EOF
# Written by boot-two-sims.sh — machine-local, gitignored.
AB_SIM_A_UDID=$A_UDID
AB_SIM_B_UDID=$B_UDID
EOF
echo "Booted ab-rig-A=$A_UDID  ab-rig-B=$B_UDID"
echo "Wrote $ENV_FILE"
