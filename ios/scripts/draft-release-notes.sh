#!/bin/sh
#
# draft-release-notes.sh — the MACHINE DRAFT half of the release-notes gate.
#
# Reads the latest entry from ios/MyClick/Resources/releases.json (its version/build/sha),
# computes the unreleased delta git log <sha>..HEAD, runs it through the SHARED sanitization
# filter (ios/scripts/lib/changelog-filter.sh — feat/fix only, security denylist,
# Skip-Changelog:/User-Note: trailers), and emits a JSON "draft" object to stdout:
#
#   { "suggestedVersion", "build", "sha", "date", "suggestedSignificance", "new", "fixed" }
#
# This is the DETERMINISTIC bookend only. It has NO network, NO LLM, NO AI — the mechanical
# sanitised delta. At ship time (the /myclick-ci Mode 2 flow) Claude polishes these bullets
# into founder-voice copy and Carl approves; append-release.sh then commits the approved
# result. The AI is the middle of the sandwich, never in this script.
#
# suggestedVersion / suggestedSignificance are only SUGGESTIONS Carl overrides at the gate:
#   - suggestedVersion: bump the minor of the latest version (0.1 -> 0.2). A minor of 9 rolls
#     into the next major's .0 (0.9 -> 1.0) so the pre-1.0 line can graduate.
#   - suggestedSignificance: "minor" by default; "major" only when the bump crosses a major
#     boundary (the .0 of a new major line, e.g. 0.9 -> 1.0) — the "1.0 threshold".
#
# POSIX sh + python3 (used elsewhere in the repo for JSON; it does the escaping). No
# third-party tools. Guards exactly like generate-version-history.sh: a shallow clone or an
# absent git repo yields an EMPTY draft (new/fixed empty) and exits 0 — never fails.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
MYCLICK_DIR="$IOS_DIR/MyClick"
RELEASES_JSON="$MYCLICK_DIR/Resources/releases.json"

# Shared filter — sourced, never duplicated (same lib the pending generator uses).
. "$SCRIPT_DIR/lib/changelog-filter.sh"

# --- Latest ledger boundary (newest entry is first in releases.json) -----------
SINCE_VERSION="0.1"
SINCE_BUILD="1"
SINCE_SHA=""
if [ -f "$RELEASES_JSON" ]; then
    v=$(grep -m1 '"version"' "$RELEASES_JSON" 2>/dev/null | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/')
    b=$(grep -m1 '"build"' "$RELEASES_JSON" 2>/dev/null | sed -E 's/.*"build"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/')
    s=$(grep -m1 '"sha"' "$RELEASES_JSON" 2>/dev/null | sed -E 's/.*"sha"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/')
    [ -n "$v" ] && SINCE_VERSION="$v"
    case "$b" in ''|*[!0-9]*) : ;; *) SINCE_BUILD="$b" ;; esac
    [ -n "$s" ] && SINCE_SHA="$s"
fi

# --- Suggest the next version + significance from the latest ------------------
# Split MAJOR.MINOR (defaulting a missing minor to 0). Bump the minor; a minor of 9 rolls
# into the next major's .0. Significance is "major" only when the roll crosses a major line.
SUGGEST_MAJOR=$(printf '%s' "$SINCE_VERSION" | cut -d. -f1)
SUGGEST_MINOR=$(printf '%s' "$SINCE_VERSION" | cut -d. -f2)
case "$SUGGEST_MAJOR" in ''|*[!0-9]*) SUGGEST_MAJOR=0 ;; esac
case "$SUGGEST_MINOR" in ''|*[!0-9]*) SUGGEST_MINOR=0 ;; esac

if [ "$SUGGEST_MINOR" -ge 9 ]; then
    SUGGEST_VERSION="$((SUGGEST_MAJOR + 1)).0"
    SUGGEST_SIGNIFICANCE="major"
else
    SUGGEST_VERSION="${SUGGEST_MAJOR}.$((SUGGEST_MINOR + 1))"
    SUGGEST_SIGNIFICANCE="minor"
fi

# --- Current HEAD identity (build number = commit count; sha = HEAD) ----------
DATE=$(date +%F)
BUILD="$SINCE_BUILD"
HEAD_SHA=""

# --- Decide whether git can give us a trustworthy range ----------------------
# Same posture as generate-version-history.sh: not-a-repo or shallow => we cannot compute the
# delta; emit an EMPTY draft and exit 0. Never fail.
git_range="EMPTY"
if git -C "$IOS_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    is_shallow=$(git -C "$IOS_DIR" rev-parse --is-shallow-repository 2>/dev/null || echo "true")
    if [ "$is_shallow" != "true" ]; then
        count=$(git -C "$IOS_DIR" rev-list --count HEAD 2>/dev/null || echo "")
        case "$count" in ''|*[!0-9]*) : ;; *) BUILD="$count" ;; esac
        HEAD_SHA=$(git -C "$IOS_DIR" rev-parse HEAD 2>/dev/null || echo "")
        if [ -n "$SINCE_SHA" ] && git -C "$IOS_DIR" rev-parse --verify --quiet "${SINCE_SHA}^{commit}" >/dev/null 2>&1; then
            git_range="${SINCE_SHA}..HEAD"
        else
            back=$((BUILD - SINCE_BUILD))
            if [ "$back" -gt 0 ]; then
                git_range="HEAD~${back}..HEAD"
            else
                git_range="EMPTY"
            fi
        fi
    fi
fi

# --- Walk the range through the SHARED filter into two newline-separated lists -
NEW_LINES=""
FIXED_LINES=""
if [ "$git_range" != "EMPTY" ]; then
    while IFS='	' read -r group text; do
        [ -z "$group" ] && continue
        # Newline-SEPARATED accumulation: prefix each item with a newline so multiple lines
        # never concatenate onto one. A leading blank line is harmless — python drops blanks.
        if [ "$group" = "new" ]; then
            NEW_LINES=$(printf '%s\n%s' "$NEW_LINES" "$text")
        else
            FIXED_LINES=$(printf '%s\n%s' "$FIXED_LINES" "$text")
        fi
    done <<EOF
$(changelog_filter_range "$IOS_DIR" "$git_range")
EOF
fi

# --- Emit the JSON draft (python3 does the escaping; the lists arrive on stdin) -
# Newline-delimited NEW_LINES / FIXED_LINES are handed to python3, which splits, drops blanks,
# and assembles a valid JSON object. No shell-side JSON string building (escaping is python3's).
printf 'NEW\n%s\nFIXED\n%s\n' "$NEW_LINES" "$FIXED_LINES" | python3 -c '
import sys, json
raw = sys.stdin.read().split("\n")
# Sections are introduced by the bare markers NEW and FIXED (see the printf above).
new, fixed, bucket = [], [], None
for line in raw:
    if line == "NEW":
        bucket = new; continue
    if line == "FIXED":
        bucket = fixed; continue
    if bucket is not None and line.strip():
        bucket.append(line)
draft = {
    "suggestedVersion": sys.argv[1],
    "build": int(sys.argv[2]),
    "sha": sys.argv[3],
    "date": sys.argv[4],
    "suggestedSignificance": sys.argv[5],
    "new": new,
    "fixed": fixed,
}
print(json.dumps(draft, indent=2, ensure_ascii=False))
' "$SUGGEST_VERSION" "$BUILD" "$HEAD_SHA" "$DATE" "$SUGGEST_SIGNIFICANCE"

exit 0
