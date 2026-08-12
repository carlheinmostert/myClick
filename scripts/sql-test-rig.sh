#!/usr/bin/env bash
#
# sql-test-rig.sh — build the SQL chain ONCE, then run tests and mutation proofs in seconds.
#
# WHY THIS EXISTS
#
# .github/workflows/supabase-sql-tests.yml builds a database from zero — 112 migrations in
# filename order, then the 187-file ADR-0050 canonical function set on top — and then runs
# supabase/tests/. Building that chain costs ~13s of SQL on a warm stack and ~42s from a cold
# `supabase start`. Running the whole suite against it costs ~6s.
#
# That ratio is the problem. An agent proving a test can actually FAIL has to break something,
# run, restore, run — and if each of those four steps rebuilds the chain, a proof that should
# take a second takes a minute, and a session with dozens of proofs burns hours.
#
# This script builds the chain once into a Postgres TEMPLATE database and then hands every test
# its OWN database, created from that template. CREATE DATABASE ... TEMPLATE is a file copy:
# measured at ~0.11s for this schema. So:
#
#     one test, chain already built .................... 0.5-0.7s
#     one mutation proof (break, run, restore, run) ..... 1-2s
#     full suite, every test isolated ................... 8.9-13.9s, or 3.4-10.1s at -j8
#
# HONEST ABOUT THE BASELINE
#
# The comparison that sells this is "1-2s against 128.9s of rebuilding from zero", and that is
# true — but it is the most expensive baseline available, and for the commonest case it is not
# the one you would otherwise have reached for. For a CANONICAL-FUNCTION edit you never had to
# rebuild anything: applying the broken file and then the pristine one straight onto an
# already-built shared database is a correct proof and costs ~0.4s. The rig is about 2x slower
# than that. What the rig buys over it is that nothing is left dirty when a restore is skipped
# or the process is killed, that proofs can run in parallel, and that a MIGRATION edit — where
# the in-place trick does not work at all — costs `rebuild` rather than a full cold boot.
#
# WHAT IS NOT TRADED AWAY
#
# The template is itself built from zero, by the same steps in the same order as CI. The
# from-zero guarantee is amortised, not abandoned. `up` and `rebuild` both apply the whole chain
# to a database that was asserted empty first.
#
# ISOLATION IS A SIDE EFFECT, AND IT IS REAL
#
# CI runs all test files against ONE shared database. That is safe today only because every file
# in supabase/tests/ happens to wrap itself in begin/rollback — audited 2026-08-12: 45 of 45
# files, no COMMIT anywhere, no statement outside the envelope. Nothing enforces that. A test
# that forgets the envelope, or a future test that needs to commit, silently starts feeding
# state to whatever runs next. Template-per-test removes the hazard rather than relying on it.
#
# ---------------------------------------------------------------------------------------------
# THIS SCRIPT DROPS DATABASES. IT WILL ONLY DO THAT TO A STACK IT CAN PROVE IS THIS CHECKOUT'S.
#
# One machine here routinely runs a dozen Supabase stacks at once, one per agent worktree, and
# `postgres` on 127.0.0.1:54322 is somebody's long-running stack, not a safe default. So:
#
#   - The connection is never guessed. If `supabase status` yields nothing and no live cached
#     URL exists and DB_URL is unset, the rig REFUSES and says how to fix it. There is no
#     fallback port.
#   - Whatever URL is resolved, the rig then proves the container publishing that port carries
#     the label com.supabase.cli.project=<project_id from THIS checkout's supabase/config.toml>.
#     A stack that is not this checkout's is refused before any statement is issued. Set
#     MYCLICK_RIG_ASSUME_OWNED=1 to assert ownership yourself (for a stack docker cannot see);
#     it announces itself every time.
#   - Nothing is destroyed until its replacement is proven to exist. `rebuild` mints a probe
#     database from the base snapshot and checks it is cold BEFORE it drops `postgres`.
#   - `drop` only removes databases named rig_*, and only bare identifiers.
#   - Everything the rig keeps in /tmp — the parked migrations, the config backup, the logs, the
#     URL cache — is namespaced per checkout, so two worktrees running at once cannot swap each
#     other's git-tracked files.
#
# ---------------------------------------------------------------------------------------------
# USAGE
#
#   scripts/sql-test-rig.sh up                 start the stack, build base + template (cold)
#   scripts/sql-test-rig.sh rebuild            rebuild the chain from zero, no stack restart
#                                              (use after editing a MIGRATION)
#   scripts/sql-test-rig.sh run [opts] [name…] run tests, each in its own fresh clone
#   scripts/sql-test-rig.sh clone [tag]        mint a throwaway clone and print its URL
#   scripts/sql-test-rig.sh drop <rig_db>|--all  drop a throwaway clone
#   scripts/sql-test-rig.sh status
#   scripts/sql-test-rig.sh down               stop AND DELETE this checkout's stack volume
#                                              (`supabase stop --no-backup`). That destroys the
#                                              base snapshot too, so the next command is `up`,
#                                              not `rebuild`.
#
#   run options:
#     -j N              run N tests in parallel (default 1)
#     --with FILE       apply FILE to each clone before the test. Repeatable.
#     --with-changed    apply every supabase/schema/functions/*.sql that git reports modified —
#                       unstaged, staged, or untracked. Each file applied once.
#     --expect-fail     invert the verdict: a test that FAILS passes. For mutation proofs.
#
#   `name` is a test file, a basename, or a basename PREFIX: `0097`, `0097_publish_stream_blob…`,
#   or supabase/tests/0097_….test.sql all select the same file.  No name means all of them.
#
#   environment:
#     DB_URL                     name the database yourself; skips discovery, still ownership-checked
#     MYCLICK_RIG_ASSUME_OWNED=1 assert the resolved stack is yours (skips the docker check)
#     MYCLICK_PARK_DIR           where migrations are parked while the stack boots empty
#     MYCLICK_RIG_TMPDIR         where the rig keeps its logs, config backup and URL cache
#     MYCLICK_TEMPLATE_DB / MYCLICK_BASE_DB   snapshot names (bare identifiers, not reserved)
#
# ---------------------------------------------------------------------------------------------
# THE MUTATION PROOF, WHICH IS THE WHOLE POINT
#
# A canonical-function edit never touches the template — it is applied to the throwaway clone,
# so there is nothing to restore in the database and nothing can leak into the next run:
#
#     $EDITOR supabase/schema/functions/publish_stream_blob.sql     # break the gate
#     scripts/sql-test-rig.sh run --with-changed --expect-fail 0097 # must report PASS
#     git checkout supabase/schema/functions/publish_stream_blob.sql
#     scripts/sql-test-rig.sh run 0097                              # must report PASS
#
# A MIGRATION edit changes the chain itself, so the template has to be rebuilt — `rebuild`,
# 15-30s measured depending on machine load, no stack restart.
#
# ---------------------------------------------------------------------------------------------
# WHAT THE STACK IMPOSES, AND WHY THE STEPS ARE IN THIS ORDER
#
#   - The chain is applied to `postgres` and nowhere else. Migration 0050 runs
#     `create extension if not exists pg_cron`, and pg_cron refuses to be created outside the
#     database named in cron.database_name (= postgres): "can only create extension in database
#     postgres". So the template cannot be built by applying the chain into a fresh database —
#     it must be a SNAPSHOT of `postgres` taken after the chain.
#   - CREATE DATABASE ... TEMPLATE src refuses while ANY session is connected to src, and must
#     itself be issued from some OTHER database. `template1` is the control database here: it
#     always exists, allows connections, and nothing in this stack uses it.
#   - The local stack keeps PostgREST (2 connections) and storage-api (1) permanently attached
#     to `postgres`, and both reconnect on a loop, so terminating them alone is racy. Every
#     snapshot therefore sets datallowconn=false FIRST to close the door, then terminates, then
#     copies, then re-opens. Both services reconnect on their own afterwards; the SQL tests never
#     use them. datallowconn lives in the catalogue, so a process killed inside that window would
#     leave the stack unable to boot — every command therefore checks for a shut door on the way
#     in and re-opens it.
#   - Both of those statements need superuser. `postgres` is NOT superuser in the local stack
#     (rolsuper = f); supabase_admin is. Snapshots run as supabase_admin.
#   - CREATE DATABASE ... TEMPLATE copies neither pg_db_role_setting nor datacl. `up` promotes the
#     stack's database-level settings (app.settings.jwt_secret and friends) to CLUSTER scope so
#     every clone inherits them; the database-level ACL cannot be promoted that way and is
#     reported by the canary rather than claimed to match.
#
# `supabase db reset` is not used and is not a goal — it re-seeds cluster globals and wipes the
# supabase_auth_admin grant that migration 0072 depends on, and #757's duplicate 0065 ordinal
# breaks its ledger regardless.
#
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

# Everything this rig keeps outside the checkout is keyed to the checkout, so two worktrees
# running at once cannot hand each other their migrations, their config.toml or their logs.
RIGKEY="$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
RIGTMP=${MYCLICK_RIG_TMPDIR:-/tmp/myclick-rig.$RIGKEY}
mkdir -p "$RIGTMP"

TMPL=${MYCLICK_TEMPLATE_DB:-myclick_tmpl}
BASE=${MYCLICK_BASE_DB:-myclick_base}
PARK=${MYCLICK_PARK_DIR:-$RIGTMP/migrations-parked}

say() { printf '%s\n' "$*"; }

# A database name reaches `drop database` and `create database` by string interpolation, so it
# has to be a bare identifier and it must not be one of the databases this rig may never touch.
assert_db_name() {
  local n="$1" what="$2"
  case "$n" in
    '' ) say "$what is empty. Refusing."; exit 1 ;;
    *[!A-Za-z0-9_]* ) say "$what is not a bare identifier: '$n'. Refusing — this name is interpolated into SQL."; exit 1 ;;
  esac
  case "$n" in
    postgres|template0|template1|_supabase|supabase_admin )
      say "$what is '$n', which this rig must never drop or overwrite. Refusing."; exit 1 ;;
  esac
}
assert_db_name "$TMPL" "MYCLICK_TEMPLATE_DB"
assert_db_name "$BASE" "MYCLICK_BASE_DB"
if [ "$TMPL" = "$BASE" ]; then say "MYCLICK_TEMPLATE_DB and MYCLICK_BASE_DB are both '$TMPL'. Refusing."; exit 1; fi

# --- psql -------------------------------------------------------------------------------
# Fail loud rather than silently doing nothing useful.
if command -v psql > /dev/null 2>&1; then
  PSQL=psql
elif [ -x /opt/homebrew/opt/libpq/bin/psql ]; then
  PSQL=/opt/homebrew/opt/libpq/bin/psql
elif [ -x /usr/local/opt/libpq/bin/psql ]; then
  PSQL=/usr/local/opt/libpq/bin/psql
else
  echo "psql not found. brew install libpq (it is keg-only; the rig will find it there)." >&2
  exit 1
fi

# --- one cleanup handler, not several ------------------------------------------------------
# Three things can be left half-done: `postgres` closed to connections mid-snapshot (which
# survives a restart and stops the whole stack booting), the migrations parked in /tmp, and
# config.toml left with [db.seed] disabled. Every one of them is reversed from ONE handler.
# Nested `trap - EXIT` in a helper used to delete whichever handler an outer caller had
# installed; there is now nothing to delete, only flags to flip.
RIG_DOOR_SHUT=0
RIG_PARKED=0
RIG_CONFIG_SAVED=0
rig_cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  if [ "$RIG_DOOR_SHUT" = "1" ] && [ -n "${CTL_URL:-}" ]; then
    "$PSQL" "$CTL_URL" -q -c 'alter database postgres with allow_connections true;' > /dev/null 2>&1 || true
    RIG_DOOR_SHUT=0
  fi
  if [ "$RIG_CONFIG_SAVED" = "1" ] && [ -f "$RIGTMP/config.toml.orig" ]; then
    mv "$RIGTMP/config.toml.orig" supabase/config.toml
    RIG_CONFIG_SAVED=0
    say "Put supabase/config.toml back."
  fi
  if [ "$RIG_PARKED" = "1" ]; then
    unpark_migrations
    RIG_PARKED=0
    say "Put supabase/migrations/ back from $PARK."
  fi
  exit $rc
}
trap rig_cleanup EXIT INT TERM

# --- connection strings ------------------------------------------------------------------
# Resolution order: an explicitly exported DB_URL, then this checkout's cached URL if it still
# answers, then `supabase status` in this checkout. If all three come up empty the rig refuses.
# It does NOT fall back to a port. (CI does not run this script — the workflow talks to psql
# directly — so there is no CI path relying on a default here.)
resolve_urls() {
  local fresh="${1:-}"
  local cache="$RIGTMP/dburl"
  DB_SOURCE=""
  if [ -n "${DB_URL:-}" ]; then DB_SOURCE="the DB_URL you exported"; fi
  # `supabase status` shells out to docker and costs ~0.7s. That is small once and absurd when an
  # agent runs a single test forty times in a row, so the answer is cached per checkout and
  # re-derived the moment it stops working. Answering is not proof of identity — ports get
  # recycled between stacks — so ownership is checked separately, below, every single time.
  if [ -z "${DB_URL:-}" ] && [ "$fresh" != "fresh" ] && [ -f "$cache" ]; then
    DB_URL="$(cat "$cache")"
    DB_SOURCE="the cached URL for this checkout ($cache)"
    "$PSQL" "$DB_URL" -t -A -c 'select 1' > /dev/null 2>&1 || { DB_URL=""; DB_SOURCE=""; }
  fi
  if [ -z "${DB_URL:-}" ]; then
    DB_URL="$(supabase status -o env 2>/dev/null | sed -n 's/^DB_URL="\(.*\)"$/\1/p' || true)"
    if [ -n "$DB_URL" ]; then
      DB_SOURCE="supabase status in $REPO"
      printf '%s' "$DB_URL" > "$cache"
    fi
  fi
  if [ -z "${DB_URL:-}" ]; then
    say "Cannot tell which database belongs to this checkout, so there is nothing safe to do."
    say "  checkout   : $REPO"
    say "  project_id : $(stack_project)   (supabase/config.toml)"
    say "  DB_URL     : unset"
    say "  cache      : $cache $([ -f "$cache" ] && echo '(present, but it does not answer)' || echo '(absent)')"
    say "  supabase status: no DB_URL — this checkout's stack is not running"
    say ""
    say "Start it:            scripts/sql-test-rig.sh up"
    say "Or name it yourself: DB_URL=postgresql://postgres:postgres@127.0.0.1:PORT/postgres scripts/sql-test-rig.sh ..."
    say ""
    say "Refusing to guess. The CLI default 127.0.0.1:54322 is where every Supabase stack on this"
    say "machine lands, and this rig drops databases."
    exit 1
  fi
  local hostport="${DB_URL#*@}"; hostport="${hostport%%/*}"
  HOSTPORT="$hostport"
  OWNER_BASE="postgresql://postgres:postgres@${hostport}"
  SUPER_URL="${SUPER_URL:-postgresql://supabase_admin:postgres@${hostport}/postgres}"
  CTL_URL="postgresql://supabase_admin:postgres@${hostport}/template1"
  assert_stack_is_ours
}

# The project this checkout owns, as the Supabase CLI itself understands it.
stack_project() {
  sed -n 's/^[[:space:]]*project_id[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' supabase/config.toml | head -1
}

# "Does something answer on this port" is a different question from "is this my stack", and only
# the second one is safe to act on. The CLI labels every container it starts with
# com.supabase.cli.project=<project_id>, so the answer is one docker call (~50ms).
assert_stack_is_ours() {
  local proj port mine other
  proj="$(stack_project)"
  port="${HOSTPORT##*:}"
  if [ "${MYCLICK_RIG_ASSUME_OWNED:-0}" = "1" ]; then
    say "MYCLICK_RIG_ASSUME_OWNED=1 — ownership check skipped; you have asserted ${HOSTPORT} is this checkout's stack."
    return 0
  fi
  if [ -z "$proj" ]; then
    say "supabase/config.toml has no project_id, so there is no way to tell whose stack ${HOSTPORT} is."
    say "Refusing to act on it."
    exit 1
  fi
  if ! command -v docker > /dev/null 2>&1; then
    say "docker is not on PATH, so ownership of ${HOSTPORT} cannot be proven."
    say "Refusing to act on a stack this rig cannot identify."
    say "If you are certain it is this checkout's: MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh ..."
    exit 1
  fi
  mine="$(docker ps --filter "publish=${port}" --filter "label=com.supabase.cli.project=${proj}" --format '{{.Names}}' 2>/dev/null | head -1)"
  if [ -n "$mine" ]; then RIG_STACK_CONTAINER="$mine"; return 0; fi
  other="$(docker ps --filter "publish=${port}" --format '{{.Names}}' 2>/dev/null | head -1)"
  rm -f "$RIGTMP/dburl"
  say "Refusing to act on ${HOSTPORT}: it is not this checkout's stack."
  say "  checkout        : $REPO"
  say "  project_id      : $proj   (supabase/config.toml)"
  say "  expected        : a container labelled com.supabase.cli.project=$proj publishing $port"
  say "  actually on $port: ${other:-nothing that docker can see}"
  say "  that URL came from: ${DB_SOURCE:-an unknown source}"
  say ""
  say "This rig drops and recreates databases. It does not do that to a stack it did not start."
  say "Start this checkout's stack with: scripts/sql-test-rig.sh up"
  exit 1
}

now() { python3 -c 'import time;print(time.time())'; }
mark() { python3 -c "import sys;print('  %-44s %7.2fs' % (sys.argv[1], float(sys.argv[2])))" "$1" "$(python3 -c "print($(now)-$2)")"; }

q()  { "$PSQL" "$1" -v ON_ERROR_STOP=1 -q -c "$2"; }
qt() { "$PSQL" "$1" -t -A -c "$2"; }

# A snapshot killed between "shut the door" and "open it again" leaves datallowconn=false in the
# catalogue, which survives `supabase stop`/`start` and stops auth, storage and PostgREST passing
# their health checks — the CLI then tears the stack back down and there is nothing left to
# connect to and fix. Check on the way in, from template1, which is never closed.
heal_allow_connections() {
  local a
  a="$(qt "$CTL_URL" "select coalesce((select datallowconn::text from pg_database where datname='postgres'),'absent');" 2>/dev/null || echo unknown)"
  if [ "$a" = "f" ]; then
    q "$CTL_URL" "alter database postgres with allow_connections true;"
    say "Repaired: 'postgres' on ${HOSTPORT} was closed to connections (a snapshot died mid-copy). Re-opened it."
  fi
}

# --- snapshot ----------------------------------------------------------------------------
# Copy `postgres` into $1, having first shut the door on the stack's reconnecting clients.
snapshot_from_postgres() {
  local target="$1"
  q "$CTL_URL" "alter database ${target} with is_template false;" 2>/dev/null || true
  q "$CTL_URL" "drop database if exists ${target};"
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  RIG_DOOR_SHUT=1          # rig_cleanup re-opens it on any exit, including Ctrl-C
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  q "$CTL_URL" "create database ${target} template postgres owner postgres;"
  q "$CTL_URL" "alter database postgres with allow_connections true;"
  RIG_DOOR_SHUT=0
  q "$CTL_URL" "alter database ${target} with is_template true;"
}

# CREATE DATABASE ... TEMPLATE does not copy pg_db_role_setting. The local stack sets
# app.settings.jwt_secret and app.settings.jwt_exp on the `postgres` DATABASE, so a clone loses
# them and any test reading one would behave differently on a clone than on the database CI uses
# — a difference no schema diff would show. Promote them to cluster scope, which every database
# inherits, including every clone. Same trick, and same reason, as the cluster-level role grant.
promote_db_settings_cluster_wide() {
  local stmts
  stmts="$(qt "$SUPER_URL" "
    select coalesce(string_agg(format('alter role all set %s = %L;', split_part(s,'=',1), substr(s, strpos(s,'=') + 1)), ' '), '')
      from pg_db_role_setting r
      join pg_database d on d.oid = r.setdatabase
      cross join lateral unnest(r.setconfig) as s
     where d.datname = 'postgres' and r.setrole = 0 and s like '%.%=%';")"
  if [ -n "$stmts" ]; then q "$SUPER_URL" "$stmts"; fi
}

# A clone is only useful if it is indistinguishable from the database it was copied from in every
# way a test can observe. It is NOT automatically so: `public` is owned by pg_database_owner,
# which resolves to the owner of the current database, so a clone created under the wrong owner
# has a different effective ACL while every catalogue row still looks identical; and CREATE
# DATABASE copies neither database-level settings nor the database ACL. Mint one throwaway clone
# and check the things that would otherwise fail silently or, worse, pass for the wrong reason.
verify_template() {
  local probe="rig_canary_$$" bad=0 a b ta fa k sv cv nset=0 sacl cacl
  q "$CTL_URL" "create database ${probe} template ${TMPL} owner postgres;"
  if [ "$(qt "${OWNER_BASE}/${probe}" "select has_schema_privilege('postgres','public','CREATE');")" != "t" ]; then
    say "CANARY FAILED: postgres cannot CREATE in public on a clone (check OWNER on CREATE DATABASE)."; bad=1
  fi
  a="$(qt "$DB_URL" "select count(*) from pg_tables where schemaname='public';")"
  b="$(qt "${OWNER_BASE}/${probe}" "select count(*) from pg_tables where schemaname='public';")"
  [ "$a" = "$b" ] || { say "CANARY FAILED: public tables source=$a clone=$b"; bad=1; }
  ta="$a"
  a="$(qt "$DB_URL" "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private');")"
  b="$(qt "${OWNER_BASE}/${probe}" "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private');")"
  [ "$a" = "$b" ] || { say "CANARY FAILED: functions source=$a clone=$b"; bad=1; }
  fa="$a"
  # Every custom (dotted) GUC this cluster sets, compared by EFFECTIVE value on both sides. This
  # is what promote_db_settings_cluster_wide exists to make true; assert it rather than assume it.
  while IFS= read -r k; do
    [ -z "$k" ] && continue
    sv="$(qt "$DB_URL" "select coalesce(current_setting('$k', true),'(unset)');")"
    cv="$(qt "${OWNER_BASE}/${probe}" "select coalesce(current_setting('$k', true),'(unset)');")"
    if [ "$sv" != "$cv" ]; then say "CANARY FAILED: setting $k  source='$sv'  clone='$cv'"; bad=1; fi
    nset=$((nset + 1))
  done < <(qt "$DB_URL" "select distinct split_part(s,'=',1) from pg_db_role_setting r cross join lateral unnest(r.setconfig) as s where r.setrole = 0 and s like '%.%=%';")
  # The database ACL is the one thing CREATE DATABASE cannot be made to carry across, and it
  # cannot be promoted to cluster scope either. Report it; do not claim it matches.
  sacl="$(qt "$DB_URL" "select coalesce(datacl::text,'(default)') from pg_database where datname=current_database();")"
  cacl="$(qt "${OWNER_BASE}/${probe}" "select coalesce(datacl::text,'(default)') from pg_database where datname=current_database();")"
  q "$CTL_URL" "drop database ${probe};"
  [ "$bad" = "0" ] || exit 1
  say "  canary: a clone matches the source (public-schema ACL, ${fa} functions, ${ta} public tables, ${nset} settings)"
  if [ "$sacl" != "$cacl" ]; then
    say "  canary: the DATABASE-level ACL is not copied by CREATE DATABASE and is not the same on a clone."
    say "          source=${sacl}  clone=${cacl}"
    say "          Inert for supabase/tests (nothing connects as those roles); named here so it is not a surprise."
  fi
}

assert_cold() {
  local n; n="$(qt "$DB_URL" "select count(*) from pg_tables where schemaname='public';")"
  if [ "$n" != "0" ]; then
    say "Expected an empty public schema before applying the chain, found $n tables."
    say "Refusing to build a template from state we did not apply."
    if [ "$RIG_PARKED" = "1" ]; then
      say "supabase/migrations/ is parked in $PARK right now and will be put back as this exits."
    fi
    exit 1
  fi
}

park_migrations() {
  mkdir -p "$PARK"
  # The park directory is per-checkout by default, but MYCLICK_PARK_DIR can point two checkouts
  # at one directory. Adopting a stranger's migrations into this tree overwrites git-tracked
  # files and leaves the other tree permanently empty, so refuse instead.
  if [ -f "$PARK/.owner" ]; then
    local owner; owner="$(cat "$PARK/.owner")"
    if [ "$owner" != "$REPO" ]; then
      say "$PARK holds migrations parked by a different checkout:"
      say "  that checkout : $owner"
      say "  this checkout : $REPO"
      say "Refusing to adopt them — they would overwrite this tree and empty that one."
      say "Let that checkout finish, or point this one elsewhere with MYCLICK_PARK_DIR."
      exit 1
    fi
  fi
  printf '%s' "$REPO" > "$PARK/.owner"
  # Anything already here is ours, left behind by a run that died. Take it back first.
  if compgen -G "$PARK/*.sql" > /dev/null; then mv "$PARK"/*.sql supabase/migrations/; fi
  local n; n="$(ls -1 supabase/migrations/*.sql 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$n" -lt 50 ]; then say "supabase/migrations/ has only $n files. Refusing to run."; exit 1; fi
  mv supabase/migrations/*.sql "$PARK"/
  RIG_PARKED=1     # rig_cleanup puts them back on ANY exit from here on
}
unpark_migrations() { if compgen -G "$PARK/*.sql" > /dev/null; then mv "$PARK"/*.sql supabase/migrations/; fi; }

apply_chain() {
  # Deviations A and C, then the chain, then the ADR-0050 canonical set — the same three things
  # in the same order as supabase-sql-tests.yml, for the same reasons (see that file's header).
  q "$DB_URL" 'create schema if not exists private;'
  q "$DB_URL" 'create or replace function private.dispatch_stream_notifications_from_cron() returns bigint language sql as $stub$ select 0::bigint $stub$;'
  local ts count f n
  ts=$(now); count=0
  for m in $(ls -1 "$PARK"/*.sql | sort); do
    if ! "$PSQL" "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$m" > "$RIGTMP/migration.log" 2>&1; then
      say "MIGRATION FAILED: $(basename "$m")"; cat "$RIGTMP/migration.log"; exit 1
    fi
    count=$((count + 1))
  done
  mark "$count migrations from zero" "$ts"
  unpark_migrations
  RIG_PARKED=0
  ts=$(now); n=0
  while IFS= read -r f; do
    if [ ! -f "$f" ]; then say "apply-order listed a missing file: $f"; exit 1; fi
    if ! "$PSQL" "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" > "$RIGTMP/canonical.log" 2>&1; then
      say "CANONICAL APPLY FAILED: $f"; cat "$RIGTMP/canonical.log"; exit 1
    fi
    n=$((n + 1))
  done < <(python3 scripts/sql_functions.py apply-order)
  if [ "$n" -eq 0 ]; then say "apply-order returned zero files. Refusing to build a template."; exit 1; fi
  mark "$n canonical function files" "$ts"
}

# --- commands ----------------------------------------------------------------------------
cmd_up() {
  local t0 ts; t0=$(now)
  park_migrations
  # The CLI's [db.seed] is the canonical function set. Seeding it onto the empty database we just
  # parked the migrations away from dies on the first %rowtype declaration, so disable it for this
  # start only and put the file straight back. Same shim as CI, same reason.
  cp supabase/config.toml "$RIGTMP/config.toml.orig"
  RIG_CONFIG_SAVED=1
  if sed --version > /dev/null 2>&1; then
    sed -i '/^\[db\.seed\]/,/^\[/ s/^enabled = true/enabled = false/' supabase/config.toml
  else
    sed -i '' '/^\[db\.seed\]/,/^\[/ s/^enabled = true/enabled = false/' supabase/config.toml
  fi
  ts=$(now)
  if ! supabase start -x studio,imgproxy,edge-runtime,logflare,vector,mailpit,realtime,postgres-meta > "$RIGTMP/start.log" 2>&1; then
    cat "$RIGTMP/start.log"; exit 1     # rig_cleanup restores config.toml and the migrations
  fi
  mv "$RIGTMP/config.toml.orig" supabase/config.toml
  RIG_CONFIG_SAVED=0
  mark "supabase start" "$ts"
  # We have just started this checkout's stack; ask it directly rather than trusting a cache that
  # may name a port some other project has since taken over.
  resolve_urls fresh
  heal_allow_connections
  assert_cold
  # Deviation B is a CLUSTER-level role grant, so it covers `postgres` and every clone at once.
  q "$SUPER_URL" 'grant supabase_auth_admin to postgres;'
  promote_db_settings_cluster_wide
  ts=$(now); snapshot_from_postgres "$BASE"; mark "snapshot $BASE (cold)" "$ts"
  apply_chain
  ts=$(now); snapshot_from_postgres "$TMPL"; mark "snapshot $TMPL (built)" "$ts"
  verify_template
  mark "TOTAL" "$t0"
  say "Template ready. scripts/sql-test-rig.sh run"
}

# Prove, before anything is destroyed, that the base snapshot exists AND can actually produce the
# cold `postgres` this is about to drop. A count(*) would only prove a catalogue row; minting a
# throwaway from it and looking inside proves the replacement.
assert_base_restorable() {
  local n probe="rig_baseprobe_$$" tables
  n="$(qt "$CTL_URL" "select count(*) from pg_database where datname='${BASE}';")"
  if [ "$n" != "1" ]; then
    say "There is no base snapshot '${BASE}' on ${HOSTPORT}."
    say "'rebuild' works by dropping 'postgres' and recreating it from that snapshot. Without the"
    say "snapshot the drop would leave this stack with no primary database and no way back —"
    say "'rebuild' itself could not repair it, because its first statement assumes 'postgres' exists."
    say "Refusing to drop 'postgres' with nothing to put back."
    say ""
    say "This is exactly the state 'down' leaves behind: 'supabase stop --no-backup' deletes the"
    say "volume and '${BASE}' with it. Build it again: scripts/sql-test-rig.sh up"
    exit 1
  fi
  q "$CTL_URL" "drop database if exists ${probe};"
  if ! q "$CTL_URL" "create database ${probe} template ${BASE} owner postgres;"; then
    say "'${BASE}' exists but a database cannot be created from it, so it is not a usable replacement."
    say "Refusing to drop 'postgres'. Rebuild the stack from scratch: scripts/sql-test-rig.sh down && up"
    exit 1
  fi
  tables="$(qt "${OWNER_BASE}/${probe}" "select count(*) from pg_tables where schemaname='public';")"
  q "$CTL_URL" "drop database ${probe};"
  if [ "$tables" != "0" ]; then
    say "'${BASE}' is not a COLD snapshot — a database made from it already has $tables public tables."
    say "Restoring 'postgres' from it would not be a from-zero rebuild. Refusing."
    say "Rebuild the stack from scratch: scripts/sql-test-rig.sh down && up"
    exit 1
  fi
}

cmd_rebuild() {
  resolve_urls
  heal_allow_connections
  local t0 ts; t0=$(now)
  # Restore `postgres` from the cold base snapshot instead of restarting the stack. The SQL costs
  # about what it costs in CI; what `rebuild` saves is the ~30s Docker boot around it.
  assert_base_restorable
  # The database-level ACL and settings of `postgres` are not carried by CREATE DATABASE, so
  # capture them now and replay them onto the recreated database — otherwise every rebuild
  # quietly strips the developer's own stack of state the rig never put there.
  local saved_grants saved_settings
  saved_grants="$(qt "$CTL_URL" "
    select coalesce(string_agg(format('grant %s on database postgres to %s;', privs, grantee), ' '), '')
      from (select string_agg(distinct x.privilege_type, ', ') as privs,
                   case when x.grantee = 0 then 'public' else quote_ident(pr.rolname) end as grantee
              from pg_database d
              cross join lateral aclexplode(d.datacl) x
              left join pg_roles pr on pr.oid = x.grantee
             where d.datname = 'postgres'
             group by x.grantee, pr.rolname) g;")"
  saved_settings="$(qt "$CTL_URL" "
    select coalesce(string_agg(format('alter database postgres set %s = %L;', split_part(s,'=',1), substr(s, strpos(s,'=') + 1)), ' '), '')
      from pg_db_role_setting r
      join pg_database d on d.oid = r.setdatabase
      cross join lateral unnest(r.setconfig) as s
     where d.datname = 'postgres' and r.setrole = 0;")"
  ts=$(now)
  q "$CTL_URL" "alter database ${TMPL} with is_template false;" 2>/dev/null || true
  q "$CTL_URL" "drop database if exists ${TMPL};"
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  RIG_DOOR_SHUT=1          # rig_cleanup re-opens it on any exit, including Ctrl-C
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  q "$CTL_URL" "drop database postgres;"
  q "$CTL_URL" "create database postgres template ${BASE} owner postgres;"
  RIG_DOOR_SHUT=0
  if [ -n "$saved_grants" ]; then q "$CTL_URL" "$saved_grants"; fi
  if [ -n "$saved_settings" ]; then q "$CTL_URL" "$saved_settings"; fi
  promote_db_settings_cluster_wide
  mark "restore cold postgres from $BASE" "$ts"
  assert_cold
  park_migrations
  apply_chain
  ts=$(now); snapshot_from_postgres "$TMPL"; mark "snapshot $TMPL" "$ts"
  verify_template
  mark "TOTAL" "$t0"
}

# Prints matching paths, or nothing. Matching is an anchored prefix of the BASENAME, not a regex
# anywhere in the path — `00.7` used to quietly match two unrelated files. The caller decides what
# an empty answer means; an `exit` here would be swallowed by the process substitution calling it.
resolve_test() {
  local want="$1" b f
  if [ -f "$want" ]; then printf '%s\n' "$want"; return; fi
  b="$(basename "$want" .test.sql)"
  for f in supabase/tests/*.test.sql; do
    case "$(basename "$f")" in "$b"*) printf '%s\n' "$f" ;; esac
  done
}

cmd_run() {
  local jobs=1 expect_fail=0; local -a withs=() names=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -j) jobs="$2"; shift 2 ;;
      --with) withs+=("$2"); shift 2 ;;
      --with-changed)
        # Unstaged, staged AND untracked — a brand-new canonical function used to be skipped
        # from a proof that claims to cover every change. sort -u so a file that is both staged
        # and further modified is applied once, not twice.
        while IFS= read -r f; do [ -n "$f" ] && withs+=("$f"); done \
          < <( { git diff --name-only -- supabase/schema/functions
                 git diff --cached --name-only -- supabase/schema/functions
                 git ls-files --others --exclude-standard -- supabase/schema/functions; } | sort -u )
        shift ;;
      --expect-fail) expect_fail=1; shift ;;
      *) names+=("$1"); shift ;;
    esac
  done
  resolve_urls
  # One round trip answers both questions: is the template there, and did some earlier run die
  # with `postgres` shut. Folding them together keeps the single-test path at one extra query.
  local probe tmpl_n allowconn
  probe="$(qt "$CTL_URL" "select (select count(*) from pg_database where datname='${TMPL}')::text || ' ' || coalesce((select datallowconn::text from pg_database where datname='postgres'),'absent');")"
  tmpl_n="${probe%% *}"; allowconn="${probe##* }"
  if [ "$allowconn" = "f" ]; then
    q "$CTL_URL" "alter database postgres with allow_connections true;"
    say "Repaired: 'postgres' on ${HOSTPORT} was closed to connections (a snapshot died mid-copy). Re-opened it."
  fi
  if [ "$tmpl_n" != "1" ]; then
    say "No template '${TMPL}' on ${HOSTPORT}. Run: scripts/sql-test-rig.sh up"; exit 1
  fi
  local -a files=()
  if [ "${#names[@]}" -eq 0 ]; then
    while IFS= read -r f; do files+=("$f"); done < <(ls -1 supabase/tests/*.test.sql)
  else
    for n in "${names[@]}"; do
      local before=${#files[@]}
      while IFS= read -r f; do [ -n "$f" ] && files+=("$f"); done < <(resolve_test "$n")
      if [ "${#files[@]}" -eq "$before" ]; then
        say "No test in supabase/tests/ matches '$n'. Refusing to run a smaller suite than you asked for."
        exit 1
      fi
    done
    # Naming the same file twice (directly, or via two overlapping prefixes) used to run it twice.
    local -a uniq=()
    while IFS= read -r f; do [ -n "$f" ] && uniq+=("$f"); done < <(printf '%s\n' "${files[@]}" | awk '!seen[$0]++')
    files=("${uniq[@]}")
  fi
  if [ "${#files[@]}" -eq 0 ]; then say "No test files. Refusing to report success."; exit 1; fi

  mkdir -p "$RIGTMP/logs"
  export PSQL CTL_URL OWNER_BASE TMPL expect_fail
  export RIG_LOGDIR="$RIGTMP/logs"
  export RIG_WITH="$(printf '%s\n' "${withs[@]+"${withs[@]}"}" | tr '\n' '|')"

  local t0; t0=$(now)
  printf '%s\n' "${files[@]}" | xargs -P "$jobs" -I{} bash -c '
    t="$1"
    name="$(basename "$t" .test.sql)"
    db="rig_$(printf "%s%s" "$name" "$$" | cksum | cut -d" " -f1)_$$"
    log="$RIG_LOGDIR/$name.log"
    # OWNER postgres is load-bearing, not tidiness. The `public` schema is owned by the special
    # role pg_database_owner, which resolves to the owner of the CURRENT database. Clone without
    # it and the clone is owned by supabase_admin (the role issuing CREATE DATABASE), so
    # `postgres` silently loses CREATE on public and any test that creates an object fails with
    # "permission denied for schema public" — a difference from the source that no schema diff
    # would show.
    if ! "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database $db template $TMPL owner postgres;" > "$log" 2>&1; then
      printf "%-58s CLONE-FAIL\n" "$name"; cat "$log"; exit 1
    fi
    ok=1
    IFS="|" read -r -a ws <<< "$RIG_WITH"
    for w in "${ws[@]}"; do
      [ -z "$w" ] && continue
      if ! "$PSQL" "$OWNER_BASE/$db" -v ON_ERROR_STOP=1 -q -f "$w" >> "$log" 2>&1; then
        printf "%-58s WITH-FAIL  %s\n" "$name" "$w"; ok=0; break
      fi
    done
    verdict=""
    if [ "$ok" = "1" ]; then
      if "$PSQL" "$OWNER_BASE/$db" -v ON_ERROR_STOP=1 -f "$t" >> "$log" 2>&1; then raw=PASS; else raw=FAIL; fi
      if [ "$expect_fail" = "1" ]; then
        # Inverted: the test is SUPPOSED to fail. A test that still passes has not been proven.
        if [ "$raw" = "FAIL" ]; then verdict="PASS (failed as expected)"; else verdict="FAIL (still passes — the mutation did not bite)"; fi
      else
        verdict="$raw"
      fi
    else
      verdict="FAIL"
    fi
    # A clone that will not drop is a leak, and a silent leak is how a stack fills up.
    if ! "$PSQL" "$CTL_URL" -q -c "drop database $db;" > /dev/null 2>&1; then
      printf "    LEFT BEHIND: %s (drop failed; bin it with scripts/sql-test-rig.sh drop --all)\n" "$db"
    fi
    printf "%-58s %s\n" "$name" "$verdict"
    case "$verdict" in PASS*) exit 0 ;; *) printf "%s\n" "--- $name ---"; tail -25 "$log"; exit 1 ;; esac
  ' _ {} && rc=0 || rc=1
  # "requested", not "ran": an interrupted run reaches this line having run fewer than it asked for.
  mark "TOTAL (${#files[@]} files requested, -j $jobs)" "$t0"
  return $rc
}

cmd_clone() {
  resolve_urls
  heal_allow_connections
  local tag="${1:-scratch}"
  case "$tag" in *[!A-Za-z0-9_]* ) say "clone tag must be letters, digits or underscore: '$tag'. Refusing."; exit 1 ;; esac
  local db="rig_${tag}_$$"
  q "$CTL_URL" "create database ${db} template ${TMPL} owner postgres;"
  say "${OWNER_BASE}/${db}"
}

cmd_drop() {
  resolve_urls
  heal_allow_connections
  if [ "${1:-}" = "--all" ]; then
    while IFS= read -r d; do [ -n "$d" ] && q "$CTL_URL" "drop database ${d};" && say "dropped $d"; done \
      < <(qt "$CTL_URL" "select datname from pg_database where datname like 'rig\\_%';")
  else
    local d="${1:?db name}"
    # `drop` bins throwaway clones. It is not a general database-deleting tool, and its argument
    # is interpolated straight into SQL, so it takes a bare rig_ identifier or nothing.
    case "$d" in
      rig_*) ;;
      *) say "'drop' only removes this rig's throwaway clones, which are all named rig_*."
         say "Refusing to drop '$d'. Use --all to bin every rig_ clone on this stack."; exit 1 ;;
    esac
    case "$d" in
      *[!A-Za-z0-9_]* ) say "'$d' is not a bare database name, and this argument is interpolated into SQL. Refusing."; exit 1 ;;
    esac
    q "$CTL_URL" "drop database ${d};"
    say "dropped $d"
  fi
}

cmd_status() {
  resolve_urls
  heal_allow_connections
  say "checkout $REPO -> project $(stack_project) -> ${HOSTPORT}${RIG_STACK_CONTAINER:+ (container $RIG_STACK_CONTAINER)}"
  "$PSQL" "$CTL_URL" -c "select datname, datistemplate, pg_size_pretty(pg_database_size(datname)) as size from pg_database where datname in ('postgres','${BASE}','${TMPL}') or datname like 'rig\\_%' order by datname;"
}

cmd_down() {
  local proj before after
  proj="$(stack_project)"
  if [ -z "$proj" ]; then say "supabase/config.toml has no project_id; there is no stack to stop."; exit 1; fi
  say "Stopping this checkout's stack: project '$proj'."
  say "'supabase stop --no-backup' DELETES the database volume, so the '$BASE' and '$TMPL'"
  say "snapshots go with it. 'rebuild' needs '$BASE' — after this the next command is 'up'."
  before="$(docker ps -q --filter "label=com.supabase.cli.project=${proj}" 2>/dev/null | wc -l | tr -d ' ')"
  supabase stop --no-backup
  after="$(docker ps -q --filter "label=com.supabase.cli.project=${proj}" 2>/dev/null | wc -l | tr -d ' ')"
  rm -f "$RIGTMP/dburl"
  say "containers for '$proj': $before before, $after after."
  if [ "$after" != "0" ]; then
    say "Still running. 'supabase stop' reported success but this project did not stop — check"
    say "that supabase/config.toml's project_id is the stack you meant."
    exit 1
  fi
}

# Everything above this line is definitions, so the file can be sourced by its own tests.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
case "${1:-}" in
  up)      shift; cmd_up "$@" ;;
  rebuild) shift; cmd_rebuild "$@" ;;
  run)     shift; cmd_run "$@" ;;
  clone)   shift; cmd_clone "$@" ;;
  drop)    shift; cmd_drop "$@" ;;
  status)  shift; cmd_status "$@" ;;
  down)    shift; cmd_down "$@" ;;
  # Print the whole header, however long it grows — a fixed line range silently truncated the
  # moment anyone inserted a line.
  ""|-h|--help) awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "${BASH_SOURCE[0]}" ;;
  *) say "unknown command: $1"; exit 1 ;;
esac
fi
