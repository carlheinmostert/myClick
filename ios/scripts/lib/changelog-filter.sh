# shellcheck shell=sh
#
# changelog-filter.sh — the shared, sourced sanitization filter for the version-history
# pipeline. Both generate-version-history.sh (the dev-only "Coming next" pending card) and
# draft-release-notes.sh (the release-gate draft) source this file so the filter contract
# lives in exactly ONE place and can never drift between the two consumers.
#
# Mechanical, OFFLINE, no network, no AI — the filter IS the sanitization guarantee (there
# is no human in this loop). Only Conventional-Commit feat/fix subjects are eligible; a
# security keyword denylist drops anything sensitive even if it is a fix; a Skip-Changelog:
# trailer force-excludes; a User-Note: trailer overrides the visible line verbatim.
#
# POSIX sh. No third-party tools. Source it, do not execute it:
#     . "$SCRIPT_DIR/lib/changelog-filter.sh"
#
# It exposes:
#   CHANGELOG_DENYLIST                 the pipe-separated denylist pattern
#   changelog_is_denied TEXT           true (exit 0) if TEXT hits the denylist
#   changelog_filter_range REPO RANGE  emit one "<group>\t<text>" record per surviving
#                                      commit, where <group> is "new" (feat) or "fixed"
#                                      (fix) and <text> is the sanitized visible line.

# The security keyword denylist (case-insensitive, whole-word). Drops a commit REGARDLESS of
# type when it matches the subject/scope or the final visible text — the sanitization floor.
# Extend here (unreleased codenames / customer names) and BOTH consumers inherit it.
CHANGELOG_DENYLIST='security|crypto|cve|exploit|vuln|leak|key|secret|token|passkey|enclave|biometric'

# changelog_is_denied TEXT -> exit 0 if TEXT contains a denylisted whole word.
changelog_is_denied() { printf '%s' "$1" | grep -iwqE "($CHANGELOG_DENYLIST)"; }

# changelog_filter_range REPO_DIR RANGE
#
# Walk the commits in RANGE (a git rev range like "SHA..HEAD", or the literal string
# "EMPTY" for "nothing pending") in REPO_DIR, apply the filter contract, and emit one
# TAB-separated record per surviving commit to stdout:
#     <group>\t<text>
# <group> is "new" for a feat commit and "fixed" for a fix commit; <text> is the
# sanitized, sentence-cased visible line. Emits nothing for an empty or unreadable range.
# Never traps; always returns 0 (a changelog delta must never fail a build).
changelog_filter_range() {
    _cf_repo="$1"
    _cf_range="$2"

    [ "$_cf_range" = "EMPTY" ] && return 0

    _cf_hashes=$(git -C "$_cf_repo" log --format=%H "$_cf_range" 2>/dev/null || echo "")
    for _cf_h in $_cf_hashes; do
        _cf_subject=$(git -C "$_cf_repo" show -s --format=%s "$_cf_h" 2>/dev/null || echo "")
        _cf_body=$(git -C "$_cf_repo" show -s --format=%b "$_cf_h" 2>/dev/null || echo "")

        # Eligible only if the subject is a Conventional-Commit feat/fix.
        echo "$_cf_subject" | grep -Eq '^(feat|fix)(\([^)]*\))?!?:' || continue

        # Skip-Changelog: trailer anywhere in the body force-excludes.
        echo "$_cf_body" | grep -qiE '^[[:space:]]*Skip-Changelog:' && continue

        _cf_type=$(echo "$_cf_subject" | sed -E 's/^(feat|fix).*/\1/')

        # User-Note: <text> trailer overrides the visible line verbatim.
        _cf_note=$(echo "$_cf_body" | grep -iE '^[[:space:]]*User-Note:' | head -1 | sed -E 's/^[[:space:]]*[Uu]ser-[Nn]ote:[[:space:]]*//')

        if [ -n "$_cf_note" ]; then
            _cf_text="$_cf_note"
        else
            # Strip the type(scope)!: prefix, drop trailing issue refs, sentence-case, add a period.
            _cf_text=$(printf '%s' "$_cf_subject" | sed -E 's/^(feat|fix)(\([^)]*\))?!?:[[:space:]]*//')
            _cf_text=$(printf '%s' "$_cf_text" | sed -E 's/[[:space:]]*\(#[0-9]+\)[[:space:]]*$//; s/[[:space:]]*#[0-9]+[[:space:]]*$//')
            _cf_first=$(printf '%s' "$_cf_text" | cut -c1 | tr '[:lower:]' '[:upper:]')
            _cf_rest=$(printf '%s' "$_cf_text" | cut -c2-)
            _cf_text=$(printf '%s%s' "$_cf_first" "$_cf_rest")
            case "$_cf_text" in
                *.|*!|*\?) : ;;
                '') : ;;
                *) _cf_text="${_cf_text}." ;;
            esac
        fi

        # Denylist: drop if the subject OR the final visible text mentions anything sensitive.
        if changelog_is_denied "$_cf_subject" || changelog_is_denied "$_cf_text"; then
            continue
        fi
        [ -z "$_cf_text" ] && continue

        if [ "$_cf_type" = "feat" ]; then
            printf 'new\t%s\n' "$_cf_text"
        else
            printf 'fixed\t%s\n' "$_cf_text"
        fi
    done

    return 0
}
