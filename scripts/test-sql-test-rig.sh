#!/bin/sh
#
# test-sql-test-rig.sh — regression tests for scripts/sql-test-rig.sh.
#
# WHY THIS EXISTS
#
# sql-test-rig.sh drops databases. It shipped with two ways to destroy a database that did not
# belong to it, and both were hit live during review, because the script had no tests at all and
# CI does not run it (grep -rn "sql-test-rig" .github/ finds only prose in comments).
#
# HOW IT RUNS WITHOUT A DATABASE
#
# Every dangerous thing the rig does is a string it hands to `psql`, `supabase` or `docker`, and
# it finds all three on PATH. So fake ones that record their arguments and never open a socket are
# a complete test double for its entire destructive surface. Each test builds a throwaway repo
# under mktemp, copies the rig into it (so $REPO resolves to the fixture and the rig cannot reach
# a real checkout), and asserts on the TRANSCRIPT of statements and on the fixture's files.
#
# The two assertions that would have caught the shipped defects are properties, not string
# matches, so they survive rewording and catch a reintroduction anywhere in the file:
#
#   - PORT PROVENANCE: every connection URL the rig emits carries a host:port the fixture
#     supplied. With nothing to resolve, the transcript must be EMPTY — it must refuse before
#     touching anything, not after.
#   - GUARD BEFORE ACTION: no statement that destroys X may appear before a statement proving
#     X's replacement exists. With the base snapshot absent, `rebuild` must exit non-zero and
#     `drop database postgres` must appear ZERO times.
#
# Every refusal test is paired with an anti-vacuity control, or a script that refused everything
# would pass.
#
# Pure POSIX sh + python3. No Postgres, no Docker, no stack. Runs in about a second.
#
# Run: scripts/test-sql-test-rig.sh   (exit 0 = all assertions passed)

set -eu

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
RIG="$SELF_DIR/sql-test-rig.sh"
SHIMS="$SELF_DIR/test-sql-test-rig-shims"
PORT=59999
PROJECT=fixtureproj
LIVE_URL="postgresql://postgres:postgres@127.0.0.1:$PORT/postgres"

FAILS=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (want '$2' got '$1')"; fi; }
assert_ne() { if [ "$1" != "$2" ]; then pass "$3"; else fail "$3 (did not want '$2')"; fi; }
assert_contains() {
    if printf '%s' "$1" | grep -q -- "$2"; then pass "$3"; else fail "$3 (output lacks '$2')"; fi
}
assert_absent() {
    if printf '%s' "$1" | grep -q -- "$2"; then fail "$3 (output contains '$2')"; else pass "$3"; fi
}

# --- fixture -------------------------------------------------------------------------------

# make_fixture — echoes the path of a throwaway repo root with the rig and the shims installed.
make_fixture() {
    _f=$(mktemp -d)
    mkdir -p "$_f/scripts" "$_f/bin" "$_f/supabase/migrations" "$_f/supabase/tests" "$_f/supabase/schema/functions"
    cp "$RIG" "$_f/scripts/sql-test-rig.sh"
    cp "$SHIMS/psql" "$SHIMS/supabase" "$SHIMS/docker" "$_f/bin/"
    chmod +x "$_f/bin/psql" "$_f/bin/supabase" "$_f/bin/docker"
    cat > "$_f/scripts/sql_functions.py" <<'PY'
import sys
if len(sys.argv) > 1 and sys.argv[1] == "apply-order":
    print("supabase/schema/functions/alpha.sql")
    print("supabase/schema/functions/beta.sql")
PY
    printf 'project_id = "%s"\n\n[db.seed]\nenabled = true\nsql_paths = []\n' "$PROJECT" > "$_f/supabase/config.toml"
    _i=1
    while [ "$_i" -le 60 ]; do
        printf 'select 1;\n' > "$_f/supabase/migrations/$(printf '%04d' "$_i")_m.sql"
        _i=$((_i + 1))
    done
    for _t in 0097_alpha_gate 0111_beta_gate 0112_gamma_gate; do
        printf 'select 1;\n' > "$_f/supabase/tests/$_t.test.sql"
    done
    printf 'select 1;\n' > "$_f/supabase/schema/functions/alpha.sql"
    printf 'select 1;\n' > "$_f/supabase/schema/functions/beta.sql"
    echo "$_f"
}

# set_state <fixture> <python-dict-overrides>
set_state() {
    _sf="$1"; shift
    PORT="$PORT" PROJECT="$PROJECT" LIVE_URL="$LIVE_URL" python3 - "$_sf/state.json" "$1" <<'PY'
import json, os, sys
path, overrides = sys.argv[1], sys.argv[2]
st = {
    "port": int(os.environ["PORT"]),
    "project": os.environ["PROJECT"],
    "boot_url": os.environ["LIVE_URL"],
    "status_url": None,
    "alive_ports": [],
    "containers": [],
    "dbs": ["postgres", "template0", "template1"],
    "tmpl": "myclick_tmpl",
    "allowconn": "t",
    "public_tables": 0,
    "base_probe_tables": 0,
    "start_fails": False,
}
st.update(json.loads(overrides))
open(path, "w").write(json.dumps(st))
PY
}

# stack_up <fixture> <extra-overrides-json> — the ordinary healthy world.
stack_up() {
    _sf="$1"; _extra="$2"
    PORT="$PORT" PROJECT="$PROJECT" LIVE_URL="$LIVE_URL" python3 - "$_extra" > "$_sf/.ov.json" <<'PY'
import json, os, sys
base = {
    "status_url": os.environ["LIVE_URL"],
    "alive_ports": [int(os.environ["PORT"])],
    "containers": [{"name": "supabase_db_" + os.environ["PROJECT"],
                    "port": int(os.environ["PORT"]),
                    "project": os.environ["PROJECT"]}],
    "dbs": ["postgres", "template0", "template1", "myclick_base", "myclick_tmpl"],
}
base.update(json.loads(sys.argv[1]))
print(json.dumps(base))
PY
    set_state "$_sf" "$(cat "$_sf/.ov.json")"
}

# run_rig <fixture> <args...> — sets OUT and RC.
run_rig() {
    _f="$1"; shift
    RC=0
    OUT=$(cd "$_f" && PATH="$_f/bin:$PATH" \
        RIG_TEST_STATE="$_f/state.json" RIG_TEST_TRANSCRIPT="$_f/transcript" \
        MYCLICK_RIG_TMPDIR="$_f/rigtmp" \
        bash scripts/sql-test-rig.sh "$@" 2>&1) || RC=$?
}

tlines() { if [ -f "$1/transcript" ]; then wc -l < "$1/transcript" | tr -d ' '; else echo 0; fi; }
tcount() { if [ -f "$1/transcript" ]; then grep -c -- "$2" "$1/transcript" || true; else echo 0; fi; }
tindex() { if [ -f "$1/transcript" ]; then grep -n -- "$2" "$1/transcript" | head -1 | cut -d: -f1; else echo ""; fi; }
# how many statements are destructive, ignoring the read-only liveness probe
tdestructive() {
    if [ -f "$1/transcript" ]; then
        grep -cE 'drop database|create database|alter database|pg_terminate_backend' "$1/transcript" || true
    else echo 0; fi
}
migcount() { ls -1 "$1"/supabase/migrations/*.sql 2>/dev/null | wc -l | tr -d ' '; }

# =============================================================================================
echo "== 1. no stack, nothing cached: refuse, and touch nothing =="
F=$(make_fixture); set_state "$F" '{}'
run_rig "$F" status
assert_ne "$RC" 0 "status with no resolvable stack exits non-zero"
assert_contains "$OUT" "Refusing to guess" "it says it is refusing to guess"
assert_contains "$OUT" "$PROJECT" "it names this checkout's project_id"
assert_eq "$(tlines "$F")" 0 "PORT PROVENANCE: nothing was sent anywhere — the transcript is empty"
assert_eq "$(tcount "$F" '54322')" 0 "and specifically, nothing was sent to the old fallback port"
assert_contains "$OUT" "127.0.0.1:54322" "the message names the port it is refusing to guess, and says why"
rm -rf "$F"

echo "== 2. anti-vacuity control: a resolvable, owned stack IS used =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" status
assert_eq "$RC" 0 "status against this checkout's own stack succeeds"
assert_ne "$(tlines "$F")" 0 "statements were actually issued"
echo "== 3. port provenance: every URL carries the fixture's host:port =="
assert_eq "$(grep -vc "@127.0.0.1:$PORT/" "$F/transcript" || true)" 0 "every emitted URL is on the fixture's port"
rm -rf "$F"

echo "== 4. resolution order: explicit DB_URL, and a stale cache is discarded =="
F=$(make_fixture); stack_up "$F" '{"status_url": null}'
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      MYCLICK_RIG_TMPDIR="$F/rigtmp" DB_URL="$LIVE_URL" bash scripts/sql-test-rig.sh status 2>&1) || RC=$?
assert_eq "$RC" 0 "an explicitly exported DB_URL is used even when supabase status is silent"
rm -rf "$F"
F=$(make_fixture); stack_up "$F" '{}'
mkdir -p "$F/rigtmp"
printf '%s' "postgresql://postgres:postgres@127.0.0.1:59998/postgres" > "$F/rigtmp/dburl"
run_rig "$F" status
assert_eq "$RC" 0 "a cache whose URL no longer answers is discarded and re-derived"
assert_eq "$(cat "$F/rigtmp/dburl")" "$LIVE_URL" "the cache now holds the URL supabase status reported"
assert_eq "$(grep -c ':59998/' "$F/transcript" || true)" 1 "the dead port saw exactly one statement: the liveness probe"
rm -rf "$F"

echo "== 5. GUARD BEFORE ACTION: rebuild with no base snapshot drops nothing =="
F=$(make_fixture)
stack_up "$F" '{"dbs": ["postgres", "template0", "template1", "myclick_tmpl"]}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild without a base snapshot exits non-zero"
assert_contains "$OUT" "Refusing to drop" "it says what it is refusing to do"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "'drop database postgres' was never issued"
assert_eq "$(tcount "$F" 'allow_connections false')" 0 "the connection door was never shut"
rm -rf "$F"

echo "== 6. anti-vacuity control: with a base present, rebuild proceeds, guard first =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" rebuild
assert_eq "$RC" 0 "rebuild succeeds when the base snapshot is there"
assert_eq "$(tcount "$F" 'drop database postgres')" 1 "it does drop postgres"
I_PROBE=$(tindex "$F" 'create database rig_baseprobe')
I_DROP=$(tindex "$F" 'drop database postgres')
I_MAKE=$(tindex "$F" 'create database postgres template myclick_base')
if [ -n "$I_PROBE" ] && [ -n "$I_DROP" ] && [ "$I_PROBE" -lt "$I_DROP" ]; then
    pass "the replacement is PROVEN (a probe database is minted from the base) before the drop"
else fail "the base probe does not precede the drop (probe=$I_PROBE drop=$I_DROP)"; fi
if [ -n "$I_MAKE" ] && [ "$I_DROP" -lt "$I_MAKE" ]; then
    pass "postgres is recreated from the base after the drop"
else fail "postgres is not recreated from the base (drop=$I_DROP create=$I_MAKE)"; fi
assert_eq "$(migcount "$F")" 60 "the migrations are back in the tree afterwards"
rm -rf "$F"

echo "== 7. down then rebuild: refuses cleanly, never half-destroys =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" down
assert_eq "$RC" 0 "down succeeds"
assert_contains "$OUT" "DELETES the database volume" "down says the snapshots go with the volume"
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild after down exits non-zero"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "nothing was dropped anywhere"
assert_eq "$(tdestructive "$F")" 0 "no destructive statement was issued at all"
rm -rf "$F"

echo "== 8. down reports what it actually stopped =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" down
assert_contains "$OUT" "1 before, 0 after" "it counts this project's containers before and after"
rm -rf "$F"

echo "== 9. drop takes a bare rig_ name, or nothing =="
F=$(make_fixture); stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base","myclick_tmpl","rig_ok"]}'
run_rig "$F" drop 'rig_x; drop database postgres'
assert_ne "$RC" 0 "an argument carrying a second statement is refused"
assert_eq "$(tdestructive "$F")" 0 "no SQL was built from it"
run_rig "$F" drop myclick_base
assert_ne "$RC" 0 "a database that is not a rig_ clone is refused"
assert_eq "$(tdestructive "$F")" 0 "still no destructive SQL"
run_rig "$F" drop rig_ok
assert_eq "$RC" 0 "a real rig_ clone drops"
assert_eq "$(tcount "$F" 'drop database rig_ok')" 1 "exactly one drop, of the clone that was named"
rm -rf "$F"

echo "== 10. drop --all only ever names rig_ databases =="
F=$(make_fixture)
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base","myclick_tmpl","rig_a","rig_b"]}'
run_rig "$F" drop --all
assert_eq "$RC" 0 "drop --all succeeds"
assert_eq "$(tcount "$F" 'drop database rig_')" 2 "it dropped the two rig_ clones"
assert_eq "$(tcount "$F" 'drop database myclick')" 0 "it did not touch the snapshots"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "it did not touch postgres"
rm -rf "$F"

echo "== 11. the snapshot names come from the environment and are validated =="
F=$(make_fixture); stack_up "$F" '{}'
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      MYCLICK_RIG_TMPDIR="$F/rigtmp" MYCLICK_TEMPLATE_DB=postgres bash scripts/sql-test-rig.sh rebuild 2>&1) || RC=$?
assert_ne "$RC" 0 "MYCLICK_TEMPLATE_DB=postgres is refused"
assert_eq "$(tlines "$F")" 0 "it refused before issuing anything"
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      MYCLICK_RIG_TMPDIR="$F/rigtmp" MYCLICK_BASE_DB='b; drop database postgres' bash scripts/sql-test-rig.sh rebuild 2>&1) || RC=$?
assert_ne "$RC" 0 "a base name carrying a second statement is refused"
assert_eq "$(tlines "$F")" 0 "again, before issuing anything"
rm -rf "$F"

echo "== 12. a park directory belonging to another checkout is refused, not adopted =="
F=$(make_fixture); stack_up "$F" '{}'
SHARED=$(mktemp -d)
printf '/somewhere/else/repo' > "$SHARED/.owner"
printf 'select 1;\n' > "$SHARED/9999_theirs.sql"
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      MYCLICK_RIG_TMPDIR="$F/rigtmp" MYCLICK_PARK_DIR="$SHARED" bash scripts/sql-test-rig.sh up 2>&1) || RC=$?
assert_ne "$RC" 0 "up refuses a park directory owned by another checkout"
assert_contains "$OUT" "Refusing to adopt" "it says why"
assert_eq "$(migcount "$F")" 60 "this tree still has its migrations"
assert_eq "$(ls -1 "$F"/supabase/migrations/9999_theirs.sql 2>/dev/null | wc -l | tr -d ' ')" 0 "their file was not pulled into this tree"
assert_eq "$(ls -1 "$SHARED"/*.sql | wc -l | tr -d ' ')" 1 "their park directory is untouched"
rm -rf "$SHARED"
echo "== 13. anti-vacuity control: our own leftovers ARE taken back =="
SHARED=$(mktemp -d)
printf '%s' "$F" > "$SHARED/.owner"
printf 'select 1;\n' > "$SHARED/0061_ours.sql"
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      MYCLICK_RIG_TMPDIR="$F/rigtmp" MYCLICK_PARK_DIR="$SHARED" bash scripts/sql-test-rig.sh up 2>&1) || RC=$?
assert_absent "$OUT" "Refusing to adopt" "a park directory this checkout owns is not refused"
assert_eq "$(ls -1 "$F"/supabase/migrations/0061_ours.sql 2>/dev/null | wc -l | tr -d ' ')" 1 "the leftover came back into this tree"
rm -rf "$SHARED" "$F"

echo "== 14. every exit from up puts the working tree back =="
F=$(make_fixture); set_state "$F" '{"public_tables": 48}'
run_rig "$F" up
assert_ne "$RC" 0 "up refuses when the database it started is not empty"
assert_contains "$OUT" "Refusing to build a template" "the refusal is the cold assert"
assert_eq "$(migcount "$F")" 60 "supabase/migrations/ is NOT left gutted"
assert_contains "$OUT" "parked in" "and the message says where the migrations went"
assert_contains "$(cat "$F/supabase/config.toml")" "enabled = true" "supabase/config.toml is put back"
rm -rf "$F"

echo "== 15. a stack that answers but is not this checkout's is refused =="
F=$(make_fixture)
stack_up "$F" '{"containers": [{"name": "supabase_db_someoneelse", "port": 59999, "project": "someoneelse"}]}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild against a foreign stack exits non-zero"
assert_contains "$OUT" "not this checkout's stack" "it says whose stack it is not"
assert_contains "$OUT" "supabase_db_someoneelse" "it names what is actually on that port"
assert_eq "$(tdestructive "$F")" 0 "no destructive statement was issued"
rm -rf "$F"

echo "== 16. a stack shut mid-snapshot is re-opened rather than left unbootable =="
F=$(make_fixture); stack_up "$F" '{"allowconn": "f"}'
run_rig "$F" status
assert_eq "$RC" 0 "status still works when postgres was left closed"
assert_contains "$OUT" "Repaired" "it says it repaired the stack"
assert_eq "$(tcount "$F" 'allow_connections true')" 1 "it re-opened the door"
F2=$(make_fixture); stack_up "$F2" '{}'
run_rig "$F2" status
assert_eq "$(tcount "$F2" 'allow_connections true')" 0 "anti-vacuity: a healthy stack is not 'repaired'"
rm -rf "$F" "$F2"

echo "== 17. test selection is an anchored prefix, and never runs a file twice =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" run nosuchtest
assert_ne "$RC" 0 "an unknown test name is refused"
assert_contains "$OUT" "Refusing to run a smaller suite" "it says why"
run_rig "$F" run '00.7'
assert_ne "$RC" 0 "a regex metacharacter no longer matches 0097 by accident"
run_rig "$F" run 0097 0097_alpha_gate
assert_eq "$RC" 0 "naming the same file two ways still runs"
assert_eq "$(tcount "$F" 'create database rig_')" 1 "it ran exactly one clone, not two"
rm -rf "$F"

echo "== 18. --with-changed covers untracked files and applies each file once =="
F=$(make_fixture); stack_up "$F" '{}'
(cd "$F" && git init -q . && git add -A && git -c user.email=t@t -c user.name=t commit -qm seed)
printf 'select 2;\n' > "$F/supabase/schema/functions/alpha.sql"
(cd "$F" && git add supabase/schema/functions/alpha.sql)
printf 'select 3;\n' > "$F/supabase/schema/functions/alpha.sql"
printf 'select 4;\n' > "$F/supabase/schema/functions/brandnew.sql"
run_rig "$F" run --with-changed 0097
assert_eq "$RC" 0 "run --with-changed succeeds"
assert_eq "$(tcount "$F" 'FILE supabase/schema/functions/alpha.sql')" 1 "a staged-and-modified file is applied once, not twice"
assert_eq "$(tcount "$F" 'FILE supabase/schema/functions/brandnew.sql')" 1 "a brand-new untracked function is applied, not silently skipped"
rm -rf "$F"

echo "== 19. static checks =="
if bash -n "$RIG"; then pass "bash -n is clean"; else fail "bash -n failed"; fi
assert_eq "$(grep -cE '://[^ \"]*:[0-9]{4,5}' "$RIG" || true)" 0 "no connection string in the file hardcodes a port"
# A helper that installs its own EXIT handler and then clears it deletes whatever the caller had
# installed. There is one handler in this file, at the top, and the helpers only flip flags.
assert_eq "$(sed -n '/^snapshot_from_postgres()/,/^}/p' "$RIG" | grep -c 'trap' || true)" 0 \
    "snapshot_from_postgres installs no EXIT handler of its own"
assert_eq "$(sed -n '/^cmd_rebuild()/,/^}/p' "$RIG" | grep -c 'trap' || true)" 0 \
    "cmd_rebuild installs no EXIT handler of its own"
assert_eq "$(grep -cE '^trap ' "$RIG" || true)" 1 "there is exactly one handler, installed once at the top"
if grep -q 'BASH_SOURCE\[0\]}" = "\$0"' "$RIG"; then pass "the file can be sourced without running a command"
else fail "the dispatch is not guarded, so the rig cannot be sourced by its own tests"; fi

echo
if [ "$FAILS" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILS ASSERTION(S) FAILED"
exit 1
