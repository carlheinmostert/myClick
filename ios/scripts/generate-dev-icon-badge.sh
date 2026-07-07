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
# Uses overlay-dev-icon-badge.swift (AppKit, no pip deps).
#
# Deploy subagents: every Debug device/archive build runs this automatically — do
# not hand-edit AppIcon-Dev PNGs; the home-screen badge always matches CFBundleVersion.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
XCCONFIG="$IOS_DIR/MyClick/BuildNumber.xcconfig"
STAMP_FILE="$IOS_DIR/.generated/dev-icon-badge-stamp"
SWIFT="$SCRIPT_DIR/overlay-dev-icon-badge.swift"
BASE_ICON="$IOS_DIR/MyClick/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
APP_ICON_OUT="$IOS_DIR/MyClick/Assets.xcassets/AppIcon-Dev.appiconset/icon-1024.png"
BRAND_ICON_OUT="$IOS_DIR/StreamLiveActivityExtension/Assets.xcassets/BrandIcon-Dev.imageset/brand-icon-dev-1024.png"
BRAND_ICON_LA_OUT="$IOS_DIR/StreamLiveActivityExtension/Resources/BrandIcon-Dev-120.png"
BRAND_ICON_PROD_LA_OUT="$IOS_DIR/StreamLiveActivityExtension/Resources/BrandIcon-120.png"
PROD_ICON="$IOS_DIR/StreamLiveActivityExtension/Assets.xcassets/BrandIcon.imageset/brand-icon-1024.png"

mkdir -p "$(dirname "$BRAND_ICON_LA_OUT")"

# Release / TestFlight uses the production AppIcon — no dev badge work.
# Debug and ReleaseDev are the two .dev flavours that use AppIcon-Dev; both must
# generate the badged icon. Release/TestFlight-prod uses the production AppIcon and
# skips this. (ReleaseDev is the dev-flavour archive uploaded to the dev TestFlight —
# without this it ships an empty AppIcon-Dev and altool rejects it: "Missing required
# icon file" / "CFBundleIconName is missing".)
case "${CONFIGURATION:-Debug}" in
    Debug|ReleaseDev) ;;
    *)
        echo "generate-dev-icon-badge: skip (${CONFIGURATION:-unknown} is not a .dev flavour)"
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

if [ ! -f "$BASE_ICON" ]; then
    echo "error: missing base icon at $BASE_ICON (run generate-app-icon.py first)" >&2
    exit 1
fi

BUILD_NUMBER=$(sed -n 's/^CURRENT_PROJECT_VERSION *= *//p' "$XCCONFIG" | tr -d '[:space:]')
case "$BUILD_NUMBER" in
    ''|*[!0-9]*)
        echo "error: could not read CURRENT_PROJECT_VERSION from $XCCONFIG" >&2
        exit 1
        ;;
esac

if [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$BUILD_NUMBER" ] \
    && [ -f "$BRAND_ICON_LA_OUT" ] && [ -f "$BRAND_ICON_PROD_LA_OUT" ]; then
    echo "generate-dev-icon-badge: unchanged (build $BUILD_NUMBER)"
    exit 0
fi

mkdir -p "$(dirname "$STAMP_FILE")"
xcrun --sdk macosx swift "$SWIFT" "$BASE_ICON" "$BUILD_NUMBER" "$APP_ICON_OUT" "$BRAND_ICON_OUT" "$BRAND_ICON_LA_OUT"

# Production LA icon — resize committed master once per build (no badge).
mkdir -p "$(dirname "$BRAND_ICON_PROD_LA_OUT")"
sips -z 120 120 "$PROD_ICON" --out "$BRAND_ICON_PROD_LA_OUT" >/dev/null

printf '%s\n' "$BUILD_NUMBER" > "$STAMP_FILE"
echo "generate-dev-icon-badge: stamped build $BUILD_NUMBER"
