#!/usr/bin/env bash
# Apply supabase/schema/functions/ to a live database.
#
# ADR-0050 moved SQL functions out of migrations and into canonical files edited in place.
# It did not automate getting them onto a database -- that stayed a hand-relay, which is how
# a function reaches a server at a moment nobody chose. This script is the automated half.
#
# The migration half is automated too, by scripts/apply-migrations.sh, which the deploy runs
# BEFORE this script. That changes what this script's refusal is FOR, and not what it does:
# it used to be the mechanism holding the ordering (a human had to have relayed the migrations
# first, or this stopped); it is now the PROOF that the applier ahead of it did its job. If
# that applier ever misses a file, gate (c) below still refuses and the functions still do not
# land. Nothing here was weakened to automate the other half.
#
# WHY ORDERING IS LOAD-BEARING
#
# Migration 0111_signup_trial_reset_for_existing_accounts gives every existing account a fresh
# 30-day trial from 2026-09-01. The canonical functions publish_stream_blob and
# authorize_stream_upload begin ENFORCING that trial. Apply the functions to a database that
# has not had the migration and every account already outside the window is cut off from
# sending a photo -- silently, at the shutter, for real people. So this refuses to move while
# any migration in git is missing from the target, and proves afterwards that nobody is locked
# out rather than assuming it.
#
# USAGE
#   TARGET_DB_URL=postgres://... scripts/apply-schema-functions.sh
#   TARGET_DB_URL=postgres://... DRY_RUN=1 scripts/apply-schema-functions.sh
#
# DRY_RUN=1 runs every gate and prints the plan, and applies NOTHING.

set -euo pipefail

cd "$(dirname "$0")/.."

DRY_RUN="${DRY_RUN:-0}"
FN_DIR="supabase/schema/functions"

# Declared once, up front, so every early exit cleans up. Empty values are harmless to rm -f.
LEDGER=""; MANIFEST=""; MANIFEST2=""; BUNDLE=""
cleanup() { rm -f "$LEDGER" "$MANIFEST" "$MANIFEST2" "$BUNDLE" 2>/dev/null || true; }
trap cleanup EXIT

say()  { printf '%s\n' "$*"; }
step() { printf '\n=== %s ===\n' "$*"; }
die()  { printf '\nREFUSING: %s\n' "$*" >&2; exit 1; }

if [ -z "${TARGET_DB_URL:-}" ]; then
  die "TARGET_DB_URL is empty. This script has no default connection and will not guess one."
fi

# WHICH DATABASE THIS SCRIPT MAY CHANGE, and how it differs from its sibling.
#
# scripts/apply-migrations.sh carries a full target-identity gate: a production denylist, a
# --require-staging allowlist over the parsed host (and the pooler username), refusals for
# every libpq redirect that would send the connection somewhere the URL does not name, and an
# optional in-database world pin. THIS script had none of it. In the DEPLOY that was covered
# without anyone noticing -- the migration plan step runs first, with --require-staging, against
# the same TARGET_DB_URL, and a refusal there fails the job before this script is reached -- but
# a HAND-RUN (`TARGET_DB_URL=... scripts/apply-schema-functions.sh`) had nothing at all.
#
# The denylist is the one tooth that belongs here regardless, because it is the one with no
# legitimate exception: production is HOLD, for functions exactly as for migrations, and
# publish_stream_blob enforcing a trial against a database that never got 0111 is the same
# harm from this half as from the other. The allowlist deliberately does NOT follow it: this
# script is also the local tool for putting functions on a throwaway stack, and there is no
# --require-staging to pass. So the honest statement of the posture is: production is
# unreachable from here, and WHICH non-production database this is remains the caller's to
# establish -- which the deploy does, one step earlier.
#
# The ref is an identifier, not a credential, and is already in plain text across this repo.
PROD_REF="wmfunnzchykqkkeuqmev"
case "$TARGET_DB_URL" in
  *"$PROD_REF"*)
    die "the connection string names the PRODUCTION project. Canonical functions go to staging
  only; production is HOLD. There is no flag that permits this." ;;
esac

# -X ignores ~/.psqlrc so a developer's local settings cannot change what a deploy does.
psql_q() { psql -X -q -t -A -v ON_ERROR_STOP=1 -c "$1" "$TARGET_DB_URL"; }

# ---------------------------------------------------------------------------------------
# (a) The tree must describe what ships
# ---------------------------------------------------------------------------------------
step "a. working tree"
if [ -n "$(git status --porcelain -- supabase/ 2>/dev/null)" ]; then
  git status --short -- supabase/
  die "supabase/ has uncommitted changes. Commit them first, so what is applied is what is
  reviewable in git. This is the whole premise of ADR-0050."
fi
say "clean -- supabase/ matches HEAD ($(git rev-parse --short HEAD))."

# ---------------------------------------------------------------------------------------
# (b) LINT -- what may never appear in a canonical file
# ---------------------------------------------------------------------------------------
# Delegated to sql_functions.py because the check must be STATEMENT-aware. Eleven canonical
# files discuss DROP in their header comments -- recording the lesson, not performing it -- so
# a `grep -i drop` fires eleven false positives and the tooth gets pulled for being noisy.
step "b. lint"
python3 scripts/sql_functions.py lint || die "canonical set failed lint (see above)."

# ---------------------------------------------------------------------------------------
# (c) ORDERING GUARD -- never get ahead of a migration
# ---------------------------------------------------------------------------------------
# In the deploy, scripts/apply-migrations.sh has already run and has already applied whatever
# was missing. This is therefore expected to pass, every time -- and that is exactly why it is
# still here. A guard that only ever fires when something is wrong is worth keeping precisely
# because it should never fire. It re-reads the ledger itself, independently, so it cannot be
# fooled by the applier's own account of what it did.
step "c. ordering guard"
LEDGER="$(mktemp)"
psql_q "select name from supabase_migrations.schema_migrations order by version;" > "$LEDGER" \
  || die "could not read supabase_migrations.schema_migrations from the target."

# An empty read is NOT an all-clear. It means the query failed, the ledger table is absent, or
# the credential points at a database with no migration history -- i.e. not the database anyone
# thinks it is. pending-migrations refuses on empty for exactly this reason; the guard here is
# belt-and-braces so the failure is named at the point the read happened.
if [ ! -s "$LEDGER" ]; then
  die "the migration ledger read returned NO ROWS. 'No rows' is not 'nothing missing' --
  refusing to apply functions against a database whose migration history cannot be read."
fi

python3 scripts/sql_functions.py pending-migrations --ledger "$LEDGER" \
  || die "git and the target's ledger do not describe the same history (listed above). Either
  migrations in git are missing from the target -- apply them FIRST, because a function that
  enforces a rule must never arrive before the migration that satisfies it -- or the ledger
  holds a row no migration file explains, which means a file was renamed or deleted after it
  was applied. Neither is a state to apply functions through."

# ---------------------------------------------------------------------------------------
# (d) PLAN
# ---------------------------------------------------------------------------------------
step "d. plan"
MANIFEST="$(mktemp)"
python3 scripts/sql_functions.py manifest-sql > /dev/null   # fail early if the tool is broken
psql -X -q -t -A -v ON_ERROR_STOP=1 \
     -f <(python3 scripts/sql_functions.py manifest-sql) "$TARGET_DB_URL" > "$MANIFEST" \
  || die "could not build the live function manifest from the target."
[ -s "$MANIFEST" ] || die "the live manifest is EMPTY. Refusing to plan against nothing."

python3 scripts/sql_functions.py plan --live "$MANIFEST" || true   # informational before apply

if [ "$DRY_RUN" = "1" ]; then
  say ""
  say "DRY_RUN=1 -- stopping here. Nothing was applied."
  exit 0
fi

# ---------------------------------------------------------------------------------------
# (e) Baseline the grant posture
# ---------------------------------------------------------------------------------------
# Counted BEFORE the apply so the after-check compares against reality rather than against an
# ideal. An absolute zero would be dishonest: some functions legitimately carry Postgres's
# default ACL. The property that matters is that the apply did not WIDEN anything.
step "e. baseline EXECUTE grants to public/anon"
GRANT_SQL="select count(*)
           from pg_proc p
           join pg_namespace n on n.oid = p.pronamespace
           cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           where n.nspname in ('public','private')
             and p.prokind = 'f'
             and a.privilege_type = 'EXECUTE'
             and (a.grantee = 0 or a.grantee = (select oid from pg_roles where rolname='anon'));"
GRANTS_BEFORE="$(psql_q "$GRANT_SQL")"
say "before: $GRANTS_BEFORE"

# ---------------------------------------------------------------------------------------
# (f) APPLY -- one file set, ONE transaction
# ---------------------------------------------------------------------------------------
# Concatenated into a single stream and applied with -1, so a failure on file 140 of 176 rolls
# back the other 139 rather than leaving the database in a state no git commit describes.
#
# The `\echo >>> <file>` marker before each file is what makes a failure diagnosable: psql
# reports an error with a line number into the CONCATENATED stream, which corresponds to no
# file anyone can open. The last marker printed before the error names the culprit.
step "f. apply"
FILES=()
while IFS= read -r line; do
  # An explicit `if` rather than `[ -n "$line" ] && FILES+=(...)`: under `set -e` a trailing
  # AND-list that evaluates false is an easy way to end a loop body on a non-zero status.
  if [ -n "$line" ]; then
    FILES+=("$line")
  fi
done < <(python3 scripts/sql_functions.py apply-order)
[ "${#FILES[@]}" -gt 0 ] || die "apply-order returned zero files."

BUNDLE="$(mktemp)"
for f in "${FILES[@]}"; do
  [ -f "$f" ] || die "apply-order listed a file that does not exist: $f"
  printf '\\echo >>> %s\n' "$f" >> "$BUNDLE"
  cat "$f"                     >> "$BUNDLE"
  printf '\n'                  >> "$BUNDLE"
done
say "applying ${#FILES[@]} canonical file(s) in one transaction"

psql -X -v ON_ERROR_STOP=1 -1 -f "$BUNDLE" "$TARGET_DB_URL" \
  || die "apply FAILED and rolled back. The last '>>> <file>' line above names the file."
say "applied and committed."

# ---------------------------------------------------------------------------------------
# (g) PROVE IT -- four checks, all must pass
# ---------------------------------------------------------------------------------------
step "g. proof"
FAILED=0

# g1. The target now matches git, and the comparison is demonstrably not blind.
say "-- g1: plan is clean, canary caught"
MANIFEST2="$(mktemp)"
psql -X -q -t -A -v ON_ERROR_STOP=1 \
     -f <(python3 scripts/sql_functions.py manifest-sql) "$TARGET_DB_URL" > "$MANIFEST2"
if python3 scripts/sql_functions.py plan --live "$MANIFEST2" --require-clean --canary; then
  say "   PASS"
else
  say "   FAIL -- the applied state does not match git, or the comparison cannot be trusted."
  FAILED=1
fi

# g2. Nothing vanished. CREATE OR REPLACE cannot reduce the count, so a shortfall means the
# apply did not cover the set it claimed to.
say "-- g2: live function count covers the canonical set"
LIVE_N="$(psql_q "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                  where n.nspname in ('public','private') and p.prokind='f';")"
FILE_N="$(find "$FN_DIR" -name '*.sql' | wc -l | tr -d ' ')"
say "   live=$LIVE_N canonical=$FILE_N"
if [ "$LIVE_N" -ge "$FILE_N" ]; then say "   PASS"; else say "   FAIL"; FAILED=1; fi

# g3. The apply did not widen the door. This is the 0018/0032 failure as a runtime assertion:
# create_account sat executable by public and anon for fourteen migrations because a DROP threw
# its grants away and nobody counted afterwards.
say "-- g3: EXECUTE grants to public/anon did not increase"
GRANTS_AFTER="$(psql_q "$GRANT_SQL")"
say "   before=$GRANTS_BEFORE after=$GRANTS_AFTER"
if [ "$GRANTS_AFTER" -le "$GRANTS_BEFORE" ]; then say "   PASS"; else say "   FAIL"; FAILED=1; fi

# g4. The plain-English one: no existing account is locked out at the shutter.
#
# Armed by the presence of the trial-window function IN THE CANONICAL SET, not by a flag. If
# this wave ships the shutter trial gate, the check is mandatory. If it does not, there is no
# gate to be locked out by and the check says so out loud. It arms itself the moment
# _signup_trial_window.sql lands, so it cannot be forgotten.
say "-- g4: nobody is locked out at the shutter"
if [ -f "$FN_DIR/_signup_trial_window.sql" ]; then
  LOCKED="$(psql_q "select count(*) from public.licence
                    where kind = 'free_personal'
                      and created_at + public._signup_trial_window() <= now();")"
  say "   accounts outside the trial window: $LOCKED"
  if [ "$LOCKED" = "0" ]; then
    say "   PASS -- no existing account has been cut off from sending."
  else
    say "   FAIL -- $LOCKED account(s) can no longer send a photo. The trial reset migration"
    say "        has not taken effect on this target. This is the failure this script exists"
    say "        to prevent."
    FAILED=1
  fi
else
  say "   NOT APPLICABLE -- $FN_DIR/_signup_trial_window.sql is not in this canonical set,"
  say "        so this wave does not ship the shutter trial gate and there is no window to"
  say "        fall outside of. This check arms itself automatically when that file lands."
fi

step "result"
if [ "$FAILED" -ne 0 ]; then
  die "the apply completed but the proof did NOT pass. Treat the target as suspect."
fi
say "all four proofs passed."
