#!/bin/sh
#
# test-append-release.sh — regression test for the release-ledger append script (the APPROVED
# half of the gate). Builds a throwaway releases.json + Version.xcconfig fixture and asserts:
#   - a valid entry PREPENDS to the releases array (newest first) and bumps MARKETING_VERSION;
#   - the rewritten releases.json is valid JSON, 2-space indented, entry count grows by one;
#   - stdin input works as well as a file arg;
#   - a duplicate version is rejected (fail loud, file untouched);
#   - a non-monotonic (not strictly greater) version is rejected (fail loud, file untouched);
#   - a bad schema (missing required field) is rejected (fail loud, file untouched).
# Pure POSIX sh + python3. No XCTest needed.
#
# Run: ios/scripts/test-append-release.sh  (exit 0 = all assertions passed)

set -eu

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
APPEND_SCRIPT="$SELF_DIR/append-release.sh"

FAILS=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }
json_get() { printf '%s' "$1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$2"; }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (want '$2' got '$1')"; fi; }

# Build a fixture: $1 = the seeded latest version. Echoes the fixture ios dir.
make_fixture() {
    _seed_version="$1"
    _tmp=$(mktemp -d)
    mkdir -p "$_tmp/ios/scripts" "$_tmp/ios/MyClick/Resources"
    cp "$APPEND_SCRIPT" "$_tmp/ios/scripts/"
    cat > "$_tmp/ios/MyClick/Version.xcconfig" <<XC
#include "BuildNumber.xcconfig"

MARKETING_VERSION = $_seed_version
XC
    cat > "$_tmp/ios/MyClick/Resources/releases.json" <<JSON
{
  "schemaVersion": 1,
  "releases": [
    {
      "version": "$_seed_version",
      "build": 355,
      "date": "2026-06-14",
      "sha": "bf345acb2ec809b075ec12fefb54eb05f00991bb",
      "channel": "closed-beta",
      "significance": "major",
      "new": [
        "A private camera that recognises your own people."
      ],
      "fixed": []
    }
  ]
}
JSON
    echo "$_tmp/ios"
}

valid_entry() {
    # $1 = version
    cat <<JSON
{
  "version": "$1",
  "build": 1500,
  "date": "2026-07-07",
  "sha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "channel": "appstore",
  "significance": "minor",
  "new": ["A version history screen, so you can see what changed."],
  "fixed": ["Photos develop noticeably faster."]
}
JSON
}

# ---------------------------------------------------------------------------
echo "Append a valid 0.2 (file arg) prepends + bumps xcconfig:"
IOS=$(make_fixture "0.1")
valid_entry "0.2" > "$IOS/entry.json"
if sh "$IOS/scripts/append-release.sh" "$IOS/entry.json" >/dev/null 2>&1; then
    pass "append exits 0 for a valid, greater version"
else
    fail "append exits 0 for a valid, greater version"
fi
LEDGER=$(cat "$IOS/MyClick/Resources/releases.json")
assert_eq "$(json_get "$LEDGER" "len(d['releases'])")" "2" "entry count grew by one"
assert_eq "$(json_get "$LEDGER" "d['releases'][0]['version']")" "0.2" "new entry is prepended (newest first)"
assert_eq "$(json_get "$LEDGER" "d['releases'][1]['version']")" "0.1" "prior entry follows"
if printf '%s' "$LEDGER" | python3 -m json.tool >/dev/null 2>&1; then pass "rewritten ledger is valid JSON"; else fail "rewritten ledger is valid JSON"; fi
# 2-space indent check: the "releases" key sits at two leading spaces.
if printf '%s\n' "$LEDGER" | grep -q '^  "releases"'; then pass "rewritten ledger is 2-space indented"; else fail "rewritten ledger is 2-space indented"; fi
assert_eq "$(grep -E '^MARKETING_VERSION' "$IOS/MyClick/Version.xcconfig" | sed -E 's/.*= *//')" "0.2" "Version.xcconfig MARKETING_VERSION bumped to 0.2"
# The #include line survives the bump.
if grep -q '#include "BuildNumber.xcconfig"' "$IOS/MyClick/Version.xcconfig"; then pass "xcconfig #include preserved"; else fail "xcconfig #include preserved"; fi
rm -rf "$(dirname "$IOS")"

echo ""
echo "Append via stdin:"
IOS=$(make_fixture "0.1")
if valid_entry "0.2" | sh "$IOS/scripts/append-release.sh" >/dev/null 2>&1; then
    pass "append reads the entry from stdin"
else
    fail "append reads the entry from stdin"
fi
assert_eq "$(json_get "$(cat "$IOS/MyClick/Resources/releases.json")" "d['releases'][0]['version']")" "0.2" "stdin entry prepended"
rm -rf "$(dirname "$IOS")"

echo ""
echo "Reject a duplicate version:"
IOS=$(make_fixture "0.1")
BEFORE=$(cat "$IOS/MyClick/Resources/releases.json")
if valid_entry "0.1" | sh "$IOS/scripts/append-release.sh" >/dev/null 2>&1; then
    fail "duplicate version is rejected (should have failed)"
else
    pass "duplicate version is rejected (fail loud)"
fi
assert_eq "$(cat "$IOS/MyClick/Resources/releases.json")" "$BEFORE" "ledger untouched after a rejected duplicate"
rm -rf "$(dirname "$IOS")"

echo ""
echo "Reject a non-monotonic version (0.1 latest, append 0.0):"
IOS=$(make_fixture "0.1")
BEFORE=$(cat "$IOS/MyClick/Resources/releases.json")
if valid_entry "0.0" | sh "$IOS/scripts/append-release.sh" >/dev/null 2>&1; then
    fail "non-monotonic version is rejected (should have failed)"
else
    pass "non-monotonic version is rejected (fail loud)"
fi
assert_eq "$(cat "$IOS/MyClick/Resources/releases.json")" "$BEFORE" "ledger untouched after a rejected non-monotonic version"
rm -rf "$(dirname "$IOS")"

echo ""
echo "Reject a bad schema (missing 'sha'):"
IOS=$(make_fixture "0.1")
BEFORE=$(cat "$IOS/MyClick/Resources/releases.json")
BAD='{ "version": "0.2", "build": 1500, "date": "2026-07-07", "channel": "appstore", "significance": "minor", "new": [], "fixed": [] }'
if printf '%s' "$BAD" | sh "$IOS/scripts/append-release.sh" >/dev/null 2>&1; then
    fail "missing required field is rejected (should have failed)"
else
    pass "missing required field is rejected (fail loud)"
fi
assert_eq "$(cat "$IOS/MyClick/Resources/releases.json")" "$BEFORE" "ledger untouched after a rejected bad schema"
rm -rf "$(dirname "$IOS")"

echo ""
if [ "$FAILS" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILS ASSERTION(S) FAILED"
    exit 1
fi
