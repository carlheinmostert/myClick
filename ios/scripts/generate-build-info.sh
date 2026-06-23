#!/bin/sh
#
# generate-build-info.sh — stamp the build number from the git commit count.
#
# Writes the same number into two places so they can never drift:
#   1. ios/MyClick/BuildInfo.swift  (the on-screen "build N" readout)  — from the
#      committed BuildInfo.swift.template, replacing __BUILD_NUMBER__.
#   2. ios/MyClick/BuildNumber.xcconfig  (CURRENT_PROJECT_VERSION / CFBundleVersion)
#      — referenced by project.yml so the bundle version matches the on-screen number.
#
# Runs in two situations:
#   - as an XcodeGen pre-build script phase, before the compile-sources phase, so the
#     generated Swift file is current for every build; and
#   - standalone (invoked from the build/regenerate flow) before `xcodegen generate`,
#     so the generated files exist when the project is (re)generated.
#
# No third-party tools. POSIX sh. Robust to:
#   - a worktree (uses `git -C` against this script's own repo dir),
#   - a shallow CI clone (commit count would undercount → guard + fallback so the build
#     never fails; the fallback build number is clearly distinguishable, not a silent 0),
#   - not being inside a git repo at all (fallback, never error out).

set -eu

# Resolve directories relative to this script, not the caller's CWD.
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
MYCLICK_DIR="$IOS_DIR/MyClick"

TEMPLATE="$MYCLICK_DIR/BuildInfo.swift.template"
SWIFT_OUT="$MYCLICK_DIR/BuildInfo.swift"
XCCONFIG_OUT="$MYCLICK_DIR/BuildNumber.xcconfig"

# Fallback used when the commit count cannot be trusted (shallow clone, no repo).
# 1 keeps it a valid, monotonic-looking integer while being obviously not a real
# 200+ count, so a wrong number on a misconfigured CI checkout is noticeable rather
# than silently shipping 0.
FALLBACK_NUMBER=1

# Echo the commit count, or empty string when git can't be read (so the caller can
# decide whether to fall back or preserve already-stamped files).
derive_number() {
    if ! git -C "$IOS_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        echo ""; return                       # not a git repo / git not reachable
    fi
    is_shallow=$(git -C "$IOS_DIR" rev-parse --is-shallow-repository 2>/dev/null || echo "true")
    if [ "$is_shallow" = "true" ]; then
        echo ""; return                       # shallow clone → count is wrong
    fi
    count=$(git -C "$IOS_DIR" rev-list --count HEAD 2>/dev/null || echo "")
    case "$count" in
        ''|*[!0-9]*) echo "" ;;               # empty or non-numeric → couldn't determine
        *)           echo "$count" ;;
    esac
}

RAW=$(derive_number)
if [ -z "$RAW" ]; then
    # Couldn't read git here — e.g. xcodebuild's SANDBOXED script phase (which can't
    # reach .git) or a shallow CI clone. Never clobber an already-stamped value: the
    # lane / regenerate step stamps these files where git IS available (the real count),
    # so if they already exist, keep them. Only write the fallback when nothing exists.
    if [ -f "$SWIFT_OUT" ] && [ -f "$XCCONFIG_OUT" ]; then
        echo "generate-build-info: git unavailable here; preserving existing stamped files"
        exit 0
    fi
    BUILD_NUMBER=$FALLBACK_NUMBER
else
    BUILD_NUMBER=$RAW
fi

# --- BuildInfo.swift (on-screen readout) ---------------------------------------
if [ ! -f "$TEMPLATE" ]; then
    echo "error: build-info template missing at $TEMPLATE" >&2
    exit 1
fi

GENERATED_SWIFT=$(sed "s/__BUILD_NUMBER__/$BUILD_NUMBER/g" "$TEMPLATE")

# Only rewrite when the content changed, so we don't force a recompile every build.
if [ ! -f "$SWIFT_OUT" ] || [ "$GENERATED_SWIFT" != "$(cat "$SWIFT_OUT")" ]; then
    printf '%s\n' "$GENERATED_SWIFT" > "$SWIFT_OUT"
fi

# --- BuildNumber.xcconfig (CURRENT_PROJECT_VERSION / CFBundleVersion) -----------
GENERATED_XCCONFIG="// GENERATED FILE — do not edit, do not commit.
// Written by ios/scripts/generate-build-info.sh; keeps CFBundleVersion in lock-step
// with the on-screen build number (both derive from the git commit count).
CURRENT_PROJECT_VERSION = $BUILD_NUMBER"

if [ ! -f "$XCCONFIG_OUT" ] || [ "$GENERATED_XCCONFIG" != "$(cat "$XCCONFIG_OUT")" ]; then
    printf '%s\n' "$GENERATED_XCCONFIG" > "$XCCONFIG_OUT"
fi

echo "generate-build-info: stamped build number $BUILD_NUMBER"
