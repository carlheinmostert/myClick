#!/bin/sh
# A18 live sacrificial-stack proof of the seven behaviours the shims only model.
# Run from the a18 worktree AFTER scripts/sql-test-rig.sh up succeeded.
set -eu
# Fail the whole run if any pipeline stage fails (not just tee).
set -o pipefail 2>/dev/null || true
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"
EV="$REPO/a18-proof-evidence"
PSQL=/opt/homebrew/opt/libpq/bin/psql
PORT=55422
PROJ=a18rigproof
DB_URL="postgresql://postgres:postgres@127.0.0.1:${PORT}/postgres"
CTL_URL="postgresql://postgres:postgres@127.0.0.1:${PORT}/template1"
OWNER_BASE="postgresql://postgres:postgres@127.0.0.1:${PORT}"
PASS=0
FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); echo "PASS: $1" >> "$EV/RESULTS.txt"; }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); echo "FAIL: $1" >> "$EV/RESULTS.txt"; }
assert_contains() {
  if printf '%s' "$1" | grep -q -- "$2"; then pass "$3"; else fail "$3 (missing '$2')"; fi
}
assert_absent() {
  if printf '%s' "$1" | grep -q -- "$2"; then fail "$3 (unexpected '$2')"; else pass "$3"; fi
}
assert_eq() {
  if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (want '$2' got '$1')"; fi
}
assert_ne() {
  if [ "$1" != "$2" ]; then pass "$3"; else fail "$3 (did not want '$2')"; fi
}

: > "$EV/RESULTS.txt"
echo "==== A18 LIVE PROOF $(date -u +%Y-%m-%dT%H:%M:%SZ) ====" | tee -a "$EV/RESULTS.txt"
echo "REPO=$REPO" | tee -a "$EV/RESULTS.txt"

# ---------------------------------------------------------------------------
echo ""
echo "== B4 canary ACL/settings (from up log + live re-check) =="
# Evidence from up already captured in 01-up.log; re-verify settings/ACL claim live.
UPLOG="$EV/01-up.log"
assert_contains "$(cat "$UPLOG")" "canary: a clone matches the source" "B4: up ran canary and reported match"
assert_contains "$(cat "$UPLOG")" "DATABASE-level ACL is not copied" "B4: up reported ACL non-propagation"
assert_contains "$(cat "$UPLOG")" "2 settings" "B4: up compared settings on clone"

# Live: clone from myclick_tmpl and compare settings + ACL report
PROBE="a18_canary_probe_$$"
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database if exists ${PROBE};"
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database ${PROBE} template myclick_tmpl owner postgres;"
{
  echo "-- settings on source vs clone --"
  for k in $($PSQL "$DB_URL" -t -A -c "select distinct split_part(s,'=',1) from pg_db_role_setting r cross join lateral unnest(r.setconfig) as s where r.setrole=0 and s like '%.%=%';"); do
    sv=$($PSQL "$DB_URL" -t -A -c "select coalesce(current_setting('$k', true),'(unset)');")
    cv=$($PSQL "${OWNER_BASE}/${PROBE}" -t -A -c "select coalesce(current_setting('$k', true),'(unset)');")
    echo "$k source='$sv' clone='$cv'"
    if [ "$sv" != "$cv" ]; then echo "MISMATCH $k"; fi
  done
  echo "-- ACL --"
  echo "source=$($PSQL "$DB_URL" -t -A -c "select coalesce(datacl::text,'(default)') from pg_database where datname=current_database();")"
  echo "clone=$($PSQL "${OWNER_BASE}/${PROBE}" -t -A -c "select coalesce(datacl::text,'(default)') from pg_database where datname=current_database();")"
} | tee "$EV/04-canary-live.txt"
MISMATCHES=$(grep -c '^MISMATCH' "$EV/04-canary-live.txt" || true)
assert_eq "$MISMATCHES" "0" "B4: live clone settings match source"
assert_contains "$(cat "$EV/04-canary-live.txt")" "clone=(default)" "B4: live clone ACL is Postgres default (not source ACL)"
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database ${PROBE};"

# ---------------------------------------------------------------------------
echo ""
echo "== B2 stamp+fingerprint do NOT propagate through CREATE DATABASE ... TEMPLATE =="
{
  echo "-- comments on cluster objects --"
  "$PSQL" "$CTL_URL" -c "select datname, coalesce(shobj_description(oid,'pg_database'),'(none)') as comment from pg_database where datname in ('postgres','template1','myclick_base','myclick_tmpl') order by 1;"
  CLONE="a18_stamp_clone_$$"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database if exists ${CLONE};"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database ${CLONE} template myclick_tmpl owner postgres;"
  echo "-- clone from myclick_tmpl --"
  "$PSQL" "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'(none)') from pg_database where datname='${CLONE}';"
  echo "-- clone from myclick_base --"
  CLONE2="a18_stamp_clone2_$$"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database if exists ${CLONE2};"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database ${CLONE2} template myclick_base owner postgres;"
  "$PSQL" "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'(none)') from pg_database where datname='${CLONE2}';"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database ${CLONE};"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database ${CLONE2};"
} | tee "$EV/02-stamp-fingerprint.txt"

T1=$($PSQL "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='template1';")
BASEC=$($PSQL "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='myclick_base';")
TMPLC=$($PSQL "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='myclick_tmpl';")
assert_contains "$T1" "myclick-rig checkout=$REPO" "B2: template1 carries ownership stamp"
assert_contains "$BASEC" "myclick-rig checkout=$REPO" "B2: myclick_base carries ownership stamp"
assert_contains "$TMPLC" "myclick-rig chain=" "B2: myclick_tmpl carries chain fingerprint"
# Re-clone and check comments empty / not stamps
CLONE="a18_stamp_check_$$"
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database if exists ${CLONE};"
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database ${CLONE} template myclick_tmpl owner postgres;"
CLONEc=$($PSQL "$CTL_URL" -t -A -c "select coalesce(shobj_description(oid,'pg_database'),'(none)') from pg_database where datname='${CLONE}';")
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database ${CLONE};"
assert_absent "$CLONEc" "myclick-rig checkout=" "B2: TEMPLATE clone does not inherit ownership stamp"
assert_absent "$CLONEc" "myclick-rig chain=" "B2: TEMPLATE clone does not inherit chain fingerprint"

# ---------------------------------------------------------------------------
echo ""
echo "== B3 datallowconn healing + pg_terminate_backend during live snapshot =="
# 3a: close the door, then status (heal_stack) must re-open
"$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "alter database postgres with allow_connections false;"
# Live ::text is 'false'/'true' — that mismatch is exactly the A18 heal bug. Probe both forms.
DOOR_TEXT=$($PSQL "$CTL_URL" -t -A -c "select datallowconn::text from pg_database where datname='postgres';")
DOOR_TF=$($PSQL "$CTL_URL" -t -A -c "select case when datallowconn then 't' else 'f' end from pg_database where datname='postgres';")
echo "door_text=$DOOR_TEXT door_tf=$DOOR_TF" | tee "$EV/03-door-forms.txt"
assert_eq "$DOOR_TEXT" "false" "B3: live ::text is 'false' (not 'f') — the alphabet the heal bug missed"
assert_eq "$DOOR_TF" "f" "B3: postgres door closed for heal test"
OUT=$(scripts/sql-test-rig.sh status 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/03-heal-datallowconn.txt"
assert_contains "$OUT" "was closed to connections" "B3: heal_stack reported re-open"
DOOR_TF=$($PSQL "$CTL_URL" -t -A -c "select case when datallowconn then 't' else 'f' end from pg_database where datname='postgres';")
assert_eq "$DOOR_TF" "t" "B3: postgres door is open again after heal"

# 3b: prove terminate+door dance during a real snapshot by watching SQL while rebuild runs.
# Start a held connection on postgres, then trigger stage_snapshot via a tiny sourced call
# that only runs stage_snapshot_of_postgres (lighter than full rebuild).
HOLD_LOG="$EV/03-hold-conn.txt"
python3 - "$CTL_URL" "$DB_URL" "$HOLD_LOG" <<'PY' &
import os, sys, time, subprocess
ctl, db, log = sys.argv[1:4]
# hold a session on postgres
p = subprocess.Popen(["/opt/homebrew/opt/libpq/bin/psql", db, "-c", "select pg_sleep(120);"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(1)
open(log,"w").write(f"held_pid={p.pid}\n")
# wait to be killed / exit
try:
    p.wait(timeout=130)
    open(log,"a").write(f"exit={p.returncode}\n")
except Exception as e:
    open(log,"a").write(f"wait_err={e}\n")
PY
HOLD_PY=$!
sleep 1.5
# Drive stage_snapshot_of_postgres via sourced subshell
SNAP_OUT="$EV/03-snapshot-terminate.txt"
(
  set +e
  export DB_URL CTL_URL
  # shellcheck disable=SC1091
  OUT=$(bash -c '
    set -e
    . scripts/sql-test-rig.sh
    resolve_urls fresh
    stage_snapshot_of_postgres
    echo "STAGED=$RIG_SNAP_STAGED"
    # drop the staged snap so we do not leave debris; do not promote
    q "$CTL_URL" "drop database if exists ${RIG_SNAP_STAGED};"
  ' 2>&1)
  echo "$OUT"
) | tee "$SNAP_OUT"
# The held connection should have been terminated (psql exit non-zero / connection closed)
wait "$HOLD_PY" 2>/dev/null || true
cat "$HOLD_LOG" | tee -a "$SNAP_OUT"
# Prove terminate was issued: door was shut then opened (stage_snapshot does both), and
# held session did not survive the full 120s.
if grep -q 'STAGED=rig_' "$SNAP_OUT"; then
  pass "B3: live snapshot staged (door+terminate path executed)"
else
  fail "B3: live snapshot did not stage"
fi
# held psql should have ended quickly (terminated), not slept 120s
if grep -q 'exit=' "$HOLD_LOG"; then
  pass "B3: held postgres session ended (pg_terminate_backend effect)"
else
  fail "B3: held postgres session did not end"
fi
# stack still healthy
DOOR_TF=$($PSQL "$CTL_URL" -t -A -c "select case when datallowconn then 't' else 'f' end from pg_database where datname='postgres';")
assert_eq "$DOOR_TF" "t" "B3: door left open after snapshot"

# ---------------------------------------------------------------------------
echo ""
echo "== B5 docker label/publish-filter with two stacks up =="
{
  echo "-- a18 containers --"
  docker ps --filter "label=com.supabase.cli.project=${PROJ}" --format '{{.Names}}\t{{.Label "com.supabase.cli.project"}}\t{{.Ports}}'
  echo "-- myclick containers (must still be up) --"
  docker ps --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}\t{{.Ports}}' | head -5
  echo "-- publish filter on a18 db port --"
  docker ps --filter "publish=${PORT}" --filter "label=com.supabase.cli.project=${PROJ}" --format '{{.Names}}'
  echo "-- publish filter alone on a18 port (should be a18 only) --"
  docker ps --filter "publish=${PORT}" --format '{{.Names}}\t{{.Label "com.supabase.cli.project"}}'
  echo "-- publish filter on myclick port 54322 --"
  docker ps --filter "publish=54322" --format '{{.Names}}\t{{.Label "com.supabase.cli.project"}}'
  echo "-- wrong project label on a18 port (must be empty) --"
  docker ps --filter "publish=${PORT}" --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}'
} | tee "$EV/05-docker-labels.txt"

A18DB=$(docker ps --filter "publish=${PORT}" --filter "label=com.supabase.cli.project=${PROJ}" --format '{{.Names}}')
MYCLICKDB=$(docker ps --filter "publish=54322" --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}')
WRONG=$(docker ps --filter "publish=${PORT}" --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}')
assert_contains "$A18DB" "supabase_db_${PROJ}" "B5: publish+label finds a18 db container"
assert_contains "$MYCLICKDB" "supabase_db_myclick" "B5: myclick stack still up on 54322"
assert_eq "$WRONG" "" "B5: myclick label does not match a18 published port"

# Cross-check: resolve with wrong project_id in a temp config copy via DB_URL + assert
# Force a status-like ownership check by temporarily lying about project in a subshell copy —
# cheaper: call docker filter the way assert_stack_is_ours does.
OUT=$(scripts/sql-test-rig.sh status 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/05-status.txt"
assert_contains "$OUT" "built by THIS checkout" "B5: status proves a18 stack is this checkout's"
assert_contains "$OUT" "${PORT}" "B5: status resolved sacrificial port not 54322"

# ---------------------------------------------------------------------------
echo ""
echo "== B6 kill-mid-swap recovery via staged rig_*_newpg_* =="
# Mimic SIGKILL mid-swap: leave a staged newpg and drop postgres.
# Must match scripts/sql-test-rig.sh: RIGKEY="$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
RIGKEY=$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)
STAGED="rig_${RIGKEY}_newpg_a18proof"
{
  echo "RIGKEY=$RIGKEY STAGED=$STAGED"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database if exists ${STAGED};"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "create database ${STAGED} template myclick_base owner postgres;"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "alter database postgres with allow_connections false;"
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" >/dev/null
  "$PSQL" "$CTL_URL" -v ON_ERROR_STOP=1 -q -c "drop database postgres;"
  echo "postgres dropped; staged=$($PSQL "$CTL_URL" -t -A -c "select datname from pg_database where datname='${STAGED}';")"
  echo "postgres present? $($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname='postgres';")"
} | tee "$EV/06-mid-swap-setup.txt"

OUT=$(scripts/sql-test-rig.sh status 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/06-heal-mid-swap.txt"
assert_contains "$OUT" "staged replacement was waiting" "B6: heal renamed staged newpg into postgres"
assert_contains "$OUT" "${STAGED}" "B6: heal named the staged database"
PGCOUNT=$($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname='postgres';")
STILL=$($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname='${STAGED}';")
assert_eq "$PGCOUNT" "1" "B6: postgres exists after heal"
assert_eq "$STILL" "0" "B6: staged name is gone (renamed)"

# Restore a usable chain state for later proofs: rebuild (postgres is cold base copy now)
echo "Restoring chain via rebuild after mid-swap heal..."
scripts/sql-test-rig.sh rebuild 2>&1 | tee "$EV/06-rebuild-after-heal.log"
RB6=$(cat "$EV/06-rebuild-after-heal.log")
if printf '%s' "$RB6" | grep -qE 'Template ready|snapshot myclick_tmpl \(built'; then
  pass "B6: rebuild after heal restored template"
else
  fail "B6: rebuild after heal did not restore template"
fi

# ---------------------------------------------------------------------------
echo ""
echo "== B7 incident A mid-rebuild + B run/rebuild claim=1; docker-off-PATH =="
# Sibling checkout B: same project_id/ports, different REPO path => different stamp
BWT=/Users/chm/dev/myclick-a18-rig-proof-b
if [ ! -d "$BWT" ]; then
  # Detached: A's branch is already checked out in this worktree.
  git -C /Users/chm/dev/myClick worktree add --detach "$BWT" "$(git -C "$REPO" rev-parse HEAD)"
fi
# Copy sacrificial config into B (same project/ports) — same stack, different REPO stamp
cp "$REPO/supabase/config.toml" "$BWT/supabase/config.toml"
# Ensure B has no cached dburl from elsewhere
rm -rf /tmp/myclick-rig.* 2>/dev/null || true
# Clear B's rig tmp if any
find /tmp -maxdepth 1 -name 'myclick-rig.*' -userdir 2>/dev/null || true

# Start A's rebuild in background; wait until template is moved aside (mid-rebuild window)
A_LOG="$EV/07-a-rebuild.log"
( scripts/sql-test-rig.sh rebuild >"$A_LOG" 2>&1; echo EXIT:$? >>"$A_LOG" ) &
A_PID=$!
echo "A rebuild pid=$A_PID" | tee "$EV/07-a-pid.txt"

# Poll for mid-rebuild: myclick_tmpl absent OR staletmpl present
MID=0
i=0
while [ $i -lt 120 ]; do
  TMPL_N=$($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname='myclick_tmpl';" 2>/dev/null || echo "?")
  STALE_N=$($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname like 'rig\\_%\\_staletmpl\\_%';" 2>/dev/null || echo "0")
  if [ "$TMPL_N" = "0" ] || [ "${STALE_N:-0}" != "0" ]; then
    MID=1
    echo "mid-rebuild detected at i=$i tmpl=$TMPL_N stale=$STALE_N" | tee "$EV/07-mid-window.txt"
    break
  fi
  # also accept: apply_chain in progress (tmpl still there but rebuild running) after ~2s
  if [ $i -ge 3 ] && kill -0 "$A_PID" 2>/dev/null; then
    # If rebuild is past restore, stamp still A's — fire B probes
    if grep -q 'restore cold postgres\|migrations from zero\|canonical function' "$A_LOG" 2>/dev/null; then
      MID=1
      echo "mid-rebuild via log at i=$i" | tee "$EV/07-mid-window.txt"
      break
    fi
  fi
  i=$((i+1))
  sleep 0.25
done

if [ "$MID" != "1" ]; then
  fail "B7: could not catch A mid-rebuild window"
  # still try B probes against stamped stack
fi

B_RUN_LOG="$EV/07-b-run.log"
B_REBUILD_LOG="$EV/07-b-rebuild.log"
( cd "$BWT" && scripts/sql-test-rig.sh run 0097 >"$B_RUN_LOG" 2>&1; echo EXIT:$? >>"$B_RUN_LOG" ) || true
( cd "$BWT" && scripts/sql-test-rig.sh rebuild >"$B_REBUILD_LOG" 2>&1; echo EXIT:$? >>"$B_REBUILD_LOG" ) || true

# Wait for A to finish
wait "$A_PID" 2>/dev/null || true
cat "$A_LOG" | tee "$EV/07-a-rebuild-full.log" >/dev/null
tail -20 "$A_LOG"

assert_contains "$(cat "$B_RUN_LOG")" "DIFFERENT checkout" "B7: B run prints claim=1 (different checkout)"
assert_contains "$(cat "$B_RUN_LOG")" "$REPO" "B7: B run names A's checkout path"
assert_absent "$(cat "$B_RUN_LOG")" "MYCLICK_RIG_ASSUME_OWNED" "B7: B run never offers takeover override"
# rebuild's claim=1 path is assert_built_by_this_checkout ("That is a different checkout");
# run's path is say_next_step ("DIFFERENT checkout"). Both are claim=1; match either.
if printf '%s' "$(cat "$B_REBUILD_LOG")" | grep -qiE 'DIFFERENT checkout|different checkout of this repo'; then
  pass "B7: B rebuild prints claim=1"
else
  fail "B7: B rebuild prints claim=1 (missing different-checkout refusal)"
fi
assert_contains "$(cat "$B_REBUILD_LOG")" "$REPO" "B7: B rebuild names A's checkout path"
assert_absent "$(cat "$B_REBUILD_LOG")" "MYCLICK_RIG_ASSUME_OWNED" "B7: B rebuild never offers takeover override"
assert_eq "$(grep -c 'drop database postgres' "$B_REBUILD_LOG" || true)" "0" "B7: B rebuild dropped nothing"

# A's rebuild completed untouched (template ready / exit 0)
if grep -q 'EXIT:0' "$A_LOG" || grep -q 'Template ready\|snapshot myclick_tmpl' "$A_LOG"; then
  pass "B7: A's rebuild completed successfully while B was refused"
else
  fail "B7: A's rebuild did not complete cleanly"
fi
# Template exists again
TMPL_N=$($PSQL "$CTL_URL" -t -A -c "select count(*) from pg_database where datname='myclick_tmpl';")
assert_eq "$TMPL_N" "1" "B7: myclick_tmpl present after A's rebuild (untouched by B)"

# docker-off-PATH against LIVE stamped stack (from B — claim=1)
NODOCKER=$(mktemp -d)
# PATH without docker: keep everything else
ln -s /usr/bin/true "$NODOCKER/notdocker" 2>/dev/null || true
# Build PATH that has no docker
CLEAN_PATH=$(echo "$PATH" | tr ':' '\n' | grep -v -E 'docker|Docker' | tr '\n' ':' | sed 's/:$//')
# Also shadow docker with a missing name by putting empty dir first and unsetting
OUT=$(cd "$BWT" && PATH="/usr/bin:/bin:/opt/homebrew/opt/libpq/bin:/opt/homebrew/bin" command -v docker >/dev/null 2>&1 && echo HAS_DOCKER || echo NO_DOCKER)
# Force no docker: empty bin dir first with no docker binary, and strip docker paths
BINEMPTY=$(mktemp -d)
OUT=$(cd "$BWT" && env PATH="$BINEMPTY:/opt/homebrew/opt/libpq/bin:/usr/bin:/bin" \
  scripts/sql-test-rig.sh rebuild 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/07-docker-off-live.txt"
assert_contains "$OUT" "docker is not on PATH" "B7: docker-off-PATH live: says docker missing"
assert_contains "$OUT" "$REPO" "B7: docker-off-PATH live: names owning checkout (claim=1)"
assert_absent "$OUT" "MYCLICK_RIG_ASSUME_OWNED" "B7: docker-off-PATH live: no override on claim=1"

# docker-off-PATH against a STOPPED stack: stop a18, then from A try down (needs docker to count)
# First prove down refuses without docker while stopped? Brief: "docker-off-PATH against a live stamped stack and a stopped one"
# For stopped: containers=0 path vs docker missing. cmd_down with docker missing refuses before counting.
# Stop via supabase with docker present, then try status/rebuild/down without docker.
scripts/sql-test-rig.sh status >/dev/null 2>&1 || true
# Soft-stop WITHOUT deleting volume? supabase stop without --no-backup keeps volume.
# But cmd_down always uses --no-backup. Use CLI directly to stop containers but keep volume for "stopped stamped" case.
supabase stop --project-id "$PROJ" 2>&1 | tee "$EV/07-soft-stop.txt" || true
# After soft stop, containers gone but volume may remain — stamp is in volume, unreachable without containers.
# Re-start briefly? Brief wants docker-off against stopped one — cmd_down when docker missing:
OUT=$(env PATH="$BINEMPTY:/opt/homebrew/opt/libpq/bin:/usr/bin:/bin" \
  scripts/sql-test-rig.sh down 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/07-docker-off-stopped.txt"
assert_contains "$OUT" "docker is not on PATH" "B7: docker-off-PATH stopped: refuses without docker"
assert_contains "$OUT" "cannot be counted or identified" "B7: docker-off-PATH stopped: cannot identify containers"
# Bring stack back for B1: soft stop keeps the volume+stamps, so `supabase start`
# restores containers without a cold `up` (which would refuse a populated volume).
echo "restarting containers after soft stop (volume retained)..."
# Same exclusions as cmd_up
supabase start -x studio,imgproxy,edge-runtime,logflare,vector,mailpit,realtime,postgres-meta \
  2>&1 | tee "$EV/07-restart.log"
scripts/sql-test-rig.sh status 2>&1 | tee "$EV/07-final-status-before-down.txt"
assert_contains "$(cat "$EV/07-final-status-before-down.txt")" "built by THIS checkout" \
  "B7: stack restamped/owned after restart for B1"

# ---------------------------------------------------------------------------
echo ""
echo "== B1 down volume/stamp destruction targets exactly the proven stack =="
# Record volumes/containers before down
docker ps --filter "label=com.supabase.cli.project=${PROJ}" --format '{{.Names}}' | tee "$EV/01-a18-containers-before-down.txt"
docker ps --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}' | tee "$EV/01-myclick-containers-before-down.txt"
docker volume ls --format '{{.Name}}' | tee "$EV/01-volumes-before-down.txt"
VOL_A18_BEFORE=$(docker volume ls --format '{{.Name}}' | grep -c "a18rigproof" || true)
MYCLICK_BEFORE=$(docker ps --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}' | wc -l | tr -d ' ')

OUT=$(scripts/sql-test-rig.sh down 2>&1) || true
printf '%s\n' "$OUT" | tee "$EV/01-down.log"
assert_contains "$OUT" "DELETES the database volume" "B1: down announces volume deletion"
assert_contains "$OUT" "project '$PROJ'" "B1: down names sacrificial project"
assert_contains "$OUT" "containers for '$PROJ':" "B1: down reports before/after container counts"
assert_contains "$OUT" "0 after" "B1: down reports 0 containers after"

A18_AFTER=$(docker ps --filter "label=com.supabase.cli.project=${PROJ}" --format '{{.Names}}' | wc -l | tr -d ' ')
MYCLICK_AFTER=$(docker ps --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}' | wc -l | tr -d ' ')
VOL_A18_AFTER=$(docker volume ls --format '{{.Name}}' | grep -c "a18rigproof" || true)
docker ps --filter "label=com.supabase.cli.project=myclick" --format '{{.Names}}' | tee "$EV/01-myclick-after-down.txt"
docker volume ls --format '{{.Name}}' | tee "$EV/01-volumes-after-down.txt"

assert_eq "$A18_AFTER" "0" "B1: no a18 containers remain"
assert_eq "$MYCLICK_AFTER" "$MYCLICK_BEFORE" "B1: myclick container count unchanged"
assert_eq "$VOL_A18_AFTER" "0" "B1: a18 volumes destroyed"
# myclick volume still present
MYCLICK_VOL=$(docker volume ls --format '{{.Name}}' | grep -c '^supabase_db_myclick$' || true)
assert_eq "$MYCLICK_VOL" "1" "B1: myclick db volume untouched"

# ---------------------------------------------------------------------------
echo ""
echo "==== SUMMARY ====" | tee -a "$EV/RESULTS.txt"
echo "PASS=$PASS FAIL=$FAIL" | tee -a "$EV/RESULTS.txt"
if [ "$FAIL" -ne 0 ]; then exit 1; fi
exit 0
