#!/bin/sh
#
# generate-version-history.sh — stamp the "Coming in the next version" pending delta.
#
# Writes ios/MyClick/PendingChanges.swift from the committed PendingChanges.swift.template,
# summarising the unreleased feat/fix commits since the latest ledger entry in
# ios/MyClick/Resources/releases.json. Mechanical, OFFLINE, no network, no AI — the same
# proven pattern as generate-build-info.sh. The filter IS the sanitization guarantee (there
# is no human in this loop): only Conventional-Commit feat/fix subjects are eligible, a
# security keyword denylist drops anything sensitive even if it is a fix, a Skip-Changelog:
# trailer force-excludes, and a User-Note: trailer overrides the visible line verbatim.
#
# Runs in two situations (exactly like generate-build-info.sh):
#   - as an XcodeGen pre-build script phase, before the compile-sources phase; and
#   - standalone before `xcodegen generate`, so the generated file exists when the project
#     is (re)generated.
#
# No third-party tools. POSIX sh. Robust to:
#   - a worktree (uses `git -C` against this script's own repo dir),
#   - a shallow CI clone (commit count / range would be wrong -> empty pending, never fail),
#   - not being inside a git repo at all (preserve any existing file, else empty).
# It ALWAYS exits 0: a changelog delta must never fail a build.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
MYCLICK_DIR="$IOS_DIR/MyClick"

TEMPLATE="$MYCLICK_DIR/PendingChanges.swift.template"
SWIFT_OUT="$MYCLICK_DIR/PendingChanges.swift"
RELEASES_JSON="$MYCLICK_DIR/Resources/releases.json"

if [ ! -f "$TEMPLATE" ]; then
    echo "error: pending-changes template missing at $TEMPLATE" >&2
    exit 1
fi

# --- Latest ledger boundary (newest entry is first in releases.json) -----------
# Parsed with grep -m1 (first match) rather than a JSON tool — the file is ours and
# newest-first by contract, so the first version/build/sha are the latest release's.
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

# The security keyword denylist (case-insensitive, whole-word). Drops a commit REGARDLESS of
# type when it matches the subject/scope or the final visible text — the sanitization floor.
DENYLIST='security|crypto|cve|exploit|vuln|leak|key|secret|token|passkey|enclave|biometric'

is_denied() { printf '%s' "$1" | grep -iwqE "($DENYLIST)"; }

# Escape a string for embedding inside a Swift "..." literal (backslash then doublequote).
swift_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

# --- Decide whether git can give us a trustworthy range ------------------------
# Same posture as generate-build-info.sh: not-a-repo or shallow => we cannot compute the
# delta; PRESERVE an existing stamped file (the regenerate step wrote a good one where git
# was readable) and otherwise fall back to an empty pending set. Never fail.
git_range=""
git_usable=0
if git -C "$IOS_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    is_shallow=$(git -C "$IOS_DIR" rev-parse --is-shallow-repository 2>/dev/null || echo "true")
    if [ "$is_shallow" != "true" ]; then
        # Prefer the recorded boundary SHA (deterministic, rebase-proof); fall back to a
        # commit-count walk back from HEAD when no SHA is recorded.
        if [ -n "$SINCE_SHA" ] && git -C "$IOS_DIR" rev-parse --verify --quiet "${SINCE_SHA}^{commit}" >/dev/null 2>&1; then
            git_range="${SINCE_SHA}..HEAD"
            git_usable=1
        else
            count=$(git -C "$IOS_DIR" rev-list --count HEAD 2>/dev/null || echo "")
            case "$count" in
                ''|*[!0-9]*) : ;;
                *)
                    back=$((count - SINCE_BUILD))
                    if [ "$back" -gt 0 ]; then
                        git_range="HEAD~${back}..HEAD"
                    else
                        git_range="EMPTY"   # boundary is HEAD or ahead of it => nothing pending
                    fi
                    git_usable=1
                    ;;
            esac
        fi
    fi
fi

if [ "$git_usable" -eq 0 ]; then
    if [ -f "$SWIFT_OUT" ]; then
        echo "generate-version-history: git unusable (absent/shallow); preserving existing PendingChanges.swift"
        exit 0
    fi
    # No file at all yet: write an empty pending bootstrap so the build has the symbol.
    git_range="EMPTY"
fi

# --- Walk the commits in range and apply the filter ----------------------------
NEW_LIST=""
FIXED_LIST=""

append_literal() {
    # $1 = current accumulated literal string, $2 = new escaped text ; echoes the new value.
    if [ -z "$1" ]; then
        printf '"%s"' "$2"
    else
        printf '%s, "%s"' "$1" "$2"
    fi
}

if [ "$git_range" != "EMPTY" ]; then
    hashes=$(git -C "$IOS_DIR" log --format=%H "$git_range" 2>/dev/null || echo "")
    for h in $hashes; do
        subject=$(git -C "$IOS_DIR" show -s --format=%s "$h" 2>/dev/null || echo "")
        body=$(git -C "$IOS_DIR" show -s --format=%b "$h" 2>/dev/null || echo "")

        # Eligible only if the subject is a Conventional-Commit feat/fix.
        echo "$subject" | grep -Eq '^(feat|fix)(\([^)]*\))?!?:' || continue

        # Skip-Changelog: trailer anywhere in the body force-excludes.
        echo "$body" | grep -qiE '^[[:space:]]*Skip-Changelog:' && continue

        type=$(echo "$subject" | sed -E 's/^(feat|fix).*/\1/')

        # User-Note: <text> trailer overrides the visible line verbatim.
        note=$(echo "$body" | grep -iE '^[[:space:]]*User-Note:' | head -1 | sed -E 's/^[[:space:]]*[Uu]ser-[Nn]ote:[[:space:]]*//')

        if [ -n "$note" ]; then
            text="$note"
        else
            # Strip the type(scope)!: prefix, drop trailing issue refs, sentence-case, add a period.
            text=$(printf '%s' "$subject" | sed -E 's/^(feat|fix)(\([^)]*\))?!?:[[:space:]]*//')
            text=$(printf '%s' "$text" | sed -E 's/[[:space:]]*\(#[0-9]+\)[[:space:]]*$//; s/[[:space:]]*#[0-9]+[[:space:]]*$//')
            first=$(printf '%s' "$text" | cut -c1 | tr '[:lower:]' '[:upper:]')
            rest=$(printf '%s' "$text" | cut -c2-)
            text=$(printf '%s%s' "$first" "$rest")
            case "$text" in
                *.|*!|*\?) : ;;
                '') : ;;
                *) text="${text}." ;;
            esac
        fi

        # Denylist: drop if the subject OR the final visible text mentions anything sensitive.
        if is_denied "$subject" || is_denied "$text"; then
            continue
        fi
        [ -z "$text" ] && continue

        esc=$(swift_escape "$text")
        if [ "$type" = "feat" ]; then
            NEW_LIST=$(append_literal "$NEW_LIST" "$esc")
        else
            FIXED_LIST=$(append_literal "$FIXED_LIST" "$esc")
        fi
    done
fi

if [ -z "$NEW_LIST" ]; then NEW_ARRAY="[]"; else NEW_ARRAY="[$NEW_LIST]"; fi
if [ -z "$FIXED_LIST" ]; then FIXED_ARRAY="[]"; else FIXED_ARRAY="[$FIXED_LIST]"; fi

# --- Emit the Swift file from the template (literal substitution) --------------
# awk gsub replacement treats & and \ specially, so escape them in the dynamic values first.
esc_repl() { printf '%s' "$1" | sed -e 's/[\\&]/\\&/g'; }

GENERATED_SWIFT=$(awk \
    -v sv="$(esc_repl "$SINCE_VERSION")" \
    -v sb="$(esc_repl "$SINCE_BUILD")" \
    -v na="$(esc_repl "$NEW_ARRAY")" \
    -v fa="$(esc_repl "$FIXED_ARRAY")" '
{
    gsub(/__SINCE_VERSION__/, sv)
    gsub(/__SINCE_BUILD__/, sb)
    gsub(/__NEW_ARRAY__/, na)
    gsub(/__FIXED_ARRAY__/, fa)
    print
}' "$TEMPLATE")

# Only rewrite when the content changed, so we don't force a recompile every build.
if [ ! -f "$SWIFT_OUT" ] || [ "$GENERATED_SWIFT" != "$(cat "$SWIFT_OUT")" ]; then
    printf '%s\n' "$GENERATED_SWIFT" > "$SWIFT_OUT"
    echo "generate-version-history: stamped pending delta (new=$NEW_ARRAY fixed=$FIXED_ARRAY)"
else
    echo "generate-version-history: pending delta unchanged"
fi

exit 0
