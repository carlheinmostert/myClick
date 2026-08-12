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
#     one test, chain already built .................... 0.27-0.46s
#     one mutation proof (break, run, restore, run) ..... 1.2s   (128.9s rebuilding from zero)
#     full suite, every test isolated ................... 8.9-13.9s, or 3.4-10.1s at -j8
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
# USAGE
#
#   scripts/sql-test-rig.sh up                 start the stack, build base + template (cold)
#   scripts/sql-test-rig.sh rebuild            rebuild the chain from zero, no stack restart
#                                              (use after editing a MIGRATION)
#   scripts/sql-test-rig.sh run [opts] [name…] run tests, each in its own fresh clone
#   scripts/sql-test-rig.sh clone [tag]        mint a throwaway clone and print its URL
#   scripts/sql-test-rig.sh drop <db>|--all    drop a throwaway clone
#   scripts/sql-test-rig.sh status
#   scripts/sql-test-rig.sh down               stop the stack
#
#   run options:
#     -j N              run N tests in parallel (default 1)
#     --with FILE       apply FILE to each clone before the test. Repeatable.
#     --with-changed    apply every supabase/schema/functions/*.sql that git reports modified
#     --expect-fail     invert the verdict: a test that FAILS passes. For mutation proofs.
#
#   `name` is a test file, a basename, or a prefix: `0097`, `0097_publish_stream_blob…`,
#   or supabase/tests/0097_….test.sql all select the same file. No name means all of them.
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
# 13.5-15.6s measured, no stack restart.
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
#     use them.
#   - Both of those statements need superuser. `postgres` is NOT superuser in the local stack
#     (rolsuper = f); supabase_admin is. Snapshots run as supabase_admin.
#
# `supabase db reset` is not used and is not a goal — it re-seeds cluster globals and wipes the
# supabase_auth_admin grant that migration 0072 depends on, and #757's duplicate 0065 ordinal
# breaks its ledger regardless.
#
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

TMPL=${MYCLICK_TEMPLATE_DB:-myclick_tmpl}
BASE=${MYCLICK_BASE_DB:-myclick_base}
PARK=${MYCLICK_PARK_DIR:-/tmp/myclick-migrations-parked}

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

# --- connection strings ------------------------------------------------------------------
# DB_URL may be preset (CI does). Otherwise ask the running stack, then fall back to the
# documented local default.
resolve_urls() {
  # `supabase status` shells out to docker and costs ~0.7s. That is small once and absurd when an
  # agent runs a single test forty times in a row, so the answer is cached per checkout and
  # re-derived the moment it stops working.
  local cache="/tmp/myclick-rig-dburl.$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
  if [ -z "${DB_URL:-}" ] && [ -f "$cache" ]; then
    DB_URL="$(cat "$cache")"
    "$PSQL" "$DB_URL" -t -A -c 'select 1' > /dev/null 2>&1 || DB_URL=""
  fi
  if [ -z "${DB_URL:-}" ]; then
    DB_URL="$(supabase status -o env 2>/dev/null | sed -n 's/^DB_URL="\(.*\)"$/\1/p' || true)"
    [ -n "$DB_URL" ] && printf '%s' "$DB_URL" > "$cache"
  fi
  DB_URL="${DB_URL:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}"
  local hostport="${DB_URL#*@}"; hostport="${hostport%%/*}"
  OWNER_BASE="postgresql://postgres:postgres@${hostport}"
  SUPER_URL="${SUPER_URL:-postgresql://supabase_admin:postgres@${hostport}/postgres}"
  CTL_URL="postgresql://supabase_admin:postgres@${hostport}/template1"
}

now() { python3 -c 'import time;print(time.time())'; }
say() { printf '%s\n' "$*"; }
mark() { python3 -c "import sys;print('  %-44s %7.2fs' % (sys.argv[1], float(sys.argv[2])))" "$1" "$(python3 -c "print($(now)-$2)")"; }

q()  { "$PSQL" "$1" -v ON_ERROR_STOP=1 -q -c "$2"; }
qt() { "$PSQL" "$1" -t -A -c "$2"; }

# --- snapshot ----------------------------------------------------------------------------
# Copy `postgres` into $1, having first shut the door on the stack's reconnecting clients.
snapshot_from_postgres() {
  local target="$1"
  q "$CTL_URL" "alter database ${target} with is_template false;" 2>/dev/null || true
  q "$CTL_URL" "drop database if exists ${target};"
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  # Re-open the door even if the copy fails, or the stack is wedged for the rest of the session.
  # shellcheck disable=SC2064
  trap "\"$PSQL\" \"$CTL_URL\" -q -c 'alter database postgres with allow_connections true;' >/dev/null 2>&1 || true" EXIT
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  q "$CTL_URL" "create database ${target} template postgres owner postgres;"
  q "$CTL_URL" "alter database postgres with allow_connections true;"
  trap - EXIT
  q "$CTL_URL" "alter database ${target} with is_template true;"
}

# A clone is only useful if it is indistinguishable from the database it was copied from. It is
# NOT automatically so: `public` is owned by pg_database_owner, which resolves to the owner of the
# current database, so a clone created under the wrong owner has a different effective ACL while
# every catalogue row still looks identical. Mint one throwaway clone and check the things that
# would otherwise fail silently or, worse, pass for the wrong reason.
verify_template() {
  local probe="rig_canary_$$" bad=0 a b ta fa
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
  q "$CTL_URL" "drop database ${probe};"
  fa="$a"
  [ "$bad" = "0" ] || exit 1
  say "  canary: a clone matches the source (ACL, ${fa} functions, ${ta} public tables)"
}

assert_cold() {
  local n; n="$(qt "$DB_URL" "select count(*) from pg_tables where schemaname='public';")"
  if [ "$n" != "0" ]; then
    say "Expected an empty public schema before applying the chain, found $n tables."
    say "Refusing to build a template from state we did not apply."
    exit 1
  fi
}

park_migrations() {
  mkdir -p "$PARK"
  if compgen -G "$PARK/*.sql" > /dev/null; then mv "$PARK"/*.sql supabase/migrations/; fi
  local n; n="$(ls -1 supabase/migrations/*.sql 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$n" -lt 50 ]; then say "supabase/migrations/ has only $n files. Refusing to run."; exit 1; fi
  mv supabase/migrations/*.sql "$PARK"/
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
    if ! "$PSQL" "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$m" > /tmp/myclick-rig-migration.log 2>&1; then
      say "MIGRATION FAILED: $(basename "$m")"; cat /tmp/myclick-rig-migration.log; unpark_migrations; exit 1
    fi
    count=$((count + 1))
  done
  mark "$count migrations from zero" "$ts"
  unpark_migrations
  ts=$(now); n=0
  while IFS= read -r f; do
    if [ ! -f "$f" ]; then say "apply-order listed a missing file: $f"; exit 1; fi
    if ! "$PSQL" "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" > /tmp/myclick-rig-canonical.log 2>&1; then
      say "CANONICAL APPLY FAILED: $f"; cat /tmp/myclick-rig-canonical.log; exit 1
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
  cp supabase/config.toml /tmp/myclick-rig-config.toml.orig
  if sed --version > /dev/null 2>&1; then
    sed -i '/^\[db\.seed\]/,/^\[/ s/^enabled = true/enabled = false/' supabase/config.toml
  else
    sed -i '' '/^\[db\.seed\]/,/^\[/ s/^enabled = true/enabled = false/' supabase/config.toml
  fi
  ts=$(now)
  if ! supabase start -x studio,imgproxy,edge-runtime,logflare,vector,mailpit,realtime,postgres-meta > /tmp/myclick-rig-start.log 2>&1; then
    cat /tmp/myclick-rig-start.log; mv /tmp/myclick-rig-config.toml.orig supabase/config.toml; unpark_migrations; exit 1
  fi
  mv /tmp/myclick-rig-config.toml.orig supabase/config.toml
  mark "supabase start" "$ts"
  resolve_urls
  assert_cold
  # Deviation B is a CLUSTER-level role grant, so it covers `postgres` and every clone at once.
  q "$SUPER_URL" 'grant supabase_auth_admin to postgres;'
  ts=$(now); snapshot_from_postgres "$BASE"; mark "snapshot $BASE (cold)" "$ts"
  apply_chain
  ts=$(now); snapshot_from_postgres "$TMPL"; mark "snapshot $TMPL (built)" "$ts"
  verify_template
  mark "TOTAL" "$t0"
  say "Template ready. scripts/sql-test-rig.sh run"
}

cmd_rebuild() {
  resolve_urls
  local t0 ts; t0=$(now)
  # Restore `postgres` from the cold base snapshot instead of restarting the stack. This is what
  # makes a from-zero rebuild cost seconds: the expensive part was never the SQL, it was the boot.
  ts=$(now)
  q "$CTL_URL" "alter database ${TMPL} with is_template false;" 2>/dev/null || true
  q "$CTL_URL" "drop database if exists ${TMPL};"
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  # shellcheck disable=SC2064
  trap "\"$PSQL\" \"$CTL_URL\" -q -c 'alter database postgres with allow_connections true;' >/dev/null 2>&1 || true" EXIT
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  q "$CTL_URL" "drop database postgres;"
  q "$CTL_URL" "create database postgres template ${BASE} owner postgres;"
  trap - EXIT
  mark "restore cold postgres from $BASE" "$ts"
  assert_cold
  park_migrations
  apply_chain
  ts=$(now); snapshot_from_postgres "$TMPL"; mark "snapshot $TMPL" "$ts"
  verify_template
  mark "TOTAL" "$t0"
}

# Prints matching paths, or nothing. The caller decides what an empty answer means — a `exit`
# here would be swallowed by the command substitution that calls it.
resolve_test() {
  local want="$1"
  if [ -f "$want" ]; then printf '%s\n' "$want"; return; fi
  ls -1 supabase/tests/*.test.sql | grep -E "/$(basename "$want" .test.sql)" || true
}

cmd_run() {
  local jobs=1 expect_fail=0; local -a withs=() names=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -j) jobs="$2"; shift 2 ;;
      --with) withs+=("$2"); shift 2 ;;
      --with-changed)
        while IFS= read -r f; do [ -n "$f" ] && withs+=("$f"); done \
          < <(git diff --name-only -- supabase/schema/functions; git diff --cached --name-only -- supabase/schema/functions)
        shift ;;
      --expect-fail) expect_fail=1; shift ;;
      *) names+=("$1"); shift ;;
    esac
  done
  resolve_urls
  if [ "$(qt "$CTL_URL" "select count(*) from pg_database where datname='${TMPL}';")" != "1" ]; then
    say "No template '${TMPL}'. Run: scripts/sql-test-rig.sh up"; exit 1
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
  fi
  if [ "${#files[@]}" -eq 0 ]; then say "No test files. Refusing to report success."; exit 1; fi

  mkdir -p /tmp/myclick-rig-logs
  export PSQL CTL_URL OWNER_BASE TMPL expect_fail
  export RIG_WITH="$(printf '%s\n' "${withs[@]+"${withs[@]}"}" | tr '\n' '|')"

  local t0; t0=$(now)
  printf '%s\n' "${files[@]}" | xargs -P "$jobs" -I{} bash -c '
    t="$1"
    name="$(basename "$t" .test.sql)"
    db="rig_$(printf "%s%s" "$name" "$$" | cksum | cut -d" " -f1)_$$"
    log="/tmp/myclick-rig-logs/$name.log"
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
    "$PSQL" "$CTL_URL" -q -c "drop database $db;" > /dev/null 2>&1
    printf "%-58s %s\n" "$name" "$verdict"
    case "$verdict" in PASS*) exit 0 ;; *) printf "%s\n" "--- $name ---"; tail -25 "$log"; exit 1 ;; esac
  ' _ {} && rc=0 || rc=1
  mark "TOTAL (${#files[@]} files, -j $jobs)" "$t0"
  return $rc
}

cmd_clone() {
  resolve_urls
  local db="rig_${1:-scratch}_$$"
  q "$CTL_URL" "create database ${db} template ${TMPL} owner postgres;"
  say "${OWNER_BASE}/${db}"
}

cmd_drop() {
  resolve_urls
  if [ "${1:-}" = "--all" ]; then
    while IFS= read -r d; do [ -n "$d" ] && q "$CTL_URL" "drop database ${d};" && say "dropped $d"; done \
      < <(qt "$CTL_URL" "select datname from pg_database where datname like 'rig\\_%';")
  else
    q "$CTL_URL" "drop database ${1:?db name};"
  fi
}

cmd_status() {
  resolve_urls
  "$PSQL" "$CTL_URL" -c "select datname, datistemplate, pg_size_pretty(pg_database_size(datname)) as size from pg_database where datname in ('postgres','${BASE}','${TMPL}') or datname like 'rig\\_%' order by datname;"
}

case "${1:-}" in
  up)      shift; cmd_up "$@" ;;
  rebuild) shift; cmd_rebuild "$@" ;;
  run)     shift; cmd_run "$@" ;;
  clone)   shift; cmd_clone "$@" ;;
  drop)    shift; cmd_drop "$@" ;;
  status)  shift; cmd_status "$@" ;;
  down)    shift; supabase stop --no-backup ;;
  ""|-h|--help) sed -n '2,95p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
  *) say "unknown command: $1"; exit 1 ;;
esac
