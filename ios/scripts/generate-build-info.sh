#!/bin/sh
#
# generate-build-info.sh — stamp the build number from the git commit count.
#
# Writes the same number into two places, in one run, from one source:
#   1. ios/MyClick/BuildInfo.swift  (the on-screen "build N" readout)  — from the
#      committed BuildInfo.swift.template, replacing __BUILD_NUMBER__.
#   2. ios/MyClick/BuildNumber.xcconfig  (CURRENT_PROJECT_VERSION / CFBundleVersion)
#      — referenced by project.yml so the bundle version matches the on-screen number.
# Writing both from one source is necessary but NOT sufficient for them to agree in the
# built app: what makes that hold is WHEN this runs. See the note below.
#
# Runs in two situations:
#   - as XcodeGen's `preGenCommand` (ios/project.yml), i.e. on every `xcodegen generate`,
#     before the project is written. THIS is the load-bearing one. Xcode resolves xcconfig
#     files while building the build description — before any script phase runs — so
#     CURRENT_PROJECT_VERSION / CFBundleVersion is fixed from whatever is on disk at
#     generate time. Because MyClick.xcodeproj is git-ignored, `xcodegen generate` is the
#     mandatory gateway to every build, so stamping here is what keeps the bundle version
#     honest — locally and in CI, which regenerates with no prior stamp. (Fastlane also
#     invokes this script explicitly before `xcodegen generate`; that path was already
#     correct and is unchanged.)
#   - as an XcodeGen pre-build script phase, before the compile-sources phase, so
#     BuildInfo.swift stays current for incremental builds inside an already-generated
#     project. Note this phase canNOT move CFBundleVersion for the build it runs in —
#     xcodebuild read the xcconfig before the phase existed.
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
GENERATED_XCCONFIG="// GENERATED FILE — do not edit by hand, do not commit the churn.
// Written by ios/scripts/generate-build-info.sh. This file IS git-tracked (it must exist
// on a clean clone so xcodegen can validate the configFiles path), but its value is
// rewritten on every generate and build, so leave that change out of your commits.
//
// CFBundleVersion tracks the on-screen build number because the script runs as
// XcodeGen's preGenCommand — the stamp lands before xcodebuild reads this file. A
// pre-build script phase alone could not do that: Xcode resolves xcconfigs before any
// script phase runs.
CURRENT_PROJECT_VERSION = $BUILD_NUMBER"

if [ ! -f "$XCCONFIG_OUT" ] || [ "$GENERATED_XCCONFIG" != "$(cat "$XCCONFIG_OUT")" ]; then
    printf '%s\n' "$GENERATED_XCCONFIG" > "$XCCONFIG_OUT"
fi

echo "generate-build-info: stamped build number $BUILD_NUMBER"
