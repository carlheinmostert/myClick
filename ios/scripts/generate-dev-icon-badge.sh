#!/bin/sh
#
# generate-dev-icon-badge.sh — stamp the dev app icon with CFBundleVersion.
#
# Debug (.dev) installs use AppIcon-Dev on the home screen and BrandIcon-Dev in the
# Live Activity extension. Both show the git commit count in the red banner (replacing
# the old static "DEV" text) so Carl can tell device builds apart at a glance.
#
# Invoked as an Xcode pre-build script on MyClick and StreamLiveActivityExtension
# (the extension compiles before the app, so both targets run this). Also safe to
# run standalone before `xcodegen generate` / deploy subagents.
#
# Depends on generate-build-info.sh having stamped MyClick/BuildNumber.xcconfig.
# Requires: python3 + numpy + Pillow (same as generate-app-icon.py).
#
# Deploy subagents: every Debug device/archive build runs this automatically — do
# not hand-edit AppIcon-Dev PNGs; the home-screen badge always matches CFBundleVersion.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
XCCONFIG="$IOS_DIR/MyClick/BuildNumber.xcconfig"
STAMP_FILE="$IOS_DIR/.generated/dev-icon-badge-stamp"
PYTHON="$SCRIPT_DIR/generate-app-icon.py"

# Release / TestFlight uses the production AppIcon — no dev badge work.
case "${CONFIGURATION:-Debug}" in
    Debug) ;;
    *)
        echo "generate-dev-icon-badge: skip (${CONFIGURATION:-unknown} is not Debug)"
        exit 0
        ;;
esac

# Ensure BuildNumber.xcconfig exists (generate-build-info may have been skipped in sandbox).
if [ ! -f "$XCCONFIG" ]; then
    "$SCRIPT_DIR/generate-build-info.sh"
fi

if [ ! -f "$XCCONFIG" ]; then
    echo "error: missing $XCCONFIG — run generate-build-info.sh first" >&2
    exit 1
fi

BUILD_NUMBER=$(sed -n 's/^CURRENT_PROJECT_VERSION *= *//p' "$XCCONFIG" | tr -d '[:space:]')
case "$BUILD_NUMBER" in
    ''|*[!0-9]*)
        echo "error: could not read CURRENT_PROJECT_VERSION from $XCCONFIG" >&2
        exit 1
        ;;
esac

if [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$BUILD_NUMBER" ]; then
    echo "generate-dev-icon-badge: unchanged (build $BUILD_NUMBER)"
    exit 0
fi

if ! python3 -c "import numpy, PIL" 2>/dev/null; then
    echo "error: python3 with numpy and Pillow required for dev icon badge" >&2
    echo "       pip3 install numpy pillow" >&2
    exit 1
fi

mkdir -p "$(dirname "$STAMP_FILE")"
python3 "$PYTHON" --dev-badge "$BUILD_NUMBER"
printf '%s\n' "$BUILD_NUMBER" > "$STAMP_FILE"
echo "generate-dev-icon-badge: stamped build $BUILD_NUMBER"
