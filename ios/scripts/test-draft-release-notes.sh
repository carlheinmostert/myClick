#!/bin/sh
#
# test-draft-release-notes.sh — regression test for the release-gate draft script.
# Builds a throwaway git repo fixture, runs draft-release-notes.sh against it, and asserts:
#   - the draft is valid JSON;
#   - the shared changelog filter is reused (feat -> new, fix -> fixed, chore dropped, a
#     denylist hit dropped, Skip-Changelog: excluded, User-Note: overrides verbatim);
#   - the version bump is suggested (0.1 -> 0.2, significance minor; 0.9 -> 1.0, major);
#   - build = current commit count, sha = current HEAD, date = today (YYYY-MM-DD);
#   - a shallow clone yields an empty draft (new/fixed empty) and exit 0, never a failure.
# Pure POSIX sh + python3 (used elsewhere in the repo for JSON). No XCTest needed.
#
# Run: ios/scripts/test-draft-release-notes.sh  (exit 0 = all assertions passed)

set -eu

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
DRAFT_SCRIPT="$SELF_DIR/draft-release-notes.sh"
FILTER_LIB="$SELF_DIR/lib/changelog-filter.sh"

FAILS=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

# jq-free JSON query via python3 (repo already uses python3 for JSON): $2 is a python
# expression referencing the parsed object `d`, e.g. "d['new'][0]" or "len(d['fixed'])".
json_get() { printf '%s' "$1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$2"; }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (want '$2' got '$1')"; fi; }
assert_json_valid() { if printf '%s' "$1" | python3 -m json.tool >/dev/null 2>&1; then pass "$2"; else fail "$2 (invalid JSON)"; fi; }

# ---------------------------------------------------------------------------
# Build a fixture repo laid out like the real tree so the script resolves IOS_DIR.
# $1 = latest ledger version to seed. Echoes the fixture ios dir.
make_fixture() {
    _seed_version="$1"
    _tmp=$(mktemp -d)
    mkdir -p "$_tmp/ios/scripts/lib" "$_tmp/ios/MyClick/Resources"
    cp "$DRAFT_SCRIPT" "$_tmp/ios/scripts/"
    cp "$FILTER_LIB" "$_tmp/ios/scripts/lib/"

    ( cd "$_tmp/ios"
      git init -q
      git config user.email "test@example.com"
      git config user.name "Test"
      git config commit.gpgsign false
      echo "seed" > seed.txt
      git add seed.txt
      git commit -q -m "chore: seed the tree"
      _sha=$(git rev-parse HEAD)
      cat > MyClick/Resources/releases.json <<JSON
{
  "schemaVersion": 1,
  "releases": [
    { "version": "$_seed_version", "build": 1, "date": "2026-06-14", "sha": "$_sha",
      "channel": "closed-beta", "significance": "major", "new": [], "fixed": [] }
  ]
}
JSON
    )
    echo "$_tmp/ios"
}

# ---------------------------------------------------------------------------
echo "Draft filter reuse + version bump (latest 0.1):"
IOS=$(make_fixture "0.1")
( cd "$IOS"
  git commit -q --allow-empty -m "feat: add a version history screen (#812)"
  git commit -q --allow-empty -m "fix: photos develop faster"
  git commit -q --allow-empty -m "chore: bump some dependency"
  git commit -q --allow-empty -m "fix: patch a key leak in the enclave"
  printf 'feat: internal-only plumbing\n\nSkip-Changelog: yes\n' | git commit -q --allow-empty -F -
  printf 'fix: obscure edge fix\n\nUser-Note: Faces near the edge of the frame stay reliably obscured.\n' | git commit -q --allow-empty -F -
)
DRAFT=$(sh "$IOS/scripts/draft-release-notes.sh")
EXPECT_BUILD=$(cd "$IOS" && git rev-list --count HEAD)
EXPECT_SHA=$(cd "$IOS" && git rev-parse HEAD)
TODAY=$(date +%F)

assert_json_valid "$DRAFT" "draft is valid JSON"
assert_eq "$(json_get "$DRAFT" "d['suggestedVersion']")" "0.2" "suggestedVersion bumps the minor (0.1 -> 0.2)"
assert_eq "$(json_get "$DRAFT" "d['suggestedSignificance']")" "minor" "suggestedSignificance defaults to minor"
assert_eq "$(json_get "$DRAFT" "d['build']")" "$EXPECT_BUILD" "build = current commit count"
assert_eq "$(json_get "$DRAFT" "d['sha']")" "$EXPECT_SHA" "sha = current HEAD"
assert_eq "$(json_get "$DRAFT" "d['date']")" "$TODAY" "date = today (YYYY-MM-DD)"
assert_eq "$(json_get "$DRAFT" "d['new'][0]")" "Add a version history screen." "feat -> new, prefix stripped + sentence-cased + issue ref dropped"
assert_eq "$(json_get "$DRAFT" "len(d['new'])")" "1" "exactly one New line (only the eligible feat survives)"
assert_eq "$(json_get "$DRAFT" "'key leak' in json.dumps(d)")" "False" "denylisted (key/leak/enclave) fix is dropped"
assert_eq "$(json_get "$DRAFT" "'plumbing' in json.dumps(d)")" "False" "Skip-Changelog: commit is excluded"
assert_eq "$(json_get "$DRAFT" "'Faces near the edge of the frame stay reliably obscured.' in d['fixed']")" "True" "User-Note: overrides the visible text verbatim"
assert_eq "$(json_get "$DRAFT" "'Photos develop faster.' in d['fixed']")" "True" "fix -> fixed"
rm -rf "$(dirname "$IOS")"

echo ""
echo "Major-threshold bump (latest 0.9 -> 1.0):"
IOS2=$(make_fixture "0.9")
( cd "$IOS2"; git commit -q --allow-empty -m "feat: something new" )
DRAFT2=$(sh "$IOS2/scripts/draft-release-notes.sh")
assert_eq "$(json_get "$DRAFT2" "d['suggestedVersion']")" "1.0" "0.9 rolls to the next major (1.0)"
assert_eq "$(json_get "$DRAFT2" "d['suggestedSignificance']")" "major" "crossing the 1.0 threshold suggests major"
rm -rf "$(dirname "$IOS2")"

echo ""
echo "Shallow-clone fallback:"
IOS3=$(make_fixture "0.1")
( cd "$IOS3"; git commit -q --allow-empty -m "feat: unreleased work" )
PARENT=$(dirname "$IOS3")
CLONE="$PARENT/shallow"
git clone -q --depth 1 "file://$IOS3/.git" "$CLONE/ios" 2>/dev/null || git clone -q --depth 1 "$IOS3" "$CLONE/ios"
mkdir -p "$CLONE/ios/scripts/lib" "$CLONE/ios/MyClick/Resources"
cp "$DRAFT_SCRIPT" "$CLONE/ios/scripts/" 2>/dev/null || true
cp "$FILTER_LIB" "$CLONE/ios/scripts/lib/" 2>/dev/null || true
cp "$IOS3/MyClick/Resources/releases.json" "$CLONE/ios/MyClick/Resources/" 2>/dev/null || true
if SHALLOW_DRAFT=$(sh "$CLONE/ios/scripts/draft-release-notes.sh"); then
    pass "draft script exits 0 on a shallow clone"
else
    fail "draft script exits 0 on a shallow clone"
fi
assert_json_valid "$SHALLOW_DRAFT" "shallow draft is still valid JSON"
assert_eq "$(json_get "$SHALLOW_DRAFT" "len(d['new'])")" "0" "shallow clone yields empty New"
assert_eq "$(json_get "$SHALLOW_DRAFT" "len(d['fixed'])")" "0" "shallow clone yields empty Fixed"
rm -rf "$PARENT"

echo ""
if [ "$FAILS" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILS ASSERTION(S) FAILED"
    exit 1
fi
