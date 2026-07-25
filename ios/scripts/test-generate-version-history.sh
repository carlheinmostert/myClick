#!/bin/sh
#
# test-generate-version-history.sh — the filter-contract regression test for the pending
# generator. Builds a throwaway git repo fixture, runs generate-version-history.sh against
# it, and asserts the sanitization contract: feat/fix surface, chore is dropped, a security
# denylist hit is dropped, Skip-Changelog: is excluded, User-Note: overrides the text, and a
# shallow clone yields an empty pending set with exit 0. Pure POSIX sh; no XCTest needed.
#
# Run: ios/scripts/test-generate-version-history.sh  (exit 0 = all assertions passed)

set -eu

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
GEN_SCRIPT="$SELF_DIR/generate-version-history.sh"
# The generator sources its filter from lib/changelog-filter.sh, so the fixture must carry
# the lib alongside the copied script (this is fixture plumbing; the assertions are unchanged).
FILTER_LIB="$SELF_DIR/lib/changelog-filter.sh"
TEMPLATE="$SELF_DIR/../MyClick/PendingChanges.swift.template"

FAILS=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }
assert_contains() { if printf '%s' "$1" | grep -qF "$2"; then pass "$3"; else fail "$3 (missing: $2)"; fi; }
assert_absent()   { if printf '%s' "$1" | grep -qF "$2"; then fail "$3 (unexpected: $2)"; else pass "$3"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Fixture repo laid out like the real tree so the script resolves IOS_DIR = <tmp>/ios.
mkdir -p "$TMP/ios/scripts/lib" "$TMP/ios/MyClick/Resources"
cp "$GEN_SCRIPT" "$TMP/ios/scripts/"
cp "$FILTER_LIB" "$TMP/ios/scripts/lib/"
cp "$TEMPLATE" "$TMP/ios/MyClick/"

cd "$TMP/ios"
git init -q
git config user.email "test@example.com"
git config user.name "Test"
git config commit.gpgsign false

# Boundary commit = the seeded 0.1 release.
echo "seed" > seed.txt
git add seed.txt
git commit -q -m "chore: seed the tree"
BOUNDARY_SHA=$(git rev-parse HEAD)

cat > MyClick/Resources/releases.json <<JSON
{
  "schemaVersion": 1,
  "releases": [
    { "version": "0.1", "build": 1, "date": "2026-06-14", "sha": "$BOUNDARY_SHA",
      "channel": "closed-beta", "significance": "major", "new": [], "fixed": [] }
  ]
}
JSON

commit_empty() { git commit -q --allow-empty -m "$1"; }

commit_empty "feat: add a version history screen (#812)"
commit_empty "fix: photos develop faster"
commit_empty "chore: bump some dependency"
commit_empty "fix: patch a key leak in the enclave"
printf 'feat: internal-only plumbing\n\nSkip-Changelog: yes\n' | git commit -q --allow-empty -F -
printf 'fix: obscure edge fix\n\nUser-Note: Faces near the edge of the frame stay reliably obscured.\n' | git commit -q --allow-empty -F -

sh "$TMP/ios/scripts/generate-version-history.sh"
OUT=$(cat "$TMP/ios/MyClick/PendingChanges.swift")

echo "Full-repo filter contract:"
assert_contains "$OUT" "Add a version history screen." "feat surfaces under New, prefix stripped + sentence-cased + period + issue ref dropped"
assert_contains "$OUT" "Photos develop faster." "fix surfaces under Fixed"
assert_absent   "$OUT" "dependency" "chore is dropped"
assert_absent   "$OUT" "key leak" "denylisted (key/leak/enclave) fix is dropped"
assert_absent   "$OUT" "plumbing" "Skip-Changelog: commit is excluded"
assert_contains "$OUT" "Faces near the edge of the frame stay reliably obscured." "User-Note: overrides the visible text verbatim"
assert_contains "$OUT" "sinceVersion = \"0.1\"" "sinceVersion stamped from the ledger"

# Shallow-clone fallback: a depth-1 clone is shallow -> empty pending, exit 0, no crash.
echo "Shallow-clone fallback:"
CLONE="$TMP/shallow"
git clone -q --depth 1 "file://$TMP/ios/.git" "$CLONE/ios" 2>/dev/null || git clone -q --depth 1 "$TMP/ios" "$CLONE/ios"
mkdir -p "$CLONE/ios/scripts/lib" "$CLONE/ios/MyClick/Resources"
cp "$GEN_SCRIPT" "$CLONE/ios/scripts/" 2>/dev/null || true
cp "$FILTER_LIB" "$CLONE/ios/scripts/lib/" 2>/dev/null || true
cp "$TEMPLATE" "$CLONE/ios/MyClick/" 2>/dev/null || true
cp "$TMP/ios/MyClick/Resources/releases.json" "$CLONE/ios/MyClick/Resources/" 2>/dev/null || true
# Remove any file so the shallow guard must write the empty bootstrap fresh.
rm -f "$CLONE/ios/MyClick/PendingChanges.swift"
if sh "$CLONE/ios/scripts/generate-version-history.sh"; then
    pass "generator exits 0 on a shallow clone"
else
    fail "generator exits 0 on a shallow clone"
fi
SHALLOW_OUT=$(cat "$CLONE/ios/MyClick/PendingChanges.swift")
assert_contains "$SHALLOW_OUT" "static let new: [String] = []" "shallow clone yields empty New"
assert_contains "$SHALLOW_OUT" "static let fixed: [String] = []" "shallow clone yields empty Fixed"

echo ""
if [ "$FAILS" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILS ASSERTION(S) FAILED"
    exit 1
fi
