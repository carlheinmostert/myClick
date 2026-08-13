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
# would pass. And every assertion here has been watched to FAIL: each was checked by breaking the
# behaviour it covers in the rig, confirming this suite goes red on that group, restoring, and
# confirming green. A test nobody has seen fail is not evidence.
#
# Pure POSIX sh + python3. No Postgres, no Docker, no stack. It costs about 40s of CPU: 24s
# wall on an idle machine, ~60s with half a dozen other agents' stacks running, which is the
# state this box is usually in. (An earlier version of this header said "about a second". It
# was never true, and this file is the wrong place of all places to round a number in the
# flattering direction.)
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
# Also clears the recordings: a fixture reused for a second scenario would otherwise be judged on
# statements the FIRST scenario issued, which reads as a pass where there was none.
set_state() {
    _sf="$1"; shift
    rm -f "$_sf/transcript" "$_sf/clilog"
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
    # A REAL stack does not arrive with an empty comment map: initdb comments template1, postgres
    # and template0. The double started empty, which hid a defect found on a live stack — the rig
    # read template1's stock comment as another checkout's claim and refused everything. A double
    # that is tidier than the thing it stands in for proves less than it looks like it proves.
    "comments": {
        "template1": "default template for new databases",
        "template0": "unmodifiable empty database",
        "postgres": "default administrative connection database",
    },
    "fail_files": [],
}
st.update(json.loads(overrides))
open(path, "w").write(json.dumps(st))
PY
}

# stack_up <fixture> <extra-overrides-json> — the ordinary healthy world: this checkout's own
# stack, with a base snapshot this checkout built and stamped.
stack_up() {
    _sf="$1"; _extra="$2"
    PORT="$PORT" PROJECT="$PROJECT" LIVE_URL="$LIVE_URL" FIX="$_sf" FP="$(fp_of "$_sf")" python3 - "$_extra" > "$_sf/.ov.json" <<'PY'
import json, os, sys
base = {
    "status_url": os.environ["LIVE_URL"],
    "alive_ports": [int(os.environ["PORT"])],
    "containers": [{"name": "supabase_db_" + os.environ["PROJECT"],
                    "port": int(os.environ["PORT"]),
                    "project": os.environ["PROJECT"]}],
    "dbs": ["postgres", "template0", "template1", "myclick_base", "myclick_tmpl"],
    "comments": {},
}
# The stock initdb comments are ALWAYS present, on a real stack and therefore here. A test that
# passes its own `comments` is choosing the rig STAMPS; it is not claiming that a real stack has
# no comments at all, so the initdb ones are laid down underneath whatever it asks for.
INITDB = {
    "template1": "default template for new databases",
    "template0": "unmodifiable empty database",
    "postgres": "default administrative connection database",
}
extra = json.loads(sys.argv[1])
# The healthy default carries BOTH stamps a real `up` writes: the base's checkout stamp and the
# template's chain fingerprint. A fixture template without its fingerprint models a stack an
# older rig built, which `run` refuses — most tests want the ordinary world instead.
stamps = extra.pop("comments", {"myclick_base": "myclick-rig checkout=" + os.environ["FIX"],
                                "myclick_tmpl": "myclick-rig chain=" + os.environ["FP"]})
base["comments"] = dict(INITDB)
base["comments"].update(stamps)
base.update(extra)
print(json.dumps(base))
PY
    set_state "$_sf" "$(cat "$_sf/.ov.json")"
}

# The per-checkout key the rig derives from its own path, and the clone-name prefix built from it.
rigkey() { printf '%s' "$1" | cksum | cut -d' ' -f1; }
rigprefix() { echo "rig_$(rigkey "$1")_"; }

# The chain fingerprint the rig would compute for a fixture's tree — obtained by asking the rig
# itself (sourced in a throwaway subshell, which the dispatch guard makes safe), NOT by
# re-implementing the digest here: a second implementation would have to be kept in lockstep and
# a drift between the two would read as a rig bug.
fp_of() {
    (cd "$1" && PATH="$1/bin:$PATH" MYCLICK_RIG_TMPDIR="$1/rigtmp" \
        RIG_TEST_STATE="$1/state.json" RIG_TEST_TRANSCRIPT="$1/transcript.fp" \
        bash -c '. scripts/sql-test-rig.sh; chain_fingerprint')
}

# run_rig <fixture> <args...> — sets OUT and RC.
run_rig() {
    _f="$1"; shift
    RC=0
    OUT=$(cd "$_f" && PATH="$_f/bin:$PATH" \
        RIG_TEST_STATE="$_f/state.json" RIG_TEST_TRANSCRIPT="$_f/transcript" \
        RIG_TEST_CLI="$_f/clilog" \
        MYCLICK_RIG_TMPDIR="$_f/rigtmp" \
        bash scripts/sql-test-rig.sh "$@" 2>&1) || RC=$?
}

tlines() { if [ -f "$1/transcript" ]; then wc -l < "$1/transcript" | tr -d ' '; else echo 0; fi; }
tcount() { if [ -f "$1/transcript" ]; then grep -c -- "$2" "$1/transcript" || true; else echo 0; fi; }
tindex() { if [ -f "$1/transcript" ]; then grep -n -- "$2" "$1/transcript" | head -1 | cut -d: -f1; else echo ""; fi; }
# The LAST occurrence. A statement that appears twice — a defensive `drop if exists` on a staging
# name before it is used, and the real drop of that database afterwards — needs both ends named,
# or an ordering assertion silently measures the wrong one.
tlast() { if [ -f "$1/transcript" ]; then grep -n -- "$2" "$1/transcript" | tail -1 | cut -d: -f1; else echo ""; fi; }
# what the rig asked the supabase CLI to do — `down` issues no SQL, so the psql transcript alone
# cannot see the most destructive command in the file.
ccount() { if [ -f "$1/clilog" ]; then grep -c -- "$2" "$1/clilog" || true; else echo 0; fi; }
# how many statements are destructive, ignoring the read-only liveness probe
tdestructive() {
    if [ -f "$1/transcript" ]; then
        grep -cE 'drop database|create database|alter database|pg_terminate_backend' "$1/transcript" || true
    else echo 0; fi
}
migcount() { ls -1 "$1"/supabase/migrations/*.sql 2>/dev/null | wc -l | tr -d ' '; }

# make_nodocker_path <fixture> — echoes a directory that stands as the ENTIRE PATH: the psql and
# supabase shims plus symlinks to the system utilities the rig needs, and no docker anywhere.
# The usual "$F/bin:$PATH" cannot model a machine without docker — the real one sits behind the
# shims on any box that has it — so `command -v docker` only genuinely fails when nothing else is
# searched. A utility missing from this farm fails loud ("command not found" in OUT breaks the
# refusal-text assertions), not silent.
make_nodocker_path() {
    _nd="$1/bin-nodocker"
    mkdir -p "$_nd"
    cp "$1/bin/psql" "$1/bin/supabase" "$_nd/"
    for _u in bash sh env python3 basename cat cp cksum cut date dirname grep head ls mkdir mktemp mv rm sed sort tail tr uname wc; do
        _p=$(command -v "$_u" 2>/dev/null) || continue
        [ -e "$_nd/$_u" ] || ln -s "$_p" "$_nd/$_u"
    done
    echo "$_nd"
}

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
assert_contains "$OUT" "Refusing to touch 'postgres'" "it says what it is refusing to do"
assert_contains "$OUT" "There is no base snapshot" "and why"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "'drop database postgres' was never issued"
assert_eq "$(tcount "$F" 'allow_connections false')" 0 "the connection door was never shut"
rm -rf "$F"

echo "== 6. anti-vacuity control: with a base present, rebuild proceeds, replacement built first =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" rebuild
assert_eq "$RC" 0 "rebuild succeeds when the base snapshot is there"
assert_eq "$(tcount "$F" 'drop database postgres')" 1 "it does drop postgres"
I_MAKE=$(tindex "$F" 'template myclick_base')
I_DROP=$(tindex "$F" 'drop database postgres')
I_SWAP=$(tindex "$F" 'rename to postgres')
# The property, not the wording: the replacement must EXIST before the old one is destroyed, and
# the swap must be a rename of that already-built database. A version that drops first and creates
# from the template afterwards has I_MAKE > I_DROP and fails here.
if [ -n "$I_MAKE" ] && [ -n "$I_DROP" ] && [ "$I_MAKE" -lt "$I_DROP" ]; then
    pass "the replacement is BUILT from the base before postgres is dropped"
else fail "the replacement is not built before the drop (make=$I_MAKE drop=$I_DROP)"; fi
if [ -n "$I_SWAP" ] && [ "$I_DROP" -lt "$I_SWAP" ]; then
    pass "and is renamed into place after it"
else fail "the staged database is not renamed into place (drop=$I_DROP swap=$I_SWAP)"; fi
assert_eq "$(tcount "$F" 'create database postgres')" 0 "postgres is never created from scratch mid-swap — it is renamed in"
assert_eq "$(migcount "$F")" 60 "the migrations are back in the tree afterwards"
rm -rf "$F"

echo "== 6b. the swap window ignores INT/TERM, so Ctrl-C cannot land between drop and rename =="
# The guard in test 5 does not cover this: with a healthy base present it passes, and a signal
# delivered between the two statements still left the stack with no `postgres` at all.
SWAP=$(sed -n '/^cmd_rebuild()/,/^}/p' "$RIG")
I_BLOCK=$(printf '%s\n' "$SWAP" | grep -n "trap '' INT TERM" | head -1 | cut -d: -f1)
I_D=$(printf '%s\n' "$SWAP" | grep -n 'drop database postgres' | head -1 | cut -d: -f1)
I_R=$(printf '%s\n' "$SWAP" | grep -n 'rename to postgres' | head -1 | cut -d: -f1)
I_REST=$(printf '%s\n' "$SWAP" | grep -n "trap 'rig_cleanup INT' INT" | head -1 | cut -d: -f1)
if [ -n "$I_BLOCK" ] && [ -n "$I_D" ] && [ -n "$I_R" ] && [ -n "$I_REST" ] \
   && [ "$I_BLOCK" -lt "$I_D" ] && [ "$I_R" -lt "$I_REST" ]; then
    pass "INT/TERM are ignored across the drop+rename pair and restored after it"
else fail "the swap window is not signal-blocked (block=$I_BLOCK drop=$I_D rename=$I_R restore=$I_REST)"; fi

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
F=$(make_fixture); P=$(rigprefix "$F")
stack_up "$F" "$(printf '{"dbs": ["postgres","template0","template1","myclick_base","myclick_tmpl","rig_ok","rig_999999_newpg_7","%smine"]}' "$P")"
run_rig "$F" drop 'rig_x; drop database postgres'
assert_ne "$RC" 0 "an argument carrying a second statement is refused"
assert_eq "$(tdestructive "$F")" 0 "no SQL was built from it"
run_rig "$F" drop myclick_base
assert_ne "$RC" 0 "a database that is not a rig_ clone is refused"
assert_eq "$(tdestructive "$F")" 0 "still no destructive SQL"
run_rig "$F" drop "${P}mine"
assert_eq "$RC" 0 "this checkout's own clone drops on a bare name"
assert_eq "$(tcount "$F" "drop database ${P}mine")" 1 "exactly one drop, of the clone that was named"
echo "== 9b. a rig_ name carrying another checkout's key needs --force-foreign =="
# rig_999999_newpg_7 is exactly the shape of another checkout's recovery artifact — the staged
# replacement its interrupted rebuild is waiting to rename into place. A bare `drop` used to
# accept any rig_ identifier and could destroy that checkout's only way back.
run_rig "$F" drop rig_999999_newpg_7
assert_ne "$RC" 0 "a rig_ name carrying a different checkout key is refused on a bare name"
assert_contains "$OUT" "force-foreign" "and the refusal names the override that would do it"
assert_eq "$(tcount "$F" 'drop database rig_999999_newpg_7')" 0 "nothing was dropped"
run_rig "$F" drop rig_999999_newpg_7 --force-foreign
assert_eq "$RC" 0 "--force-foreign drops it deliberately"
assert_eq "$(tcount "$F" 'drop database rig_999999_newpg_7')" 1 "exactly once"
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      RIG_TEST_CLI="$F/clilog" MYCLICK_RIG_TMPDIR="$F/rigtmp" \
      MYCLICK_RIG_ASSUME_OWNED=1 bash scripts/sql-test-rig.sh drop rig_ok 2>&1) || RC=$?
assert_eq "$RC" 0 "the existing assume-owned override also lets a foreign name through"
assert_eq "$(tcount "$F" 'drop database rig_ok')" 1 "and drops exactly the named clone"
rm -rf "$F"

echo "== 10. drop --all only ever names THIS checkout's rig_ clones =="
F=$(make_fixture)
P=$(rigprefix "$F")
stack_up "$F" "$(printf '{"dbs": ["postgres","template0","template1","myclick_base","myclick_tmpl","%sa","%sb","rig_999999_theirs"]}' "$P" "$P")"
run_rig "$F" drop --all
assert_eq "$RC" 0 "drop --all succeeds"
assert_eq "$(tcount "$F" "drop database ${P}")" 2 "it dropped this checkout's two clones"
assert_eq "$(tcount "$F" 'drop database rig_999999_theirs')" 0 "another checkout's clone is LEFT ALONE"
assert_contains "$OUT" "belong to a different checkout" "and it says one was left alone"
assert_eq "$(tcount "$F" 'drop database myclick')" 0 "it did not touch the snapshots"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "it did not touch postgres"
rm -rf "$F"

echo "== 10b. two checkouts get different clone namespaces =="
F1=$(make_fixture); F2=$(make_fixture)
assert_ne "$(rigprefix "$F1")" "$(rigprefix "$F2")" "two checkouts derive different rig_ prefixes"
stack_up "$F1" '{}'
run_rig "$F1" run 0097
assert_eq "$RC" 0 "a run succeeds"
assert_eq "$(tcount "$F1" "create database $(rigprefix "$F1")")" 1 "the clone it minted carries this checkout's key"
rm -rf "$F1" "$F2"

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

echo "== 19. --expect-fail: the verdict inversion, in all four directions =="
# This is the rig's headline feature and it had no test at all. The inversion is one `if`; were
# it wired backwards every mutation proof in the repo would report PASS and the whole suite would
# still have been green. All four cells of the truth table are asserted, so neither a flipped
# conditional nor a hard-coded verdict survives.
F=$(make_fixture); stack_up "$F" '{"fail_files": ["0097_alpha_gate.test.sql"]}'
run_rig "$F" run 0097
assert_ne "$RC" 0 "a genuinely failing test turns a plain run RED"
assert_contains "$OUT" "FAIL" "and reports FAIL"
run_rig "$F" run --expect-fail 0097
assert_eq "$RC" 0 "the same failing test under --expect-fail turns the run GREEN"
assert_contains "$OUT" "failed as expected" "and says the mutation bit"
rm -rf "$F"
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" run 0097
assert_eq "$RC" 0 "anti-vacuity: a passing test passes a plain run"
run_rig "$F" run --expect-fail 0097
assert_ne "$RC" 0 "anti-vacuity: a test that STILL PASSES fails under --expect-fail"
assert_contains "$OUT" "did not bite" "and says the mutation did not bite"
rm -rf "$F"

echo "== 20. a mutation that never reached the database is never 'the expected failure' =="
# --expect-fail inverts on test failure. It must NOT invert on a --with file that would not apply
# or a clone that would not mint, because in both cases the thing being proved never ran.
F=$(make_fixture); stack_up "$F" '{"fail_files": ["functions/alpha.sql"]}'
run_rig "$F" run --with supabase/schema/functions/alpha.sql --expect-fail 0097
assert_ne "$RC" 0 "a --with file that will not apply stays FAIL even under --expect-fail"
assert_contains "$OUT" "WITH-FAIL" "and is reported as WITH-FAIL, not as a passing proof"
rm -rf "$F"
F=$(make_fixture); stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base"]}'
run_rig "$F" run --expect-fail 0097
assert_ne "$RC" 0 "a missing template is refused rather than counted as the expected failure"
rm -rf "$F"

echo "== 21. a stack another CHECKOUT built is refused, even though the project matches =="
# assert_stack_is_ours cannot catch this: project_id is git-tracked, so a second worktree of this
# repo carries the same project_id, resolves to the same stack, and passes the docker label check.
F=$(make_fixture)
stack_up "$F" '{"comments": {"myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild against a sibling checkout's stack exits non-zero"
assert_contains "$OUT" "this checkout did not build it" "it says whose stack it is not"
assert_contains "$OUT" "/somewhere/else/worktree" "it names the checkout that did build it"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "the override incantation is never offered for a stack another checkout stamped"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "nothing was dropped"
assert_eq "$(tcount "$F" 'allow_connections false')" 0 "the door was never shut"
run_rig "$F" up
assert_ne "$RC" 0 "up refuses to overwrite that checkout's snapshots too"
assert_contains "$OUT" "another checkout's snapshots" "and says why"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "and up's refusal never offers the override either"
assert_eq "$(migcount "$F")" 60 "and puts this tree's migrations back"
echo "== 21b. anti-vacuity: our own stamp is accepted, and an unstamped base is not =="
stack_up "$F" '{}'
run_rig "$F" rebuild
assert_eq "$RC" 0 "a base stamped by THIS checkout rebuilds normally"
stack_up "$F" '{"comments": {}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "an unstamped base is refused rather than assumed to be ours"
assert_contains "$OUT" "checkout stamp : absent" "and says the stamp is missing"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "still nothing dropped"
stack_up "$F" '{"comments": {}}'
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      RIG_TEST_CLI="$F/clilog" MYCLICK_RIG_TMPDIR="$F/rigtmp" \
      MYCLICK_RIG_ASSUME_OWNED=1 bash scripts/sql-test-rig.sh rebuild 2>&1) || RC=$?
assert_eq "$RC" 0 "MYCLICK_RIG_ASSUME_OWNED=1 takes it over deliberately"
assert_contains "$OUT" "ownership check skipped" "and announces itself"
rm -rf "$F"

echo "== 22. down proves ownership before it deletes a volume =="
# `down` issues no SQL, so the psql transcript cannot see it at all — assert on the CLI log.
F=$(make_fixture)
stack_up "$F" '{"comments": {"myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" down
assert_ne "$RC" 0 "down against a sibling checkout's stack exits non-zero"
assert_contains "$OUT" "delete the volume of" "it says what it is refusing to do"
# claim=1 only: the unstamped refusal below is claim=2, where the override advice is accepted.
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "down's claim=1 refusal never offers the override"
assert_eq "$(ccount "$F" 'stop')" 0 "supabase stop was NEVER invoked"
rm -rf "$F"
F=$(make_fixture); stack_up "$F" '{"comments": {}}'
run_rig "$F" down
assert_ne "$RC" 0 "down on an unstamped stack is refused too"
assert_eq "$(ccount "$F" 'stop')" 0 "and again, nothing was stopped"
rm -rf "$F"
echo "== 22b. anti-vacuity: our own stack stops, and a stopped one is a clean no-op =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" down
assert_eq "$RC" 0 "down succeeds against the stack this checkout built"
assert_eq "$(ccount "$F" 'stop --project-id')" 1 "it names the project explicitly rather than re-deriving it"
run_rig "$F" down
assert_eq "$RC" 0 "a second down is a clean no-op"
assert_contains "$OUT" "Nothing to stop" "and says there was nothing to stop"
assert_eq "$(ccount "$F" 'stop --project-id')" 1 "it did not call stop again"
rm -rf "$F"

echo "== 23. a stack wrecked mid-swap is repaired, not left dead =="
# postgres gone, the staged replacement still on disk: the rebuild died between the drop and the
# rename. Finishing the swap is the whole reason the replacement is staged under a rig_ name.
F=$(make_fixture); P=$(rigprefix "$F")
stack_up "$F" "$(printf '{"dbs": ["template0","template1","myclick_base","myclick_tmpl","%snewpg_123"]}' "$P")"
run_rig "$F" status
assert_eq "$RC" 0 "status against a stack with no postgres still works"
assert_contains "$OUT" "staged replacement was waiting" "it recognises the interrupted swap"
assert_eq "$(tcount "$F" "alter database ${P}newpg_123 rename to postgres")" 1 "it renames the staged database into place"
rm -rf "$F"
F=$(make_fixture)
stack_up "$F" '{"dbs": ["template0","template1","myclick_base","myclick_tmpl"]}'
run_rig "$F" status
assert_eq "$RC" 0 "status against a stack with no postgres and no staged copy still works"
assert_contains "$OUT" "Recreated it from the cold snapshot" "it rebuilds postgres from the base"
assert_eq "$(tcount "$F" 'create database postgres template myclick_base')" 1 "from the base snapshot"
rm -rf "$F"
F=$(make_fixture)
stack_up "$F" '{"dbs": ["template0","template1"]}'
run_rig "$F" status
assert_contains "$OUT" "no primary database left" "with nothing to restore from, it says so plainly"
assert_contains "$OUT" "down && scripts/sql-test-rig.sh up" "and names the only way out"
rm -rf "$F"
echo "== 23b. anti-vacuity: a healthy stack is not 'repaired' =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" status
assert_absent "$OUT" "Repaired" "a healthy stack triggers no repair"
rm -rf "$F"

echo "== 24. snapshots build the replacement before dropping the old one =="
# Exercised through `up` over pre-existing snapshots, because `rebuild` deliberately drops the
# stale template early and separately — while a rebuild is in flight there IS no valid template,
# and a concurrent run must fail loudly rather than quietly use the old one.
F=$(make_fixture); stack_up "$F" '{"status_url": null, "alive_ports": [], "containers": []}'
run_rig "$F" up
assert_eq "$RC" 0 "up succeeds over snapshots this checkout already owns"
I_NEW=$(tindex "$F" "create database $(rigprefix "$F")snap_")
I_OLD=$(tindex "$F" 'drop database if exists myclick_base')
if [ -n "$I_NEW" ] && [ -n "$I_OLD" ] && [ "$I_NEW" -lt "$I_OLD" ]; then
    pass "the new copy exists before the snapshot it replaces is dropped"
else fail "the snapshot is dropped before its replacement exists (new=$I_NEW old=$I_OLD)"; fi
assert_eq "$(tcount "$F" "rename to myclick_base")" 1 "and is renamed into place"
# The same property, asserted structurally so it holds for every caller of the helpers: the
# staging helper CREATES the copy and never touches the target, and the promoting helper never
# creates, so a drop-first rewrite cannot hide in either half.
STAGE=$(sed -n '/^stage_snapshot_of_postgres()/,/^}/p' "$RIG")
PROMOTE=$(sed -n '/^promote_snapshot()/,/^}/p' "$RIG")
if printf '%s\n' "$STAGE" | grep -q 'create database ${staged} template postgres' \
   && ! printf '%s\n' "$STAGE" | grep -q '{target}'; then
    pass "stage_snapshot_of_postgres creates the copy and never touches the target"
else fail "the staging helper is missing its create, or reaches for the target"; fi
if [ -n "$PROMOTE" ] && ! printf '%s\n' "$PROMOTE" | grep -q 'create database'; then
    pass "promote_snapshot only renames and drops — the replacement must already exist"
else fail "promote_snapshot creates a database, so a replacement need not pre-exist"; fi
rm -rf "$F"

echo "== 25. rebuild replays the database settings and ACL it cannot copy =="
# CREATE DATABASE ... TEMPLATE carries neither pg_db_role_setting nor datacl, so a rebuild used to
# strip the developer's own stack of state the rig never put there. The replay and the cluster-wide
# promotion are given DIFFERENT marker text on purpose: they both mention the same setting name in
# real life, so a test keyed on the setting name would stay green with the replay deleted.
F=$(make_fixture)
stack_up "$F" '{"guc_replay": "alter database postgres set x = '"'"'REPLAYED'"'"';", "guc_promote": "alter role all set x = '"'"'PROMOTED'"'"';", "guc_grants": "grant connect on database postgres to GRANTEE;"}'
run_rig "$F" rebuild
assert_eq "$RC" 0 "rebuild succeeds"
I_SWAP=$(tindex "$F" 'rename to postgres')
I_REPLAY=$(tindex "$F" 'REPLAYED')
I_GRANT=$(tindex "$F" 'GRANTEE')
if [ -n "$I_REPLAY" ] && [ -n "$I_SWAP" ] && [ "$I_SWAP" -lt "$I_REPLAY" ]; then
    pass "the captured settings are replayed onto the recreated postgres, after the swap"
else fail "the settings are not replayed after the swap (swap=$I_SWAP replay=$I_REPLAY)"; fi
if [ -n "$I_GRANT" ] && [ -n "$I_SWAP" ] && [ "$I_SWAP" -lt "$I_GRANT" ]; then
    pass "and so is the database ACL it captured"
else fail "the database ACL is not replayed after the swap (swap=$I_SWAP grant=$I_GRANT)"; fi
assert_eq "$(tcount "$F" 'PROMOTED')" 1 "the cluster-wide promotion still happens too"
rm -rf "$F"

echo "== 25b. a base that is not COLD is refused, out loud =="
# The refusal has to REACH the operator. Returning the staged name on stdout would capture every
# say() into the caller's variable and abort in silence, which is worse than not checking at all.
F=$(make_fixture); stack_up "$F" '{"base_probe_tables": 48}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild refuses a base that is not a cold snapshot"
assert_contains "$OUT" "is not a COLD snapshot" "and SAYS so, rather than exiting silently"
assert_contains "$OUT" "48 public tables" "naming what it found"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "postgres is untouched"
assert_eq "$(tcount "$F" "drop database $(rigprefix "$F")newpg_")" 1 "and the staged database is cleaned up"
rm -rf "$F"

echo "== 25c. a checkout path containing a quote does not break the stamp SQL =="
F=$(make_fixture)
# Derived from the mktemp name, not a fixed one: two suites running at once (CI matrix, two
# agents) must not share a path. A hardcoded /tmp/it's-a-checkout would be the very bug this
# file exists to catch.
QD="$F-it's-a-checkout"
mv "$F" "$QD"
stack_up "$QD" '{"status_url": null, "alive_ports": [], "containers": [], "dbs": ["postgres","template0","template1"], "comments": {}}'
run_rig "$QD" up
assert_eq "$RC" 0 "up succeeds from a checkout whose path contains a single quote"
# Two stamps are written — the stack's, on template1, and the base snapshot's — and BOTH have to
# survive the quote.
assert_eq "$(tcount "$QD" "checkout=.*it''s-a-checkout")" 2 "the quote is DOUBLED for SQL in both stamps, not backslash-escaped"
assert_eq "$(tcount "$QD" "it..s-a-checkout'")" 2 "and both string literals are still closed properly"
rm -rf "$QD"

echo "== 26. --with-changed applies .sql files and nothing else =="
F=$(make_fixture); stack_up "$F" '{}'
(cd "$F" && git init -q . && git add -A && git -c user.email=t@t -c user.name=t commit -qm seed)
printf 'select 9;\n' > "$F/supabase/schema/functions/gamma.sql"
printf 'not sql at all\n' > "$F/supabase/schema/functions/NOTES.md"
printf 'backup\n' > "$F/supabase/schema/functions/alpha.sql.bak"
run_rig "$F" run --with-changed 0097
assert_eq "$RC" 0 "run --with-changed succeeds"
assert_eq "$(tcount "$F" 'FILE supabase/schema/functions/gamma.sql')" 1 "the new .sql function is applied"
assert_eq "$(tcount "$F" 'NOTES.md')" 0 "a non-SQL file in that directory is NOT handed to psql"
assert_eq "$(tcount "$F" '\.sql\.bak')" 0 "and neither is a .bak"
rm -rf "$F"

echo "== 27. the scratch directory outside the checkout is per-checkout BY DEFAULT =="
# Every other test in this file sets MYCLICK_RIG_TMPDIR, so the default — which is what a human
# actually runs with — was never exercised once. That is not a hypothetical gap: deleting $RIGKEY
# from that one line re-creates a defect that was hit LIVE, where one checkout's config.toml was
# overwritten with a foreign project_id and 112 git-tracked migrations were moved into another
# checkout's park directory. The whole suite stayed green through it.
F1=$(make_fixture); F2=$(make_fixture)
stack_up "$F1" '{}'; stack_up "$F2" '{}'
D1="/tmp/myclick-rig.$(rigkey "$F1")"
D2="/tmp/myclick-rig.$(rigkey "$F2")"
rm -rf "$D1" "$D2"
# run_rig always sets MYCLICK_RIG_TMPDIR. This one deliberately does not.
run_rig_default_tmp() {
    _f="$1"; shift
    RC=0
    OUT=$(cd "$_f" && PATH="$_f/bin:$PATH" RIG_TEST_STATE="$_f/state.json" \
        RIG_TEST_TRANSCRIPT="$_f/transcript" RIG_TEST_CLI="$_f/clilog" \
        bash scripts/sql-test-rig.sh "$@" 2>&1) || RC=$?
}
run_rig_default_tmp "$F1" status
assert_eq "$RC" 0 "status works with MYCLICK_RIG_TMPDIR unset"
assert_eq "$([ -f "$D1/dburl" ] && echo yes || echo no)" yes "checkout A derives its scratch directory from its own path"
run_rig_default_tmp "$F2" status
assert_eq "$([ -f "$D2/dburl" ] && echo yes || echo no)" yes "checkout B derives a different one from its own path"
assert_ne "$D1" "$D2" "the two default scratch directories are not the same directory"
# The consequence, not just the path. A's parked migrations must be invisible to B.
mkdir -p "$D1/migrations-parked"
printf '/somewhere/else/repo' > "$D1/migrations-parked/.owner"
printf 'select 1;\n' > "$D1/migrations-parked/9999_theirs.sql"
run_rig_default_tmp "$F2" up
assert_absent "$OUT" "Refusing to adopt" "B cannot see A's park directory at all"
assert_eq "$(ls -1 "$F2"/supabase/migrations/9999_theirs.sql 2>/dev/null | wc -l | tr -d ' ')" 0 "and never pulls A's parked migration into its tree"
assert_eq "$(ls -1 "$D1/migrations-parked"/*.sql | wc -l | tr -d ' ')" 1 "A's park directory is untouched"
echo "== 27b. anti-vacuity: the same marker in B's OWN default park directory IS refused =="
mkdir -p "$D2/migrations-parked"
printf '/somewhere/else/repo' > "$D2/migrations-parked/.owner"
run_rig_default_tmp "$F2" up
assert_ne "$RC" 0 "a foreign owner in the directory B actually uses stops it"
assert_contains "$OUT" "Refusing to adopt" "so the isolation above is real, not a dead check"
rm -rf "$D1" "$D2" "$F1" "$F2"

echo "== 28. a foreign stack on the CLI default port is never reached, override or no override =="
# Test 1's PORT PROVENANCE assertion does not bite on its own: with the fallback reintroduced the
# ownership check refuses on the guessed port before any SQL is sent, so the transcript stays empty
# either way. THIS is the combination that would actually destroy somebody's database — the
# fallback plus an operator who set MYCLICK_RIG_ASSUME_OWNED=1 for a good reason and left it
# exported. A port this checkout could not resolve may never be touched, whatever is asserted.
F=$(make_fixture)
set_state "$F" '{"status_url": null, "alive_ports": [54322], "containers": [{"name": "supabase_db_someoneelses", "port": 54322, "project": "someoneelse"}]}'
assume_owned_rig() {
    _f="$1"; shift
    RC=0
    OUT=$(cd "$_f" && PATH="$_f/bin:$PATH" RIG_TEST_STATE="$_f/state.json" \
        RIG_TEST_TRANSCRIPT="$_f/transcript" RIG_TEST_CLI="$_f/clilog" \
        MYCLICK_RIG_TMPDIR="$_f/rigtmp" MYCLICK_RIG_ASSUME_OWNED=1 \
        bash scripts/sql-test-rig.sh "$@" 2>&1) || RC=$?
}
assume_owned_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild refuses when this checkout has nothing to resolve, even with the override on"
assert_eq "$(tcount "$F" '54322')" 0 "PORT PROVENANCE: not one statement reached the stack on 54322"
assert_contains "$OUT" "Refusing to guess" "it says it is refusing to guess"
assume_owned_rig "$F" down
assert_eq "$RC" 0 "down finds no container for THIS project and says so"
assert_contains "$OUT" "Nothing to stop" "rather than stopping the stack that is there"
assert_eq "$(ccount "$F" 'stop')" 0 "supabase stop was never invoked"
echo "== 28b. anti-vacuity: with a resolvable stack the override does proceed =="
stack_up "$F" '{"comments": {}}'
assume_owned_rig "$F" rebuild
assert_eq "$RC" 0 "the same override on a resolvable stack rebuilds"
assert_ne "$(tdestructive "$F")" 0 "and issues the statements it is supposed to"
rm -rf "$F"

echo "== 29. clone mints one throwaway database and validates its tag =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" clone 'poke; drop database postgres'
assert_ne "$RC" 0 "a clone tag carrying a second statement is refused"
assert_eq "$(tdestructive "$F")" 0 "no SQL was built from it"
run_rig "$F" clone poke
assert_eq "$RC" 0 "a plain tag clones"
assert_eq "$(tcount "$F" "create database $(rigprefix "$F")poke_")" 1 "exactly one clone, carrying this checkout's key"
assert_contains "$OUT" "$(rigprefix "$F")poke_" "and it prints the URL of the database it made"
assert_eq "$(tcount "$F" 'drop database')" 0 "clone destroys nothing"
rm -rf "$F"

echo "== 30. -j N runs every file and still collates every verdict =="
F=$(make_fixture); stack_up "$F" '{}'
run_rig "$F" run -j 3
assert_eq "$RC" 0 "a parallel run of the whole suite succeeds"
assert_eq "$(tcount "$F" 'create database rig_')" 3 "one clone per test file"
assert_eq "$(tcount "$F" 'drop database rig_')" 3 "and every clone is dropped again"
assert_eq "$(printf '%s' "$OUT" | grep -c 'PASS')" 3 "three verdicts reported"
rm -rf "$F"
F=$(make_fixture); stack_up "$F" '{"fail_files": ["0111_beta_gate.test.sql"]}'
run_rig "$F" run -j 3
assert_ne "$RC" 0 "one failing file turns a parallel run RED"
assert_contains "$OUT" "0111_beta_gate" "and it names the file that failed"
rm -rf "$F"

echo "== 31. an interrupted run does not report success =="
# The single worst failure mode available to a test harness. Bash defers a trap until the current
# AND-OR list finishes, and cmd_run's ends in `rc=1` — an ASSIGNMENT, status 0 — so the handler
# inherited 0 and exited 0 after reporting five tests of sixty. Under --expect-fail an abandoned
# mutation proof read as a clean PASS.
F=$(make_fixture); stack_up "$F" '{}'
_i=4; while [ "$_i" -le 60 ]; do printf 'select 1;\n' > "$F/supabase/tests/$(printf '%04d' "$_i")_pad_gate.test.sql"; _i=$((_i + 1)); done
# sigrun <fixture> <INT|TERM> — signal a `run` in flight. Sets SIGRC, SIGSEEN, SIGSENT.
sigrun() {
    _sr=$(FIXDIR="$1" SIGNAME="$2" python3 - <<'PY'
import os, signal, subprocess, time
fix = os.environ["FIXDIR"]
sig = getattr(signal, "SIG" + os.environ["SIGNAME"])
env = dict(os.environ)
env["PATH"] = fix + "/bin:" + env["PATH"]
env["RIG_TEST_STATE"] = fix + "/state.json"
env["RIG_TEST_TRANSCRIPT"] = fix + "/transcript"
env["MYCLICK_RIG_TMPDIR"] = fix + "/rigtmp"
# Its own process group, so the signal reaches the rig and not this helper.
p = subprocess.Popen(["bash", "scripts/sql-test-rig.sh", "run"], cwd=fix, env=env,
                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                     start_new_session=True, text=True)
seen, sent = 0, False
while True:
    line = p.stdout.readline()
    if not line:
        break
    if " PASS" in line or " FAIL" in line:
        seen += 1
    if not sent and seen >= 3:
        time.sleep(0.05)
        os.killpg(p.pid, sig)
        sent = True
p.wait()
print("%d %d %d" % (p.returncode, seen, 1 if sent else 0))
PY
)
    SIGRC=$(echo "$_sr" | cut -d' ' -f1)
    SIGSEEN=$(echo "$_sr" | cut -d' ' -f2)
    SIGSENT=$(echo "$_sr" | cut -d' ' -f3)
}
sigrun "$F" INT
assert_eq "$SIGSENT" 1 "the SIGINT was actually delivered while the run was in flight"
assert_ne "$SIGSEEN" 60 "and it did stop the run short of all 60 files"
assert_ne "$SIGRC" 0 "a run interrupted by Ctrl-C does NOT exit 0"
assert_eq "$SIGRC" 130 "it exits 130 — what a shell reports for SIGINT"
sigrun "$F" TERM
assert_eq "$SIGRC" 143 "and 143 for SIGTERM"
echo "== 31b. anti-vacuity: the same suite, uninterrupted, still exits 0 =="
run_rig "$F" run
assert_eq "$RC" 0 "an uninterrupted run of the same 60 files exits 0"
assert_contains "$OUT" "60 files requested" "having asked for all 60"
rm -rf "$F"

echo "== 32. the healer never writes to a stack another checkout built =="
# heal_stack ran BEFORE the ownership proof in both commands that have one, so a command that was
# about to refuse had already issued `create database postgres` to the stack it was refusing. On a
# sibling that is mid-swap that is not a repair: it takes the exact name that sibling's staged
# replacement is waiting to be renamed into, and destroys its only way back.
F=$(make_fixture)
stack_up "$F" '{"dbs": ["template0","template1","myclick_base","myclick_tmpl"], "comments": {"myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild against a sibling's wrecked stack exits non-zero"
assert_eq "$(tcount "$F" 'create database postgres')" 0 "and never created 'postgres' on it"
assert_contains "$OUT" "this checkout did not build it" "it refuses before the healer is even reached"
run_rig "$F" down
assert_ne "$RC" 0 "down against the same stack exits non-zero"
assert_eq "$(tcount "$F" 'create database postgres')" 0 "and it too created nothing"
# `status` has no stamp check, so it is where the healer actually runs against a foreign stack —
# and where the refusal has to come from the healer itself rather than from a command assertion.
run_rig "$F" status
assert_eq "$(tcount "$F" 'create database postgres')" 0 "status does not repair a stack it does not own either"
assert_contains "$OUT" "Not repairing" "the healer says it is leaving the repair alone"
assert_contains "$OUT" "/somewhere/else/worktree" "and names the checkout it belongs to"
stack_up "$F" '{"allowconn": "f", "comments": {"myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" run 0097
assert_eq "$(tcount "$F" 'allow_connections true')" 0 "a door another checkout's snapshot is holding shut is left shut"
echo "== 32b. anti-vacuity: on our OWN stack the healer still repairs =="
stack_up "$F" '{"dbs": ["template0","template1","myclick_base","myclick_tmpl"]}'
run_rig "$F" status
assert_eq "$(tcount "$F" 'create database postgres template myclick_base')" 1 "our own missing postgres IS recreated"
stack_up "$F" '{"allowconn": "f"}'
run_rig "$F" run 0097
assert_eq "$(tcount "$F" 'allow_connections true')" 1 "and our own shut door IS re-opened"
echo "== 32c. a replacement staged by another checkout is not overwritten =="
# Independent of the stamp on purpose: a sibling running an older copy of this script leaves a
# staged database and no stamp at all.
stack_up "$F" '{"dbs": ["template0","template1","myclick_base","myclick_tmpl","rig_999999_newpg_7"]}'
run_rig "$F" status
assert_eq "$RC" 0 "status still works"
assert_eq "$(tcount "$F" 'create database postgres')" 0 "the postgres name is NOT taken while another checkout's swap is unfinished"
assert_contains "$OUT" "rig_999999_newpg_7" "and it names the staged database it is protecting"
rm -rf "$F"

echo "== 33. rebuild does not destroy the old template before the new one exists =="
# The one statement in the file that broke the header's own promise, and its cost was real: a
# rebuild interrupted after it left a stack with no template at all, and every exit from that
# state pointed at `up`, which refuses on a built stack.
F=$(make_fixture); P=$(rigprefix "$F"); stack_up "$F" '{}'
run_rig "$F" rebuild
assert_eq "$RC" 0 "rebuild succeeds"
I_ASIDE=$(tindex "$F" "rename to ${P}staletmpl_")
I_NEW=$(tindex "$F" "rename to myclick_tmpl")
I_GONE=$(tlast "$F" "drop database if exists ${P}staletmpl_")
if [ -n "$I_ASIDE" ] && [ -n "$I_NEW" ] && [ -n "$I_GONE" ] \
   && [ "$I_ASIDE" -lt "$I_NEW" ] && [ "$I_NEW" -lt "$I_GONE" ]; then
    pass "the old template is moved aside, the new one renamed in, and only THEN is the old one dropped"
else fail "the old template is not preserved across the rebuild (aside=$I_ASIDE new=$I_NEW gone=$I_GONE)"; fi
# The property the early drop existed to buy is kept: while the chain replays there is no
# myclick_tmpl, so a concurrent run fails loudly instead of cloning a stale template.
I_CHAIN=$(tindex "$F" 'FILE ')
if [ -n "$I_ASIDE" ] && [ -n "$I_CHAIN" ] && [ "$I_ASIDE" -lt "$I_CHAIN" ]; then
    pass "and it stops being 'myclick_tmpl' before the chain replays, so a concurrent run finds none"
else fail "the stale template is still resolvable while the chain replays (aside=$I_ASIDE chain=$I_CHAIN)"; fi
# The canary clones the CANDIDATE, under its staging name, before anything takes the live name.
I_CANARY=$(tindex "$F" "template ${P}snap_")
I_LIVE=$(tlast "$F" 'rename to myclick_tmpl')
if [ -n "$I_CANARY" ] && [ -n "$I_LIVE" ] && [ "$I_CANARY" -lt "$I_LIVE" ]; then
    pass "the canary interrogates the candidate BEFORE it takes the live template name"
else fail "the canary runs after the candidate is already live (canary=$I_CANARY live=$I_LIVE)"; fi
rm -rf "$F"

echo "== 33b. a rejected candidate never takes the live template name (rebuild path) =="
# verify_template used to run AFTER snapshot_from_postgres had renamed the candidate into
# 'myclick_tmpl': a failed canary exited 1 with the judged-wrong template installed under the
# live name, and every subsequent `run` happily cloned it.
F=$(make_fixture); P=$(rigprefix "$F"); stack_up "$F" '{"canary_fails": true}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "a rebuild whose canary fails exits non-zero"
assert_contains "$OUT" "CANARY FAILED" "and shows the canary's finding"
assert_contains "$OUT" "put back" "and says the set-aside template went back"
assert_eq "$(tcount "$F" "snap_.* rename to myclick_tmpl")" 0 "the rejected candidate never became 'myclick_tmpl'"
assert_eq "$(tcount "$F" "staletmpl_.* rename to myclick_tmpl")" 1 "the set-aside template was renamed back into place"
DBS=$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["dbs"]))' "$F/state.json")
assert_contains "$DBS" "myclick_tmpl" "so a live 'myclick_tmpl' is still on the stack"
assert_absent "$DBS" "snap_" "the rejected candidate is gone"
assert_absent "$DBS" "staletmpl_" "and nothing is left parked under the stale name"
echo "== 33c. the same failure on the up path installs nothing =="
stack_up "$F" '{"status_url": null, "alive_ports": [], "containers": [], "dbs": ["postgres","template0","template1"], "comments": {}, "canary_fails": true}'
run_rig "$F" up
assert_ne "$RC" 0 "an up whose canary fails exits non-zero"
assert_contains "$OUT" "dropped rather than installed" "and says the candidate was dropped, not installed"
DBS=$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["dbs"]))' "$F/state.json")
assert_absent "$DBS" "myclick_tmpl" "no 'myclick_tmpl' exists — run refuses rather than cloning a judged-wrong template"
assert_absent "$DBS" "snap_" "and the rejected candidate is gone"
assert_eq "$(migcount "$F")" 60 "the migrations are back in the tree"
rm -rf "$F"

echo "== 33d. run refuses a template that was not built from this tree's chain =="
# Templates used to carry no freshness or provenance at all: one built by another checkout or
# branch, or predating a migration edit, was cloned without a murmur and every verdict off it was
# about the wrong schema. The template now carries a fingerprint of the chain that built it, and
# run recomputes the fingerprint from the working tree and refuses a mismatch, naming rebuild.
F=$(make_fixture); P=$(rigprefix "$F"); set_state "$F" '{}'
run_rig "$F" up
assert_eq "$RC" 0 "up builds the template"
assert_eq "$(tcount "$F" "comment on database ${P}snap_")" 1 "and stamps the chain fingerprint on the CANDIDATE, before promotion"
run_rig "$F" run 0097
assert_eq "$RC" 0 "anti-vacuity: run accepts the template it just built"
C_BEFORE=$(tcount "$F" "create database ${P}")
printf 'select 2; -- edited\n' >> "$F/supabase/migrations/0001_m.sql"
run_rig "$F" run 0097
assert_ne "$RC" 0 "after a migration edit, run refuses the now-stale template"
assert_contains "$OUT" "not built from this working tree's chain" "and says why"
assert_contains "$OUT" "sql-test-rig.sh rebuild" "naming rebuild as the remedy"
assert_eq "$(tcount "$F" "create database ${P}")" "$C_BEFORE" "and minted no clone off the stale template"
run_rig "$F" rebuild
assert_eq "$RC" 0 "rebuild rebuilds the template from the edited chain"
run_rig "$F" run 0097
assert_eq "$RC" 0 "and run accepts it again"
rm -rf "$F"

echo "== 34. every refusal names a command that will actually work =="
# Four separate exits used to say "run up", and `up` refuses on any stack whose `postgres` already
# carries the chain. The commonest way to reach them — a rebuild interrupted after the template
# went — therefore had no working exit named anywhere.
F=$(make_fixture)
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base"], "public_tables": 48}'
run_rig "$F" run 0097
assert_ne "$RC" 0 "run with no template refuses"
assert_contains "$OUT" "sql-test-rig.sh rebuild" "and points at rebuild, which is what works from here"
assert_absent "$OUT" "Run: scripts/sql-test-rig.sh up" "not at up, which would refuse on this stack"
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_tmpl"], "public_tables": 48, "comments": {}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild with no base snapshot refuses"
assert_contains "$OUT" "down && scripts/sql-test-rig.sh up" "and says the volume has to go first"
assert_contains "$OUT" "MYCLICK_RIG_ASSUME_OWNED=1" "and, unstamped, says down will need the ownership assertion"
echo "== 34c. a refused up never arms down (the incident class) =="
# The stamp used to land BEFORE the cold check: `up` against a populated stack nobody had stamped
# wrote this checkout's claim onto template1, refused as not-cold, and the refusal's "down && up"
# advice then sailed through `down`'s ownership check — `supabase stop --no-backup` against a
# stack the rig never built. An early version of this rig destroyed a live stack this way.
stack_up "$F" '{"dbs": ["postgres","template0","template1"], "public_tables": 48, "comments": {}}'
run_rig "$F" up
assert_ne "$RC" 0 "up refuses a populated stack nobody has stamped"
assert_contains "$OUT" "down && scripts/sql-test-rig.sh up" "the advice still names down as the only way to a cold volume"
assert_contains "$OUT" "MYCLICK_RIG_ASSUME_OWNED=1" "and says down will refuse without the ownership assertion"
assert_eq "$(tcount "$F" 'comment on database template1')" 0 "the refused up left template1 UNSTAMPED"
run_rig "$F" down
assert_ne "$RC" 0 "so the advised down still refuses — the refusal never armed it"
assert_eq "$(ccount "$F" 'stop')" 0 "and supabase stop was never invoked"
echo "== 34b. anti-vacuity: on a stack with nothing built, the answer really is 'up' =="
stack_up "$F" '{"dbs": ["postgres","template0","template1"], "public_tables": 0, "comments": {}}'
run_rig "$F" status
assert_contains "$OUT" "will work from here:  scripts/sql-test-rig.sh up" "an unbuilt stack is told to run up"
echo "== 34d. advice on a stack ANOTHER checkout stamped never names the override (run path) =="
# Checkout B's `run` lands mid-flight in checkout A's rebuild: the template is moved aside,
# postgres is populated, and A's stamp is on template1 and the base. The advice here used to be
# the override incantation — MYCLICK_RIG_ASSUME_OWNED=1 down — and following it ran
# `supabase stop --no-backup` underneath A's rebuild. A stamped stack must get the owner's name
# and the wait-or-separate-stack advice instead; the override line is reserved for the UNSTAMPED
# case, where the half-built stack is plausibly the operator's own.
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base"], "public_tables": 48, "comments": {"template1": "myclick-rig checkout=/somewhere/else/worktree", "myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" run 0097
assert_ne "$RC" 0 "run with no template still refuses on a sibling's stack"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "the override incantation is NOT offered on a stack another checkout stamped"
assert_contains "$OUT" "/somewhere/else/worktree" "the advice names the checkout that owns the stack"
assert_contains "$OUT" "let that checkout finish" "and says to wait, or take a separate stack"
assert_eq "$(ccount "$F" 'stop')" 0 "supabase stop was never invoked"
echo "== 34e. the same distinction on the rebuild path (base lost, stack stamped by A) =="
# assert_base_present fires BEFORE the ownership check in cmd_rebuild, so its advice is the one
# checkout B actually reads on a stamped-by-A stack that lost its base snapshot.
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_tmpl"], "public_tables": 48, "comments": {"template1": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild with no base on a sibling's stack refuses"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "and its advice never names the override either"
assert_contains "$OUT" "/somewhere/else/worktree" "it names the owning checkout"
assert_eq "$(ccount "$F" 'stop')" 0 "supabase stop was never invoked"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "and nothing was dropped"
echo "== 34f. anti-vacuity: the same two states UNSTAMPED still offer the override =="
# The claim=2 half of the distinction, on the run path (test 34 covers the rebuild path). With no
# stamp anywhere the populated stack is plausibly the operator's own half-built one, and the
# override advice must survive — deleting it entirely would leave claim=2 with no printed exit.
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_base"], "public_tables": 48, "comments": {}}'
run_rig "$F" run 0097
assert_ne "$RC" 0 "run with no template refuses on the unstamped stack too"
assert_contains "$OUT" "MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh down" "but here the override advice IS printed"
rm -rf "$F"

echo "== 34g. docker off PATH: a sibling-stamped stack is refused without the override =="
# With docker gone, assert_stack_is_ours cannot ask who owns the port, and the checkout stamp is
# the only witness left. Stamped by ANOTHER checkout (claim=1) the refusal must name the owner
# and never the override — the same rule as every claim=1 refusal above — and unstamped (claim=2)
# the override advice survives, because a stack this rig cannot identify is then plausibly the
# operator's own. The invocation completing at all is the no-hang half of the property: the stamp
# probe runs before docker's absence is even worked around, and it must not wedge the refusal.
F=$(make_fixture)
NODOCKER=$(make_nodocker_path "$F")
stack_up "$F" '{"comments": {"template1": "myclick-rig checkout=/somewhere/else/worktree"}}'
RC=0
OUT=$(cd "$F" && PATH="$NODOCKER" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      RIG_TEST_CLI="$F/clilog" MYCLICK_RIG_TMPDIR="$F/rigtmp" bash scripts/sql-test-rig.sh rebuild 2>&1) || RC=$?
assert_ne "$RC" 0 "rebuild refuses when docker cannot vouch for the stack"
assert_contains "$OUT" "docker is not on PATH" "and says docker is what it is missing"
assert_contains "$OUT" "/somewhere/else/worktree" "the stamp still names the owning checkout"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "and the override is never printed for a stack another checkout stamped"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "nothing was dropped"
stack_up "$F" '{"comments": {}}'
RC=0
OUT=$(cd "$F" && PATH="$NODOCKER" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
      RIG_TEST_CLI="$F/clilog" MYCLICK_RIG_TMPDIR="$F/rigtmp" bash scripts/sql-test-rig.sh rebuild 2>&1) || RC=$?
assert_ne "$RC" 0 "unstamped, the same refusal still fires"
assert_contains "$OUT" "MYCLICK_RIG_ASSUME_OWNED=1" "but with no stamp anywhere the override IS the advice"
rm -rf "$F"

echo "== 35. a template is never built from a partial migration chain =="
# park_migrations guards the count on the way OUT of the tree; nothing guarded it on the way back
# IN. An empty park directory made apply_chain apply nothing, return success, and let `up`
# snapshot a chainless database as "Template ready" — every test off it green for the wrong
# reason. Driven directly, because the trigger is a second invocation emptying the park directory
# inside a window too small to land by hand.
F=$(make_fixture); stack_up "$F" '{}'
mkdir -p "$F/emptypark" "$F/fullpark"
cp "$F"/supabase/migrations/*.sql "$F/fullpark/"
chain_call() {
    RC=0
    OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
        MYCLICK_RIG_TMPDIR="$F/rigtmp" MYCLICK_PARK_DIR="$1" DB_URL="$LIVE_URL" \
        bash -c '. scripts/sql-test-rig.sh; apply_chain' 2>&1) || RC=$?
}
chain_call "$F/emptypark"
assert_ne "$RC" 0 "apply_chain refuses a park directory that has gone empty"
assert_contains "$OUT" "Applied only 0 migrations" "and says how few it found"
assert_contains "$OUT" "partial chain" "and why that is refused"
echo "== 35b. anti-vacuity: the same call over a full park directory succeeds =="
chain_call "$F/fullpark"
assert_eq "$RC" 0 "a full park directory applies"
assert_contains "$OUT" "60 migrations from zero" "having applied all 60"
rm -rf "$F"

echo "== 35c. the count applied must EQUAL the count parked, not merely clear the floor =="
# The floor alone let a park directory lose up to ten files (60 parked, floor 50) and still build
# a "complete" template. park_migrations records what it moved; apply_chain holds the apply count
# to exactly that. Driven through park_migrations itself, so the recorded count is the real one.
F=$(make_fixture); stack_up "$F" '{}'
RC=0
OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" RIG_TEST_TRANSCRIPT="$F/transcript" \
    MYCLICK_RIG_TMPDIR="$F/rigtmp" DB_URL="$LIVE_URL" \
    bash -c '. scripts/sql-test-rig.sh; park_migrations; rm "$PARK"/0001_m.sql "$PARK"/0002_m.sql "$PARK"/0003_m.sql "$PARK"/0004_m.sql "$PARK"/0005_m.sql; apply_chain' 2>&1) || RC=$?
assert_ne "$RC" 0 "apply_chain refuses when fewer migrations applied than were parked"
assert_contains "$OUT" "park_migrations moved 60" "and says how many were parked"
assert_contains "$OUT" "Applied 55 migrations" "against how many actually applied"
assert_contains "$OUT" "partial chain" "and why that is refused"
rm -rf "$F"

echo "== 36. a healer that cannot read the stack says so instead of shrugging =="
# `|| echo unknown` fell straight through to `return 0`, and the state the healer exists to repair
# is the same state that makes the connection flaky: while `postgres` is missing the postmaster
# itself answers "the database system is not accepting connections". The next command then died on
# a raw psql error instead of the diagnosis the healer had just declined to make.
F=$(make_fixture); stack_up "$F" '{"probe_fails": true}'
run_rig "$F" status
assert_contains "$OUT" "did not answer, twice" "it reports that it could not read the state of 'postgres'"
assert_eq "$(tcount "$F" 'allow_connections')" 0 "and repairs nothing on a guess"
echo "== 36b. anti-vacuity: a stack that answers is not reported unreadable =="
stack_up "$F" '{}'
run_rig "$F" status
assert_absent "$OUT" "did not answer" "a healthy stack produces no such report"
rm -rf "$F"

echo "== 37. up proves ownership BEFORE it touches the working tree =="
F=$(make_fixture)
stack_up "$F" '{"comments": {"myclick_base": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" up
assert_ne "$RC" 0 "up against a sibling checkout's stack refuses"
assert_eq "$(ccount "$F" 'start')" 0 "and never booted a stack to find that out"
assert_eq "$(migcount "$F")" 60 "the migrations were never moved out of the tree"
assert_contains "$(cat "$F/supabase/config.toml")" "enabled = true" "and config.toml was never edited"
echo "== 37b. anti-vacuity: with nothing running, up still boots a stack =="
F2=$(make_fixture); set_state "$F2" '{}'
run_rig "$F2" up
assert_eq "$RC" 0 "up from nothing succeeds"
assert_eq "$(ccount "$F2" 'start')" 1 "and did boot the stack"
rm -rf "$F" "$F2"
echo "== 37c. and a HALF-started stack is finished, not refused =="
# The ownership pre-check must not turn `up` into a loop. Containers alive but nothing answering
# is exactly the state `up` exists to fix, and resolve_urls — right for every other command —
# refuses there and tells you to run `up`. From `up`.
F=$(make_fixture)
set_state "$F" '{"status_url": null, "alive_ports": [], "containers": [{"name": "supabase_db_fixtureproj", "port": 59999, "project": "fixtureproj"}]}'
run_rig "$F" up
assert_eq "$RC" 0 "up finishes starting a stack whose containers are up but which answers nothing"
assert_eq "$(ccount "$F" 'start')" 1 "it called supabase start"
assert_absent "$OUT" "Refusing to guess" "and never refused for want of a URL it was about to create"
rm -rf "$F"

echo "== 38. losing the base snapshot does not strip the stack of its owner =="
# Found on a live stack while verifying the fix above, which is the only reason it is here. With
# the stamp living ONLY on the base snapshot, a base that is dropped — by hand, or by an `up`
# killed inside the snapshot swap — leaves every command refusing: `rebuild` for want of a base,
# `up` because `postgres` already carries the chain, and `down` (the way out, and the command the
# refusal names) because the proof of ownership went with the snapshot. The only exit left was the
# override that switches the whole guard off. So the stack is stamped on template1 as well, which
# nothing here ever drops.
F=$(make_fixture)
stack_up "$F" "$(printf '{"dbs": ["postgres","template0","template1","myclick_tmpl"], "public_tables": 48, "comments": {"template1": "myclick-rig checkout=%s"}}' "$F")"
run_rig "$F" rebuild
assert_ne "$RC" 0 "rebuild still refuses — there is genuinely no base to rebuild from"
assert_contains "$OUT" "down && scripts/sql-test-rig.sh up" "and it names down as the way out"
run_rig "$F" down
assert_eq "$RC" 0 "and down WORKS, because the stack's stamp did not live on the snapshot"
assert_eq "$(ccount "$F" 'stop --project-id')" 1 "it stopped this project explicitly"
echo "== 38b. anti-vacuity: a template1 stamp naming another checkout is still refused =="
stack_up "$F" '{"dbs": ["postgres","template0","template1","myclick_tmpl"], "public_tables": 48, "comments": {"template1": "myclick-rig checkout=/somewhere/else/worktree"}}'
run_rig "$F" down
assert_ne "$RC" 0 "down refuses a stack another checkout stamped on template1"
assert_contains "$OUT" "/somewhere/else/worktree" "and names it"
assert_eq "$(ccount "$F" 'stop')" 0 "and stops nothing"
echo "== 38c. a foreign stamp on EITHER object refuses, and up claims the stack before it builds =="
stack_up "$F" "$(printf '{"comments": {"myclick_base": "myclick-rig checkout=%s", "template1": "myclick-rig checkout=/somewhere/else/worktree"}}' "$F")"
run_rig "$F" rebuild
assert_ne "$RC" 0 "our own base stamp does not override another checkout's stack stamp"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "and nothing was dropped"
run_rig "$F" up
assert_ne "$RC" 0 "and up refuses to build over it too"
assert_contains "$OUT" "another checkout's snapshots" "saying whose it is"
rm -rf "$F"
F=$(make_fixture); set_state "$F" '{}'
run_rig "$F" up
assert_eq "$RC" 0 "up succeeds"
I_COLD=$(tindex "$F" "pg_tables where schemaname='public'")
I_STAMP=$(tindex "$F" 'comment on database template1')
I_SNAP=$(tindex "$F" "create database $(rigprefix "$F")snap_")
if [ -n "$I_STAMP" ] && [ -n "$I_SNAP" ] && [ "$I_STAMP" -lt "$I_SNAP" ]; then
    pass "the stack is claimed BEFORE the first snapshot, so a failed build still leaves a stack that can be stopped"
else fail "the stack stamp is written after the build begins (stamp=$I_STAMP first-snapshot=$I_SNAP)"; fi
# ...but never before the cold proof: a stamp written ahead of the refusal is what armed `down`
# against a stack the rig did not build (test 34c is the behavioural half of this).
if [ -n "$I_COLD" ] && [ -n "$I_STAMP" ] && [ "$I_COLD" -lt "$I_STAMP" ]; then
    pass "and only AFTER the database is proven cold, so a refusal leaves no claim behind"
else fail "the stamp is written before the cold proof (cold=$I_COLD stamp=$I_STAMP)"; fi
rm -rf "$F"

echo "== 38d. a stock template1 comment is not somebody's claim =="
# Found on a REAL stack, minutes after the template1 stamp was added, and invisible here until the
# double was taught to carry the comments initdb writes: `template1` arrives commented "default
# template for new databases", the rig read that as another checkout's stamp, and every
# destructive command refused on a brand-new stack. Only a comment carrying this rig's own prefix
# is a claim.
F=$(make_fixture)
stack_up "$F" '{"comments": {}}'
run_rig "$F" rebuild
assert_ne "$RC" 0 "with no rig stamp anywhere, rebuild refuses — nobody has claimed the stack"
assert_contains "$OUT" "checkout stamp : absent" "and says the stamp is ABSENT, not that somebody else holds it"
assert_absent "$OUT" "default template for new databases" "initdb's own comment is never quoted back as an owner"
assert_eq "$(tcount "$F" 'drop database postgres')" 0 "and nothing was dropped either way"
stack_up "$F" "$(printf '{"comments": {"template1": "myclick-rig checkout=%s"}}' "$F")"
run_rig "$F" rebuild
assert_eq "$RC" 0 "anti-vacuity: a real rig stamp on template1 IS accepted"
rm -rf "$F"

echo "== 39. static checks =="
if bash -n "$RIG"; then pass "bash -n is clean"; else fail "bash -n failed"; fi
assert_eq "$(grep -cE '://[^ \"]*:[0-9]{4,5}' "$RIG" || true)" 0 "no connection string in the file hardcodes a port"
# The sibling of the port check, for the OTHER shared namespace. Test 27 proves the behaviour; this
# catches the one-line regression that produces it, wherever in the file it moves to. Removing
# $RIGKEY from the scratch-directory default re-creates the defect that was hit live — one
# checkout's config.toml overwritten with a foreign project_id, 112 git-tracked migrations moved
# into another checkout's park directory — and every behavioural test still passed, because they
# all set MYCLICK_RIG_TMPDIR.
BADTMP=$(grep -nE '^[A-Za-z_]+=.*/tmp/' "$RIG" | grep -v 'RIGKEY' || true)
assert_eq "${BADTMP:-none}" "none" "every default path this rig keeps under /tmp is keyed to the checkout"
# A helper that installs its own EXIT handler and then clears it deletes whatever the caller had
# installed. There is one handler in this file, at the top, and the helpers only flip flags.
assert_eq "$(sed -n '/^snapshot_from_postgres()/,/^}/p' "$RIG" | grep -c 'trap' || true)" 0 \
    "snapshot_from_postgres installs no EXIT handler of its own"
# cmd_rebuild does now touch INT/TERM — it has to, to make the swap uninterruptible — but it must
# never touch EXIT, which is what used to delete the caller's cleanup handler.
assert_eq "$(sed -n '/^cmd_rebuild()/,/^}/p' "$RIG" | grep -c 'EXIT' || true)" 0 \
    "cmd_rebuild never touches the EXIT handler"
assert_eq "$(grep -cE '^[[:space:]]+trap - EXIT' "$RIG" || true)" 1 \
    "the only place EXIT is cleared is inside the cleanup handler itself"
assert_eq "$(grep -cE '^trap .*rig_cleanup' "$RIG" || true)" 3 "one handler, installed at the top for EXIT and for each signal"
assert_eq "$(grep -cE '^trap ' "$RIG" || true)" 3 "and nothing else installs a top-level handler"
# A trap command is not told which signal fired it, so `trap rig_cleanup EXIT INT TERM` cannot
# exit 128+signo — it inherits $?, and after cmd_run's AND-OR list that is the status of an
# ASSIGNMENT, which is 0. Assert the signal handlers pass their own name.
if grep -q "trap 'rig_cleanup INT' INT" "$RIG" && grep -q "trap 'rig_cleanup TERM' TERM" "$RIG"; then
    pass "the signal handlers name their own signal, so an interrupted run can exit non-zero"
else fail "the signal traps do not pass their signal name, so the exit status comes from \$?"; fi
if grep -q 'BASH_SOURCE\[0\]}" = "\$0"' "$RIG"; then pass "reading or sourcing the file runs no command"
else fail "the dispatch is not guarded, so parsing or sourcing the rig would run a command"; fi
# A18 live proof: Postgres `datallowconn::text` returns 'true'/'false', not 't'/'f'. Comparing
# ::text to 'f' silently never healed a real closed door (shim fixtures return 't'/'f', so the
# suite stayed green). The healer must normalise via CASE WHEN / _pg_datallowconn_tf.
if grep -q '_pg_datallowconn_tf' "$RIG" && ! grep -q 'datallowconn::text' "$RIG"; then
    pass "heal/run read datallowconn via t/f normalisation, not bare ::text"
else
    fail "heal/run still read datallowconn::text (A18: live Postgres returns true/false, not t/f)"
fi

echo "== 40. the CI runner's own collation never lets a missing verdict read as a pass =="
# supabase-sql-tests.yml carries a SECOND implementation of clone-per-test, with its own collation,
# and it is the one CI actually runs — nothing above this line touches it. The property that
# matters is at the bottom of it: a worker that dies without recording a verdict must be a FAIL,
# because an absent answer is the one thing that must never read as success. The step's script is
# extracted from the workflow AS SHIPPED; only its three hardcoded /tmp paths are redirected into
# the fixture, so what runs here is the text that runs in CI.
F=$(make_fixture); stack_up "$F" '{}'
printf '#!/bin/sh\necho 3\n' > "$F/bin/nproc"; chmod +x "$F/bin/nproc"
WF="$SELF_DIR/../.github/workflows/supabase-sql-tests.yml"
python3 - "$WF" "Run supabase/tests" > "$F/ci-step.sh" <<'PY'
import re, sys
path, want = sys.argv[1], sys.argv[2]
lines = open(path).read().split("\n")
start = next((n for n, l in enumerate(lines) if l.strip() == "- name: " + want), None)
if start is None:
    sys.exit(0)                      # emit nothing; the assertion below reports it
run = next((n for n in range(start, len(lines)) if re.match(r"^\s+run: \|\s*$", lines[n])), None)
if run is None:
    sys.exit(0)
body = lines[run + 1:]
indent = len(body[0]) - len(body[0].lstrip())
out = []
for l in body:
    if not l.strip():
        out.append("")
        continue
    if len(l) - len(l.lstrip()) < indent:
        break
    out.append(l[indent:])
print("\n".join(out))
PY
if [ -s "$F/ci-step.sh" ]; then pass "the 'Run supabase/tests' step was located in the workflow and extracted"
else fail "could not extract the 'Run supabase/tests' step from $WF — was it renamed?"; fi
sed -e "s|/tmp/sql-test-logs|$F/ci-logs|g" -e "s|/tmp/sql-test-results|$F/ci-results|g" \
    "$F/ci-step.sh" > "$F/ci-run.sh"
ci_run() {
    RC=0
    rm -rf "$F/ci-logs" "$F/ci-results" "$F/ci-results.tsv"
    : > "$F/summary"
    OUT=$(cd "$F" && PATH="$F/bin:$PATH" RIG_TEST_STATE="$F/state.json" \
        RIG_TEST_TRANSCRIPT="$F/ci-transcript" \
        CTL_URL="postgresql://supabase_admin:postgres@127.0.0.1:$PORT/template1" \
        OWNER_BASE="postgresql://postgres:postgres@127.0.0.1:$PORT" \
        DB_URL="$LIVE_URL" TEMPLATE_DB=myclick_tmpl GITHUB_STEP_SUMMARY="$F/summary" \
        bash ci-run.sh 2>&1) || RC=$?
}
ci_run
assert_eq "$RC" 0 "with every test passing, the CI runner reports success"
assert_contains "$OUT" "3 passed, 0 failed" "and counts all three"
assert_absent "$(cat "$F/summary")" "no verdict" "no worker went missing"
stack_up "$F" '{"kill_files": ["0111_beta_gate"]}'
ci_run
assert_ne "$RC" 0 "a worker killed before it can record a verdict turns the job RED"
assert_contains "$(cat "$F/summary")" "worker produced no verdict" "and the summary says the verdict was missing"
assert_absent "$OUT" "0 failed" "it is never counted as a pass"
rm -rf "$F"

echo
if [ "$FAILS" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILS ASSERTION(S) FAILED"
exit 1
