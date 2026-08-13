#!/usr/bin/env bash
#
# test_target_identity.sh -- regression test for tooth (c) of scripts/apply-migrations.sh
# (target identity: production unreachable always; --require-staging allowlist).
#
# WHY THIS TESTS OUTPUT TEXT
#
# Tooth (c) is pure string logic over TARGET_DB_URL, but it lives in a script whose later
# sections connect to a real database. So every case here runs the whole script with DRY_RUN=1
# and a fake URL, and asserts WHICH SIDE of tooth (c) fired by the verdict line it prints. An
# ACCEPTED URL then fails later, at the actual connection -- that later failure is expected
# and tolerated; the exit code is deliberately not asserted. The one fact under test is the
# tooth's verdict.
#
# The shapes covered are the ones that matter after the 2026-08-13 refusal
# (schema-check-2026-08-13-a): the real staging database is a Supabase BRANCH, GitHub-hosted
# runners are IPv4-only, and the IPv4 path to a branch is the shared Supavisor pooler -- where
# the host names no project and the USERNAME routes the connection.
#
# Run: tests/test_target_identity.sh  (exit 0 = all assertions passed)
# Note: section (a) of the applier requires supabase/ to match HEAD, so run from a clean tree.

set -euo pipefail

cd "$(dirname "$0")/.."

SCRIPT="scripts/apply-migrations.sh"

# The refs under test are read from the script itself, never hardcoded here, so a rotated ref
# cannot leave this test asserting yesterday's identifiers.
PROD_REF="$(sed -n 's/^PROD_REF="\([a-z0-9]*\)"$/\1/p' "$SCRIPT")"
STAGING_REF="$(sed -n 's/^STAGING_REF="\([a-z0-9]*\)"$/\1/p' "$SCRIPT")"
[ -n "$PROD_REF" ] || { echo "could not read PROD_REF from $SCRIPT" >&2; exit 2; }
[ -n "$STAGING_REF" ] || { echo "could not read STAGING_REF from $SCRIPT" >&2; exit 2; }

# Verdict fragments, verbatim from the script. Refusals are matched on a fragment that sits on
# ONE line of the die() text, because die() wraps its message.
ACCEPT_HOST="host names the staging project ref."
ACCEPT_POOLER="Supabase pooler host; the username routes to the staging project ref."
REFUSE_HOST="HOST does not name the"
REFUSE_POOLER="username does not route to the staging project ref"
REFUSE_PROD="names the PRODUCTION project"
# The redirect vectors: things libpq honours that the URL's AUTHORITY does not name, each of
# which would leave the allowlist reading one database's name while psql connected to another.
REFUSE_QUERYKEY="query parameter. In a libpq URI that"
REFUSE_MULTIHOST="names MORE THAN ONE host"
REFUSE_HOSTADDR="carries hostaddr="
REFUSE_PGHOSTADDR="PGHOSTADDR is set in the environment"
REFUSE_ENCODED="query string is percent-encoded"

# A NONEXISTENT pooler subdomain on purpose: accepted cases run on into the connection
# attempt, and NXDOMAIN fails that attempt instantly without touching live infrastructure.
# PGCONNECT_TIMEOUT bounds the direct-host case the same way.
POOLER_HOST="aws-0-nowhere-1.pooler.supabase.com"

FAILS=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

OUT=""
run_gate() {
  # Runs the applier against URL $1 exactly as the deploy does (--require-staging), plan-only.
  set +e
  OUT="$(TARGET_DB_URL="$1" DRY_RUN=1 PGCONNECT_TIMEOUT=3 bash "$SCRIPT" --require-staging 2>&1)"
  set -e
}

assert_contains() {
  case "$OUT" in
    *"$1"*) pass "$2" ;;
    *) fail "$2"; printf '%s\n' "$OUT" | sed 's/^/    | /' ;;
  esac
}
assert_absent() {
  case "$OUT" in
    *"$1"*) fail "$2"; printf '%s\n' "$OUT" | sed 's/^/    | /' ;;
    *) pass "$2" ;;
  esac
}

echo "A direct host carrying the staging ref is accepted:"
run_gate "postgres://postgres:fake@db.$STAGING_REF.supabase.co:5432/postgres"
assert_contains "$ACCEPT_HOST" "direct staging host: accepted by host"

echo "The pooler host with the staging username is accepted:"
run_gate "postgres://postgres.$STAGING_REF:fake@$POOLER_HOST:6543/postgres"
assert_contains "$ACCEPT_POOLER" "pooler + postgres.<staging ref>: accepted by username"
assert_absent "$REFUSE_HOST" "pooler accept: the host refusal is absent"
assert_absent "$REFUSE_POOLER" "pooler accept: the username refusal is absent"

echo "The pooler host with a wrong username is refused:"
run_gate "postgres://postgres.wrongref:fake@$POOLER_HOST:6543/postgres"
assert_contains "$REFUSE_POOLER" "pooler + postgres.wrongref: refused"
assert_absent "$ACCEPT_POOLER" "pooler wrongref: the accept line is absent"

echo "The pooler host with no userinfo at all is refused:"
run_gate "postgres://$POOLER_HOST:6543/postgres"
assert_contains "$REFUSE_POOLER" "pooler + no userinfo: refused"
assert_absent "$ACCEPT_POOLER" "pooler no-userinfo: the accept line is absent"

echo "The staging ref in a query parameter grants nothing:"
run_gate "postgres://evil.com?application_name=$STAGING_REF"
assert_contains "$REFUSE_HOST" "evil.com?application_name=<staging ref>: refused"
assert_absent "$ACCEPT_HOST" "parameter ref: the accept line is absent"

echo "The production ref anywhere is refused, ahead of everything:"
run_gate "postgres://postgres.$PROD_REF:fake@$POOLER_HOST:6543/postgres"
assert_contains "$REFUSE_PROD" "pooler + postgres.<prod ref>: the production refusal fires"
assert_absent "$ACCEPT_POOLER" "prod username: the accept line is absent"

run_gate "postgres://postgres.$STAGING_REF:fake@$POOLER_HOST:6543/postgres?application_name=$PROD_REF"
assert_contains "$REFUSE_PROD" "staging pooler URL naming prod in a parameter: production wins"
assert_absent "$ACCEPT_POOLER" "prod in a parameter: the accept line is absent"

# ---------------------------------------------------------------------------------------
# THE REDIRECT VECTORS
#
# Every case below carries a PERFECTLY VALID staging authority -- the exact string the deploy
# is meant to use -- and then adds one thing that makes libpq connect somewhere else. Each was
# demonstrated to walk straight through the allowlist before it was refused: the verdict line
# said "host names the staging project ref" and the transaction happened on another database.
#
# So the assertion in each case is BOTH halves: the refusal fires AND the accept line is
# absent. A test that only looked for the refusal would still pass if the tooth printed its
# blessing first and refused afterwards, which is precisely the shape of the original bug.
# ---------------------------------------------------------------------------------------
STAGING_URL="postgres://postgres:fake@db.$STAGING_REF.supabase.co:5432/postgres"

echo "A ?host= parameter -- which OVERRIDES the authority -- is refused:"
run_gate "$STAGING_URL?host=127.0.0.1&port=59999"
assert_contains "$REFUSE_QUERYKEY" "staging authority + ?host=127.0.0.1: refused"
assert_absent "$ACCEPT_HOST" "?host=: the accept line is absent"

echo "A ?port= parameter is refused for the same reason:"
run_gate "$STAGING_URL?port=59999"
assert_contains "$REFUSE_QUERYKEY" "staging authority + ?port=: refused"
assert_absent "$ACCEPT_HOST" "?port=: the accept line is absent"

echo "A comma-separated second host is refused:"
run_gate "postgres://postgres:fake@db.$STAGING_REF.supabase.co:5432,elsewhere.example.com:5432/postgres"
assert_contains "$REFUSE_MULTIHOST" "two hosts, staging first: refused"
assert_absent "$ACCEPT_HOST" "multi-host: the accept line is absent"

echo "hostaddr= in the URL is refused:"
run_gate "$STAGING_URL?hostaddr=127.0.0.1"
assert_contains "$REFUSE_HOSTADDR" "staging authority + hostaddr=: refused"
assert_absent "$ACCEPT_HOST" "hostaddr=: the accept line is absent"

echo "A percent-encoded query key -- libpq decodes it, this check cannot -- is refused:"
run_gate "$STAGING_URL?%68ost=127.0.0.1"
assert_contains "$REFUSE_ENCODED" "percent-encoded query: refused"
assert_absent "$ACCEPT_HOST" "percent-encoded query: the accept line is absent"

echo "PGHOSTADDR in the environment -- the twin of hostaddr= -- is refused:"
set +e
OUT="$(TARGET_DB_URL="$STAGING_URL" PGHOSTADDR=127.0.0.1 DRY_RUN=1 PGCONNECT_TIMEOUT=3 \
       bash "$SCRIPT" --require-staging 2>&1)"
set -e
assert_contains "$REFUSE_PGHOSTADDR" "PGHOSTADDR set: refused"
assert_absent "$ACCEPT_HOST" "PGHOSTADDR: the accept line is absent"

echo "A parameter that decides NOTHING is still accepted -- the tooth is not just paranoid:"
run_gate "$STAGING_URL?sslmode=require&application_name=deploy"
assert_contains "$ACCEPT_HOST" "sslmode + application_name: accepted"
assert_absent "$REFUSE_QUERYKEY" "harmless parameters: no query-key refusal"

echo "--from-zero cannot be pointed off-box by the same trick:"
set +e
OUT="$(TARGET_DB_URL="$STAGING_URL?host=127.0.0.1" DRY_RUN=1 PGCONNECT_TIMEOUT=3 \
       bash "$SCRIPT" --from-zero 2>&1)"
set -e
assert_contains "$REFUSE_QUERYKEY" "--from-zero + ?host=127.0.0.1: refused before the local gate"
assert_absent "local host" "--from-zero: the local-host verdict is absent"

echo ""
if [ "$FAILS" = "0" ]; then
  echo "test_target_identity: all assertions passed"
else
  echo "test_target_identity: $FAILS assertion(s) FAILED"
  exit 1
fi
