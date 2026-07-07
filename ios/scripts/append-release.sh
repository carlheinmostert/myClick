#!/bin/sh
#
# append-release.sh — the APPROVED half of the release-notes gate.
#
# Takes a single APPROVED release entry (a JSON object) as a file argument or on stdin,
# validates it against the releases.json schema, enforces that its version is UNIQUE and
# strictly greater than the current latest, PREPENDS it to the releases array (newest first),
# writes ios/MyClick/Resources/releases.json back pretty-printed (2-space indent), and bumps
# MARKETING_VERSION in ios/MyClick/Version.xcconfig to the new version.
#
# This runs AFTER Claude has drafted (draft-release-notes.sh) and Carl has approved the copy,
# in the /myclick-ci Mode 2 release flow. It is the committing bookend — no AI, no network.
#
# Fails LOUD (nonzero exit + a clear stderr message, ledger untouched) on any real error:
#   - malformed input JSON or a missing required field;
#   - a version that already exists in the ledger (no duplicates);
#   - a version that is not strictly greater than the current latest (monotonic ledger).
# Required entry fields: version, build, date, sha, channel, significance, new, fixed.
#
# POSIX sh + python3 (used elsewhere in the repo for JSON; it does the validation, comparison,
# prepend, and pretty-print). No third-party tools.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
MYCLICK_DIR="$IOS_DIR/MyClick"
RELEASES_JSON="$MYCLICK_DIR/Resources/releases.json"
VERSION_XCCONFIG="$MYCLICK_DIR/Version.xcconfig"

# --- Read the approved entry (file arg, "-" for stdin, or bare stdin) ----------
if [ $# -ge 1 ] && [ "$1" != "-" ]; then
    if [ ! -f "$1" ]; then
        echo "append-release: entry file not found: $1" >&2
        exit 1
    fi
    ENTRY_INPUT=$(cat "$1")
else
    ENTRY_INPUT=$(cat)
fi

if [ ! -f "$RELEASES_JSON" ]; then
    echo "append-release: releases.json not found at $RELEASES_JSON" >&2
    exit 1
fi

# Hand the entry to python3 through a temp file so the heredoc-embedded script keeps stdin.
TMP_ENTRY=$(mktemp)
trap 'rm -f "$TMP_ENTRY"' EXIT
printf '%s' "$ENTRY_INPUT" > "$TMP_ENTRY"

# --- Validate + prepend + rewrite (python3). Prints the new version on success. -
NEW_VERSION=$(python3 - "$RELEASES_JSON" "$TMP_ENTRY" <<'PY'
import sys, json

releases_path, entry_path = sys.argv[1], sys.argv[2]

def die(msg):
    sys.stderr.write("append-release: " + msg + "\n")
    sys.exit(1)

# Load the ledger (must be present + valid).
try:
    with open(releases_path) as f:
        ledger = json.load(f)
except Exception as e:
    die("cannot read releases.json: %s" % e)

if not isinstance(ledger, dict) or not isinstance(ledger.get("releases"), list):
    die("releases.json is not a {schemaVersion, releases:[...]} object")

# Load the approved entry.
try:
    with open(entry_path) as f:
        entry = json.load(f)
except Exception as e:
    die("approved entry is not valid JSON: %s" % e)

if not isinstance(entry, dict):
    die("approved entry must be a JSON object")

# Required fields + basic types.
required = {
    "version": str, "build": int, "date": str, "sha": str,
    "channel": str, "significance": str, "new": list, "fixed": list,
}
for field, typ in required.items():
    if field not in entry:
        die("approved entry is missing required field: %s" % field)
    val = entry[field]
    # bool is a subclass of int — reject it explicitly for the build field.
    if typ is int and isinstance(val, bool):
        die("field '%s' must be an integer" % field)
    if not isinstance(val, typ):
        die("field '%s' must be a %s" % (field, typ.__name__))

if entry["significance"] not in ("major", "minor"):
    die("field 'significance' must be 'major' or 'minor' (got %r)" % entry["significance"])
if entry["channel"] not in ("closed-beta", "testflight", "appstore"):
    die("field 'channel' must be 'closed-beta', 'testflight', or 'appstore' (got %r)" % entry["channel"])
for arr in ("new", "fixed"):
    if not all(isinstance(x, str) for x in entry[arr]):
        die("every item in '%s' must be a string" % arr)

def parse_version(v):
    try:
        return tuple(int(p) for p in str(v).split("."))
    except ValueError:
        die("version %r is not a dotted-integer string" % v)

new_version = entry["version"]
new_tuple = parse_version(new_version)

# Uniqueness + strict monotonicity against the current latest (releases[0], newest-first).
existing_versions = [r.get("version") for r in ledger["releases"] if isinstance(r, dict)]
if new_version in existing_versions:
    die("version %s already exists in the ledger (no duplicates)" % new_version)

if ledger["releases"]:
    latest = ledger["releases"][0]
    latest_version = latest.get("version") if isinstance(latest, dict) else None
    if latest_version is not None:
        if new_tuple <= parse_version(latest_version):
            die("version %s is not strictly greater than the current latest %s"
                % (new_version, latest_version))

# Prepend (newest first) and rewrite pretty (2-space, keep unicode em-dashes literal).
ledger["releases"].insert(0, entry)
with open(releases_path, "w") as f:
    json.dump(ledger, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(new_version)
PY
)

# python3 exits nonzero (and set -e aborts the assignment) on any validation failure, leaving
# the ledger untouched. Reaching here means the ledger was rewritten successfully.

# --- Bump MARKETING_VERSION in Version.xcconfig (single-source) -----------------
if [ -z "$NEW_VERSION" ]; then
    echo "append-release: internal error — empty new version after a successful append" >&2
    exit 1
fi

if [ ! -f "$VERSION_XCCONFIG" ]; then
    echo "append-release: Version.xcconfig not found at $VERSION_XCCONFIG" >&2
    exit 1
fi

TMP_XC=$(mktemp)
# Replace the MARKETING_VERSION assignment line; leave the #include and comments intact.
sed -E "s/^MARKETING_VERSION[[:space:]]*=.*/MARKETING_VERSION = ${NEW_VERSION}/" "$VERSION_XCCONFIG" > "$TMP_XC"
mv "$TMP_XC" "$VERSION_XCCONFIG"

echo "append-release: appended $NEW_VERSION to releases.json and bumped MARKETING_VERSION"
exit 0
