#!/bin/zsh
set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stream-video-measurement-project.XXXXXX")"
DERIVED_DATA="$(mktemp -d "${TMPDIR:-/tmp}/stream-video-measurement-derived.XXXXXX")"
DESTINATION="${STREAM_MEASUREMENT_SIM_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5}"

cleanup() {
  rm -rf "$PROJECT_DIR" "$DERIVED_DATA"
}
trap cleanup EXIT

xcodegen generate \
  --spec "$HARNESS_ROOT/project.yml" \
  --project "$PROJECT_DIR" \
  --project-root "$HARNESS_ROOT"

HARNESS_REVISION="$(git -C "$HARNESS_ROOT" rev-parse --short HEAD 2>/dev/null || true)"
if [[ -n "$(git -C "$HARNESS_ROOT" status --short 2>/dev/null || true)" ]]; then
  HARNESS_REVISION="${HARNESS_REVISION}-dirty"
fi

xcodebuild test \
  -project "$PROJECT_DIR/StreamVideoMeasurement.xcodeproj" \
  -scheme StreamVideoMeasurement \
  -configuration Release \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" \
  HARNESS_GIT_REVISION="$HARNESS_REVISION" \
  CODE_SIGNING_ALLOWED=NO
