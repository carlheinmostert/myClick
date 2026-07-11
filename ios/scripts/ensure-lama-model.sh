#!/bin/zsh
# Ensure ios/MyClick/Models/LaMa512.mlmodelc (or .mlpackage) exists for device builds.
#
# The ~196 MB fp32 Big-LaMa Core ML model is gitignored and does not travel with
# new worktrees. Production Remove People needs it in the app bundle; without it
# PersonRemover refuses (no gray StubInpainter silhouette).
#
# Usage (from repo root or ios/):
#   ./ios/scripts/ensure-lama-model.sh
#   MYCLICK_LAMA_SOURCE=/path/to/LaMa512.mlmodelc ./ios/scripts/ensure-lama-model.sh
#
# Exit 0 when the model is present (already or after copy). Exit 1 with restore
# steps when nothing can be found — so a device-packaging preflight can fail loud.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
IOS_DIR="${SCRIPT_DIR:h}"
DEST_DIR="$IOS_DIR/MyClick/Models"
DEST_C="$DEST_DIR/LaMa512.mlmodelc"
DEST_P="$DEST_DIR/LaMa512.mlpackage"

has_model() {
  [[ -d "$DEST_C" && -f "$DEST_C/coremldata.bin" ]] || [[ -d "$DEST_P" ]]
}

if has_model; then
  echo "ensure-lama-model: OK — $( [[ -d "$DEST_C" ]] && echo "$DEST_C" || echo "$DEST_P" )"
  exit 0
fi

# Explicit override, then sibling worktrees Carl commonly has.
candidates=()
if [[ -n "${MYCLICK_LAMA_SOURCE:-}" ]]; then
  candidates+=("${MYCLICK_LAMA_SOURCE}")
fi
candidates+=(
  "/Users/chm/dev/WT_General2/ios/MyClick/Models/LaMa512.mlmodelc"
  "/Users/chm/dev/WT_General2/ios/MyClick/Models/LaMa512.mlpackage"
  "/Users/chm/dev/myClick/ios/MyClick/Models/LaMa512.mlmodelc"
  "/Users/chm/dev/myClick/ios/MyClick/Models/LaMa512.mlpackage"
)

# Any sibling */ios/MyClick/Models/LaMa512.mlmodelc under /Users/chm/dev
for d in /Users/chm/dev/*/ios/MyClick/Models/LaMa512.mlmodelc(N) \
         /Users/chm/dev/*/ios/MyClick/Models/LaMa512.mlpackage(N); do
  candidates+=("$d")
done

mkdir -p "$DEST_DIR"
for src in "${candidates[@]}"; do
  [[ -e "$src" ]] || continue
  if [[ -d "$src" && "${src:t}" == "LaMa512.mlmodelc" && -f "$src/coremldata.bin" ]]; then
    echo "ensure-lama-model: copying $src → $DEST_C"
    rsync -a --delete "$src/" "$DEST_C/"
    has_model && { echo "ensure-lama-model: restored"; exit 0; }
  elif [[ -d "$src" && "${src:t}" == "LaMa512.mlpackage" ]]; then
    echo "ensure-lama-model: copying $src → $DEST_P"
    rsync -a --delete "$src/" "$DEST_P/"
    has_model && { echo "ensure-lama-model: restored"; exit 0; }
  fi
done

cat >&2 <<'EOF'
ensure-lama-model: FATAL — LaMa512 not found on this machine.

Remove People needs ios/MyClick/Models/LaMa512.mlmodelc (~196 MB, gitignored).

Restore options:
  1. Copy from a worktree that already has it (Carl's known good path):
       rsync -a /Users/chm/dev/WT_General2/ios/MyClick/Models/LaMa512.mlmodelc/ \
         ios/MyClick/Models/LaMa512.mlmodelc/
  2. Point MYCLICK_LAMA_SOURCE at any LaMa512.mlmodelc directory and re-run.
  3. Rebuild from TorchScript via ios/testbench/scripts/convert-lama.sh
     (see ios/MyClick/Models/README.md).

Then: cd ios && xcodegen generate
EOF
exit 1
