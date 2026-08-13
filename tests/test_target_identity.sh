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
# WHAT "NO DATABASE" MEANS HERE, precisely, because the loose version of that claim is the same
# mistake this file exists to catch. DRY_RUN=1 guarantees that NOTHING IS APPLIED to anything
# this reaches -- that is a property of the script, checked by its own tests. It does not
# guarantee that nothing is CONTACTED: an accepted URL goes on to attempt a connection. Those
# attempts are harmless by three separate facts, and it is worth knowing which is which:
# every password here is the literal `fake`; the pooler cases use a subdomain
# (`aws-0-nowhere-1`) that deliberately does not exist; and the direct staging host has no A
# record at all, because staging is a Supabase BRANCH and the pooler is the only way in. The
# real `db.<ref>.supabase.co` shape is used anyway, rather than a synthetic one, because it is
# the exact string the allowlist must accept and a test of a made-up shape proves less.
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
REFUSE_HOST="HOST is neither"
REFUSE_POOLER="username does not route to the staging project ref"
REFUSE_PROD="names the PRODUCTION project"
# The redirect vectors: things libpq honours that the URL's AUTHORITY does not name, each of
# which would leave the allowlist reading one database's name while psql connected to another.
REFUSE_QUERYKEY="query parameter. In a libpq URI that"
REFUSE_MULTIHOST="names MORE THAN ONE host"
REFUSE_HOSTADDR="carries hostaddr="
REFUSE_PGHOSTADDR="PGHOSTADDR is set in the environment"
REFUSE_ENCODED="query string is percent-encoded"
REFUSE_ENCODED_AUTH="percent-encodes its host, port or username"
REFUSE_NOT_LOOPBACK="it is a NAME, not"
ACCEPT_LOCAL="--from-zero: local host"
NOT_PROD="not production."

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

run_from_zero() {
  # The other flag with a host gate on it. --from-zero is the only mode that CREATES a ledger,
  # so its gate is the one whose over-acceptance is worst: past it, the whole chain replays.
  set +e
  OUT="$(TARGET_DB_URL="$1" DRY_RUN=1 PGCONNECT_TIMEOUT=3 bash "$SCRIPT" --from-zero 2>&1)"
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
run_from_zero "$STAGING_URL?host=127.0.0.1"
assert_contains "$REFUSE_QUERYKEY" "--from-zero + ?host=127.0.0.1: refused before the local gate"
assert_absent "$ACCEPT_LOCAL" "--from-zero: the local-host verdict is absent"

# ---------------------------------------------------------------------------------------
# TEXT TESTS STANDING IN FOR IDENTITY TESTS
#
# Every case below defeated a check that READ correctly and MATCHED loosely. They are grouped
# because they are one mistake in three places: a substring, a glob and an un-decoded escape
# were each accepted as proof of which database was on the other end of the URL.
# ---------------------------------------------------------------------------------------

echo "A percent-encoded HOST does not get past the production denylist:"
# libpq decodes the authority, not only the query string: `l%6Fcalhost`, `:5584%32` and
# `postgre%73` were all demonstrated connecting as their decoded forms on 2026-08-13. So
# `wmfunnzchykqkkeuqme%76` IS the production ref, written where a literal-text denylist cannot
# read it -- and the denylist is the tooth with no flag to turn it off.
#
# Built from PROD_REF rather than typed, so it stays correct if the ref ever changes: take the
# ref's last character and write it as %XX. (`printf '%02X' "'c"` is POSIX for "the numeric
# value of character c".)
PROD_HEAD="${PROD_REF%?}"                       # every character but the last
PROD_LAST="${PROD_REF#"$PROD_HEAD"}"            # the last one
ENC_PROD="$PROD_HEAD%$(printf '%02X' "'$PROD_LAST")"
[ "$ENC_PROD" != "$PROD_REF" ] || { echo "could not build the encoded prod ref" >&2; exit 2; }
run_gate "postgres://postgres:fake@db.$ENC_PROD.supabase.co:5432/postgres"
assert_contains "$REFUSE_ENCODED_AUTH" "percent-encoded production ref in the host: refused"
assert_absent "$NOT_PROD" "encoded prod host: the 'not production' verdict never printed"

echo "A percent-encoded USERNAME is refused too -- on the pooler the username routes:"
run_gate "postgres://postgres.$ENC_PROD:fake@$POOLER_HOST:6543/postgres"
assert_contains "$REFUSE_ENCODED_AUTH" "percent-encoded ref in the pooler username: refused"
assert_absent "$ACCEPT_POOLER" "encoded pooler username: the accept line is absent"

echo "A percent-encoded PASSWORD is still accepted -- this is the half that must NOT be refused:"
# THE REGRESSION THIS PROTECTS: the obvious form of the fix above is "refuse % anywhere in
# TARGET_DB_URL", and it would break the live deploy the first time the staging password
# contains a character a URI has to encode -- silently, from the outside, because the secret's
# value is never printed. A password decides NOTHING about where the connection lands, so it is
# deliberately out of scope. Asserted here so a later tightening cannot quietly widen it.
run_gate "postgres://postgres.$STAGING_REF:p%40ss@$POOLER_HOST:6543/postgres"
assert_contains "$ACCEPT_POOLER" "pooler, password with an encoded @: accepted"
assert_absent "$REFUSE_ENCODED_AUTH" "encoded password: no authority refusal"

run_gate "postgres://postgres:a%3Ab%25c@db.$STAGING_REF.supabase.co:5432/postgres"
assert_contains "$ACCEPT_HOST" "direct host, password with an encoded : and %: accepted"
assert_absent "$REFUSE_ENCODED_AUTH" "encoded password on the direct host: no authority refusal"

echo "...but the PORT is a routing part, so an encoded one is refused:"
run_gate "postgres://postgres:fake@db.$STAGING_REF.supabase.co:543%32/postgres"
assert_contains "$REFUSE_ENCODED_AUTH" "encoded port: refused"
assert_absent "$ACCEPT_HOST" "encoded port: the accept line is absent"

echo "The staging ref as a substring of somebody else's host grants nothing:"
# `*<ref>*` reads as "names the staging project" and is satisfied by any host containing it.
# This one printed "host names the staging project ref" and connected to a decoy.
run_gate "postgres://postgres:fake@$STAGING_REF.evil.example.com:5432/postgres"
assert_contains "$REFUSE_HOST" "<staging ref>.evil.example.com: refused"
assert_absent "$ACCEPT_HOST" "ref as a substring: the accept line is absent"

echo "...including with the ref as a label under a domain that is not supabase.co:"
run_gate "postgres://postgres:fake@db.$STAGING_REF.evil.example.com:5432/postgres"
assert_contains "$REFUSE_HOST" "db.<staging ref>.evil.example.com: refused"
assert_absent "$ACCEPT_HOST" "ref under another domain: the accept line is absent"

echo "--from-zero's local gate is an ADDRESS test, not a '127.' prefix test:"
# `127.*` is a glob over a hostname. `127.evil.localhost` matched it, was blessed as local, and
# the run went on to CREATE THE LEDGER on that host -- the first step of replaying all 122
# files into a database the gate was supposed to have refused.
run_from_zero "postgres://postgres:fake@127.evil.example.com:5432/postgres"
assert_contains "$REFUSE_NOT_LOOPBACK" "127.evil.example.com: refused as a name, not an address"
assert_absent "$ACCEPT_LOCAL" "127.<name>: the local-host verdict is absent"

echo "...and a real loopback address is still accepted:"
run_from_zero "postgres://postgres:fake@127.0.0.1:59999/postgres"
assert_contains "$ACCEPT_LOCAL" "127.0.0.1: accepted as local"

echo "...as is localhost itself, but not a domain that merely starts with it:"
run_from_zero "postgres://postgres:fake@localhost:59999/postgres"
assert_contains "$ACCEPT_LOCAL" "localhost: accepted as local"
run_from_zero "postgres://postgres:fake@localhost.evil.example.com:5432/postgres"
assert_absent "$ACCEPT_LOCAL" "localhost.evil.example.com: the local-host verdict is absent"

echo ""
if [ "$FAILS" = "0" ]; then
  echo "test_target_identity: all assertions passed"
else
  echo "test_target_identity: $FAILS assertion(s) FAILED"
  exit 1
fi
