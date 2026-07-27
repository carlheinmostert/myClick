#!/usr/bin/env bash
# Sync the enrolled roster (names + face templates) from the phone into the test
# bench. Run whenever people have been enrolled/renamed on the device.
# roster.json holds REAL biometrics + names — it is gitignored, never committed.
set -euo pipefail
DEVICE="${1:-iPhone CHM}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$REPO/ios/testbench/fixtures/roster.json"
xcrun devicectl device copy from \
  --device "$DEVICE" \
  --domain-type appDataContainer \
  --domain-identifier camera.myclick.ios \
  --source "Library/Application Support/roster.json" \
  --destination "$DEST"
echo "Synced roster -> $DEST"
# `captures`, not `templates` — the exported shape is [EnrolledPerson] with id / name / captures
# (verified against a live export). The old key raised KeyError here, AFTER the copy had already
# landed, so a SUCCESSFUL sync exited non-zero under `set -euo pipefail`.
python3 -c "import json;d=json.load(open('$DEST'));print('people:',len(d));[print('  -',p['name'],f\"({len(p['captures'])} poses)\") for p in d]"
