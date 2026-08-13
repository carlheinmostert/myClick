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

echo ""
if [ "$FAILS" = "0" ]; then
  echo "test_target_identity: all assertions passed"
else
  echo "test_target_identity: $FAILS assertion(s) FAILED"
  exit 1
fi
