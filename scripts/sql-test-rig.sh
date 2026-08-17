#!/usr/bin/env bash
#
# sql-test-rig.sh — build the SQL chain ONCE, then run tests and mutation proofs in seconds.
#
# WHY THIS EXISTS
#
# .github/workflows/supabase-sql-tests.yml builds a database from zero — every migration in
# filename order, then the full ADR-0050 canonical function set on top — and then runs
# supabase/tests/. Building that chain costs 16-35s of SQL on a warm stack and 49-72s from a cold
# `supabase start`. Running the whole suite against it costs a few seconds.
#
# That ratio is the problem. An agent proving a test can actually FAIL has to break something,
# run, restore, run — and if each of those four steps rebuilds the chain, a proof that should
# take a second takes minutes, and a session with dozens of proofs burns hours.
#
# This script builds the chain once into a Postgres TEMPLATE database and then hands every test
# its OWN database, created from that template. CREATE DATABASE ... TEMPLATE is a file copy,
# measured at 0.22-0.50s for this schema on an idle-ish box. Measured end to end, WALL CLOCK, on
# an 8-core M-series Mac with a dozen other agents' stacks alive (load average 10-20):
#
#     one test, chain already built .................... 0.9-1.4s
#     one mutation proof (break, run, restore, run) ..... 1.35-1.38s
#     full suite, every test isolated ................... 12.7s, or 4.6s at -j4 and -j8
#     rebuild (no stack restart) ........................ 22s idle-ish, 46s loaded
#     up, from cold ..................................... 49-72s
#
# Those are wall clock, and so is every figure in scripts/README-sql-test-rig.md. An earlier
# version of this header quoted the rig's OWN internal total, which started counting after URL
# resolution and the ownership probe and so read about a third of the real cost — while comparing
# it against a wall-clock baseline. `cmd_run` now starts its clock on entry, so the number it
# prints and the number you would time are the same number.
#
# HONEST ABOUT THE BASELINE
#
# The comparison that sells this is "a second or two against a full rebuild from zero", and that
# is true — but a full rebuild is the most expensive baseline available, and for the commonest
# case it is not the one you would otherwise have reached for. For a CANONICAL-FUNCTION edit you
# never had to rebuild anything: applying the broken file and then the pristine one straight onto
# an already-built shared database is a correct proof, measured at 0.58-0.91s here. So the rig is
# the SLOWER of the two on that case — between about 1.5x and, on a reviewer's run of the same
# machine under different load, about 10x. The ratio moves with load; what does not move is the
# direction. Do not quote a single multiplier for it; both numbers are above.
#
# What the rig buys over the in-place trick is that nothing is left dirty when a restore is
# skipped or the process is killed, that proofs can run in parallel, and that a MIGRATION edit —
# where the in-place trick does not work at all — costs `rebuild` rather than a full cold boot.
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
# in supabase/tests/ happens to wrap itself in begin/rollback — audited 2026-08-12, when the
# suite had 45 files: every one of them clean, no COMMIT anywhere, no statement outside the
# envelope. Nothing enforces that. A test
# that forgets the envelope, or a future test that needs to commit, silently starts feeding
# state to whatever runs next. Template-per-test removes the hazard rather than relying on it.
#
# ---------------------------------------------------------------------------------------------
# THIS SCRIPT DROPS DATABASES. IT WILL ONLY DO THAT TO A STACK IT CAN PROVE IS THIS CHECKOUT'S.
#
# One machine here routinely runs a dozen Supabase stacks at once, and `postgres` on
# 127.0.0.1:54322 is somebody's long-running stack, not a safe default. So:
#
#   - The connection is never guessed. If `supabase status` yields nothing and no live cached
#     URL exists and DB_URL is unset, the rig REFUSES and says how to fix it. There is no
#     fallback port.
#   - Ownership is proven in TWO steps, because the obvious one is not sufficient:
#       1. The container publishing the resolved port must carry the label
#          com.supabase.cli.project=<project_id from THIS checkout's supabase/config.toml>.
#       2. That is necessary and NOT enough, and it is worth being blunt about why. `project_id`
#          is committed to git, so EVERY checkout of this repo is the same project to the CLI and
#          they all resolve to the same stack. Step 1 therefore proves "this is the myclick
#          stack", not "this is MY stack" — and a second worktree of this repo is precisely the
#          thing most likely to destroy your work. So `up` STAMPS the stack with the path of the
#          checkout that built it, and every destructive command reads that stamp back and refuses
#          a stack some other checkout built. Two stamps, answering two different questions:
#          `myclick_base` carries "whose SNAPSHOTS are these" (what `up` needs before overwriting
#          them) and `template1` carries "whose STACK is this". They were one stamp, on the
#          snapshot, and that was a dead end on a live stack: lose the snapshot and nothing could
#          prove ownership, so `rebuild`, `up` AND `down` all refused and the only way out was the
#          override that switches the guard off. `template1` is never dropped and never closed.
#     MYCLICK_RIG_ASSUME_OWNED=1 asserts both of those yourself; it announces itself every time.
#   - The proof comes BEFORE the write, including the repairing ones. This is easy to get wrong
#     and it was wrong: heal_stack ran ahead of the ownership check in `rebuild` and `down`, so a
#     command that was about to refuse had already issued `create database postgres` to the stack
#     it was refusing — on a sibling mid-swap, that takes the exact name its staged replacement is
#     waiting for. The healer now asks the same ownership question and declines rather than
#     writing, and it refuses to take the `postgres` name whenever ANY checkout's replacement is
#     staged and waiting. The same rule covers the claim itself: `up` proves the database cold
#     BEFORE it stamps the stack, so a refused `up` leaves no stamp behind — stamping first meant
#     the refusal's own "down && up" advice passed `down`'s ownership check on a stack this rig
#     never built.
#     Known and accepted: heal_stack may still write (re-open the connection door, recreate
#     `postgres`) on an UNCLAIMED stack — no stamp anywhere — because a fresh `up` starts from
#     exactly that unstamped state.
#   - Nothing is destroyed until its replacement EXISTS — not until a check says it should exist.
#     `rebuild` creates the replacement `postgres` from the base snapshot first, under a rig_
#     name, proves it is cold, and only then drops `postgres` and renames the replacement into
#     place. Snapshots work the same way: the new copy is made before the old one is dropped.
#     Signals are blocked across the swap, and if the process is killed anyway the staged
#     database is still on disk, so the next command finds it and finishes the swap. The stale
#     TEMPLATE is the same: `rebuild` renames it aside under a rig_ name so a concurrent run
#     cannot clone a stale one, and drops it only after the new template has passed its canary
#     and taken the live name. A candidate the canary rejects never takes the live name at all —
#     it is dropped, and `rebuild` puts the set-aside template back, so `run` can never clone a
#     template the rig itself judged wrong. There is no exception to this rule left in the file.
#   - `down` deletes a data volume, which is the most destructive thing here, so it is held to
#     the same proof as everything else rather than trusting config.toml alone.
#   - A refusal names a command that will actually work. Every dead end used to say "run up", and
#     `up` refuses on any stack whose `postgres` already carries the chain — so the commonest way
#     to get stuck had no exit named anywhere. The advice is now derived from what is on the stack.
#   - An interrupted `run` exits non-zero. Bash hands a trap the status of the last completed
#     command, which after cmd_run's AND-OR list is an assignment — status 0 — so Ctrl-C used to
#     print a clean exit 0 for a suite that had run five files of sixty, and a green
#     --expect-fail for a mutation proof nobody finished. Signals now exit 128+signo.
#   - A template answers for its CONTENT, not just its existence. `up` and `rebuild` stamp it
#     with a fingerprint of the chain that built it — the ordered migration files and their
#     contents, the four deviations, and the canonical apply-order — and `run` recomputes that
#     fingerprint from the working tree and refuses a mismatch, naming `rebuild`. That fails
#     loud whenever the MIGRATIONS or the canonical file SET differ: a template predating a
#     migration edit, or built by a branch whose chain differs. Canonical function BODIES are
#     deliberately outside the fingerprint (rationale at chain_fingerprint), so a branch switch
#     that changes only canonical bodies fingerprints IDENTICAL — a plain `run` would silently
#     test the other branch's bodies. That case needs an explicit `rebuild`, or `--with-changed`
#     to lay this tree's files over each clone.
#     Known and accepted: the fingerprint is CRC-32 (cksum) — accident-proof, not
#     adversary-proof, which matches this rig's threat model (mistakes, not attackers).
#   - `drop` only takes bare rig_ identifiers, and one carrying a DIFFERENT checkout's key only
#     with an explicit --force-foreign (or MYCLICK_RIG_ASSUME_OWNED=1) — another checkout's
#     staged replacement is its recovery artifact, not your rubbish. `drop --all` never crosses
#     the checkout boundary at all.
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
#   scripts/sql-test-rig.sh drop <rig_db>|--all  drop a throwaway clone (one named with another
#                                              checkout's key needs --force-foreign)
#   scripts/sql-test-rig.sh status
#   scripts/sql-test-rig.sh down               stop AND DELETE this checkout's stack volume
#                                              (`supabase stop --no-backup`). That destroys the
#                                              base snapshot too, so the next command is `up`,
#                                              not `rebuild`.
#
#   Every refusal ends by naming the command that will work from where you actually are. If you
#   are reading one of these and it says `rebuild`, do not substitute `up`.
#
#   run options:
#     -j N              run N tests in parallel (default 1)
#     --with FILE       apply FILE to each clone before the test. Repeatable.
#     --with-changed    apply every supabase/schema/functions/*.sql that git reports modified —
#                       unstaged, staged, or untracked. Each file applied once.
#     --expect-fail     invert the verdict: a test that FAILS passes. For mutation proofs.
#                       READ THIS BEFORE TRUSTING A GREEN --expect-fail. It proves "my edit made
#                       this test fail". It does NOT prove "this test guards the behaviour I
#                       edited" — deleting the function outright also turns the test red and also
#                       reports PASS. It is a floor, not a certificate. Two failures that are
#                       NEVER counted as the expected one, because they mean the mutation never
#                       reached the database: a clone that will not mint (CLONE-FAIL) and a
#                       --with file that will not apply (WITH-FAIL) both stay FAIL under
#                       --expect-fail. Step 4 of the proof — the plain `run` after restoring —
#                       is what closes the loop, so do not skip it.
#
#   `name` is a test file, a basename, or a basename PREFIX: `0097`, `0097_publish_stream_blob…`,
#   or supabase/tests/0097_….test.sql all select the same file.  No name means all of them.
#
#   environment:
#     DB_URL                     name the database yourself; skips discovery, still ownership-checked
#     MYCLICK_RIG_ASSUME_OWNED=1 assert the resolved stack is yours (skips BOTH the docker label
#                                check and the checkout stamp). For a stack docker cannot see, or
#                                to adopt one another checkout built. Announces itself every time.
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
# 22s idle-ish and 46s loaded, measured, with no stack restart. Forgetting is not a hazard:
# `run` checks the template's chain fingerprint against the working tree and refuses a stale one.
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
#     leave the stack unable to boot — every command, `down` included, therefore checks the stack
#     on the way in and repairs what it finds: a shut door is re-opened, and a `postgres` that is
#     missing entirely is restored from the staged replacement, or failing that from the base
#     snapshot. A wrecked stack is the one state from which the rig used to have no way back.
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

# Both ends of the park/unpark round trip are guarded. park_migrations records how many files it
# moved out of the tree, and apply_chain refuses to build a template unless it applied EXACTLY
# that many — the park directory can go short underneath a run when a second invocation from this
# checkout empties it. The floor below is a separate, cruder sanity check on both ends: the chain
# has never had fewer than this many migrations (it sits deliberately far under the real count,
# which grows), so a tree or park directory under the floor is not a smaller chain, it is a
# broken checkout.
RIG_MIN_MIGRATIONS=50

# Two checkouts of this repo share a project_id, so they share a stack, so they share a database
# namespace. Every throwaway database this checkout mints therefore carries the checkout's key in
# its name, and `drop --all` only ever names its own. Without this, one worktree's cleanup reaches
# into another worktree's live run and drops the clone a test is sitting in.
RIGPREFIX="rig_${RIGKEY}_"

# The stamp `up` writes onto the base snapshot, naming the checkout that built this stack. A
# single-quote in a checkout path would otherwise end the SQL string literal, so it is doubled.
# (Doubling via a variable, not `${x//\'/\'\'}` — inside double quotes bash keeps those
# backslashes and you get it\'\'s, which is not the same string and not valid SQL either.)
RIG_STAMP_PREFIX='myclick-rig checkout='
RIG_STAMP="${RIG_STAMP_PREFIX}${REPO}"
RIG_SQ="'"
RIG_STAMP_SQL="${RIG_STAMP//$RIG_SQ/$RIG_SQ$RIG_SQ}"

# The four deviations from a bare `supabase start` that CI applies around the chain (see
# supabase-sql-tests.yml for why each exists). Named ONCE so that apply_chain, cmd_up and the
# chain fingerprint can never drift apart: what is applied is exactly what is fingerprinted.
#
# A, B and C go BEFORE the chain. D goes AFTER the canonical apply, and that is not a style
# choice. Unlike C's orphan, private.dispatch_organisation_invitation_emails_from_cron() is
# defined by supabase/schema/functions/ — no migration creates it — so a stub written earlier is
# overwritten by the canonical body and the deviation silently does nothing. apply_chain owns
# that order; keep the two together.
RIG_DEV_A='create schema if not exists private;'
RIG_DEV_B='grant supabase_auth_admin to postgres;'
RIG_DEV_C='create or replace function private.dispatch_stream_notifications_from_cron() returns bigint language sql as $stub$ select 0::bigint $stub$;'
RIG_DEV_D='create or replace function private.dispatch_organisation_invitation_emails_from_cron() returns bigint language sql as $stub$ select 0::bigint $stub$;'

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
#
# $1, when present, is the SIGNAL that brought us here, and it decides the exit status. Inheriting
# $? is not good enough and the difference is not academic: bash defers a trap until the current
# AND-OR list finishes, and cmd_run's list ends in `rc=1` — an ASSIGNMENT, whose status is 0 — so a
# run interrupted after reporting five tests of sixty reached this handler with $? = 0 and exited
# 0. A test harness that prints success for a suite it did not finish is the single worst failure
# mode available to this file, and under --expect-fail it turned an abandoned mutation proof into a
# clean PASS. A signal is never a clean exit.
RIG_DOOR_SHUT=0
RIG_PARKED=0
RIG_PARKED_COUNT=""
RIG_CONFIG_SAVED=0
rig_cleanup() {
  local rc=$? sig="${1:-}"
  trap - EXIT INT TERM
  case "$sig" in
    INT)  rc=130 ;;      # 128 + SIGINT
    TERM) rc=143 ;;      # 128 + SIGTERM
  esac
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
# Three installations of ONE handler, not three handlers: the signal ones pass their own name so
# the exit status can say what happened. `trap rig_cleanup EXIT INT TERM` cannot, because a trap
# command is not told which signal fired it.
trap 'rig_cleanup' EXIT
trap 'rig_cleanup INT' INT
trap 'rig_cleanup TERM' TERM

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
    # The checkout stamp does not need docker, so consult it before offering the override: a
    # stamp naming ANOTHER checkout means the override advice would be an invitation to destroy
    # that checkout's work, and it is never printed for that case. stderr is silenced because
    # the stack may not answer at all here, and a psql connection error is not the message.
    # PGCONNECT_TIMEOUT bounds the probe's connection attempt: a stack wedged badly enough that
    # docker is gone may also sit on connect() forever, and a refusal that hangs before printing
    # is no refusal at all. An operator's own setting wins.
    local claim=0
    PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-5}" stack_claim 2>/dev/null || claim=$?
    if [ "$claim" = "1" ]; then
      case "$RIG_CLAIMED_BY" in
        "${RIG_STAMP_PREFIX}"*) say "Its checkout stamp names a DIFFERENT checkout: ${RIG_CLAIMED_BY#"$RIG_STAMP_PREFIX"}" ;;
        *)                      say "It is stamped, but not by this rig: '$RIG_CLAIMED_BY'" ;;
      esac
      say "Let that checkout finish, or give this checkout its own stack by setting a unique"
      say "project_id (and ports) in supabase/config.toml."
    else
      say "If you are certain it is this checkout's: MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh ..."
    fi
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

# --- and WHICH CHECKOUT's stack is it? -----------------------------------------------------
# assert_stack_is_ours proves the stack belongs to this PROJECT. That is not the same question.
# project_id is git-tracked, so every worktree of this repo is the same project and resolves to
# the same stack; the label check cannot tell them apart. `up` therefore stamps the base snapshot
# with the checkout that built it — a database comment, which costs nothing, survives everything
# short of dropping the snapshot, and keeps the base COLD (a marker table would not).
stamp_base_with_checkout() {
  q "$CTL_URL" "comment on database ${BASE} is '${RIG_STAMP_SQL}';"
}

read_base_stamp() {
  qt "$CTL_URL" "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='${BASE}';"
}

# The base stamp answers "whose SNAPSHOTS are these", which is the right question for `up`. It is
# the WRONG one for "whose STACK is this", and the difference is not academic — it was a dead end
# found on a live stack. Drop the base snapshot (a hand-run drop, or an `up` killed inside the
# snapshot swap) and the stack loses its only proof of ownership: `rebuild` refuses because there
# is no base, `up` refuses because `postgres` already carries the chain, and `down` — the one way
# out, and the command that names it — refuses too, because the stamp it reads went with the
# snapshot. The only exit left was MYCLICK_RIG_ASSUME_OWNED=1, which switches off the guard this
# whole design rests on.
#
# So the stack is stamped where it cannot be lost while the stack still exists: `template1`. It is
# never dropped, never closed, and CREATE DATABASE does not carry a comment across (pg_shdescription
# is keyed by OID, and a new database gets a new one), so it does not leak into clones. It dies
# with the volume, which is exactly right: `down` then `up` re-mints it.
# This replaces the comment initdb puts on template1 ("default template for new databases"), which
# is cosmetic, is read by nothing, and comes back with the next `supabase stop --no-backup` + `up`.
# That is a far smaller footprint than the alternative — a marker database sitting on the stack —
# and the rig already terminates connections and drops databases here.
stamp_stack_with_checkout() {
  q "$CTL_URL" "comment on database template1 is '${RIG_STAMP_SQL}';"
}

# Only a comment this rig wrote counts. template1 arrives from initdb already commented, and
# reading that as somebody's claim made EVERY destructive command refuse on a brand-new stack —
# found on a real stack, and invisible to the tests until the double was taught to carry it, which
# is the whole argument for checking a double against the real thing.
read_stack_stamp() {
  local c
  c="$(qt "$CTL_URL" "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='template1';")"
  case "$c" in "${RIG_STAMP_PREFIX}"*) printf '%s' "$c" ;; esac
}

# --- template freshness --------------------------------------------------------------------
# What the template CONTAINS is decided by exactly three inputs: the migration chain (files and
# their contents, in order), the four deviations, and the canonical apply-order. A template is
# only trustworthy for the tree it was built from, so `up` and `rebuild` stamp it with a digest
# of those inputs — the same comment mechanism as the ownership stamps — and cmd_run recomputes
# the digest from the working tree and REFUSES on a mismatch, naming `rebuild`. Canonical file
# CONTENT is deliberately not part of the digest: a canonical edit — uncommitted in the tree OR
# committed on a branch — is proven by applying the edited file to the clone (--with /
# --with-changed), and folding content in would force a rebuild on every canonical edit, the
# rig's headline case. The accepted cost: two branches whose canonical BODIES differ but whose
# migrations and canonical file SET match fingerprint identical, so after a branch switch a
# plain `run` tests the template's bodies, not this tree's — that switch needs an explicit
# `rebuild`, or `--with-changed`.
RIG_CHAIN_PREFIX='myclick-rig chain='
chain_fingerprint() {
  {
    printf 'deviation-a:%s\n' "$RIG_DEV_A"
    printf 'deviation-b:%s\n' "$RIG_DEV_B"
    printf 'deviation-c:%s\n' "$RIG_DEV_C"
    printf 'deviation-d:%s\n' "$RIG_DEV_D"
    local m
    for m in $(ls -1 supabase/migrations/*.sql 2>/dev/null | sort); do
      printf 'migration:%s:%s\n' "$(basename "$m")" "$(cksum < "$m" | tr -d ' ')"
    done
    python3 scripts/sql_functions.py apply-order | sed 's/^/canonical:/'
  } | cksum | cut -d' ' -f1
}

# Stamped onto the CANDIDATE, under its staging name, before promotion — a comment belongs to the
# database and travels with the rename, so there is no window in which a live template exists
# without its fingerprint.
stamp_template_chain() {
  q "$CTL_URL" "comment on database $1 is '${RIG_CHAIN_PREFIX}$(chain_fingerprint)';"
}

# Empty when the template carries no chain stamp at all (an older rig built it, or a hand-made
# database squats on the name) — which cmd_run treats exactly like a mismatch: refuse.
read_template_chain() {
  local c
  c="$(qt "$CTL_URL" "select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname='${TMPL}';")"
  case "$c" in "${RIG_CHAIN_PREFIX}"*) printf '%s' "${c#"$RIG_CHAIN_PREFIX"}" ;; esac
}

# `up` is the command that MINTS the stamps, so it cannot demand one. It only refuses when a stamp
# names some OTHER checkout — otherwise `up` from a second worktree would silently overwrite the
# first worktree's snapshots. Both stamps are consulted: the base one because these are the
# snapshots about to be overwritten, the stack one because a sibling may hold the stack without
# having finished a snapshot yet.
assert_up_may_overwrite_snapshots() {
  local stamp where
  if [ "${MYCLICK_RIG_ASSUME_OWNED:-0}" = "1" ]; then return 0; fi
  stamp="$(read_base_stamp)"; where="'${BASE}'"
  if [ -z "$stamp" ] || [ "$stamp" = "$RIG_STAMP" ]; then
    stamp="$(read_stack_stamp)"; where="this stack"
  fi
  [ -z "$stamp" ] && return 0
  [ "$stamp" = "$RIG_STAMP" ] && return 0
  say "Refusing to build on ${HOSTPORT}: another checkout's snapshots are already here."
  say "  this checkout : $REPO"
  case "$stamp" in
    "${RIG_STAMP_PREFIX}"*) say "  built by      : ${stamp#"$RIG_STAMP_PREFIX"}  (per ${where})" ;;
    *)                      say "  ${where} is stamped, but not by this rig: '$stamp'" ;;
  esac
  say ""
  say "'up' overwrites '${BASE}' and '${TMPL}'. Both checkouts resolve to this stack because"
  say "project_id is committed to git, so building here would destroy that checkout's template"
  say "underneath a run that may be in progress."
  say ""
  # This refusal only fires when a stamp names ANOTHER checkout, so the override incantation is
  # deliberately not offered here — same rule as every other claim=1 refusal in this file.
  say "Give this checkout its own stack by setting a unique project_id (and ports) in"
  say "supabase/config.toml, or let that checkout finish."
  exit 1
}

# The same question assert_built_by_this_checkout asks, answered WITHOUT exiting. The healer needs
# it: it must be able to look at a stack it does not own and decline to write to it, and `down` has
# to keep working against a stack too broken to repair.
#
#   0  this checkout's (or MYCLICK_RIG_ASSUME_OWNED=1)
#   1  another checkout's — RIG_CLAIMED_BY carries the raw stamp
#   2  nobody has claimed it: neither 'template1' nor the base snapshot carries a rig stamp
#
# Two stamps, read with "somebody else's" taking precedence over "mine": a stack is only this
# checkout's if NEITHER stamp names another one. Accepting either as proof of ownership is what
# keeps a stack built by the previous version of this script — which stamped only the base —
# usable after a pull, instead of refusing every destructive command until someone reaches for
# MYCLICK_RIG_ASSUME_OWNED=1.
RIG_CLAIMED_BY=""
stack_claim() {
  local base stack s
  RIG_CLAIMED_BY=""
  [ "${MYCLICK_RIG_ASSUME_OWNED:-0}" = "1" ] && return 0
  base="$(read_base_stamp)"
  stack="$(read_stack_stamp)"
  for s in "$base" "$stack"; do
    if [ -n "$s" ] && [ "$s" != "$RIG_STAMP" ]; then RIG_CLAIMED_BY="$s"; return 1; fi
  done
  [ "$base" = "$RIG_STAMP" ] && return 0
  [ "$stack" = "$RIG_STAMP" ] && return 0
  return 2
}

# Every refusal in this file used to end in "Run: up", and `up` refuses on any stack whose
# `postgres` already carries the chain — it asserts the database is COLD before applying anything.
# So four separate dead ends all pointed at the same closed door, and the commonest way to reach
# them (a rebuild interrupted after the template went) left no working exit named anywhere.
# Work out what will actually succeed from what is on the stack right now, and say THAT.
say_next_step() {
  local n_base tables claim=0
  n_base="$(qt "$CTL_URL" "select count(*) from pg_database where datname='${BASE}';" 2>/dev/null || echo 0)"
  tables="$(qt "$DB_URL" "select count(*) from pg_tables where schemaname='public';" 2>/dev/null || echo unknown)"
  stack_claim || claim=$?
  say ""
  # claim=1 first, unconditionally: the stamp names ANOTHER checkout, so every destructive next
  # step this function could name would land on that checkout's live work. This state is
  # reachable mid-flight — checkout B's `run` while A's rebuild has the template moved aside, or
  # B's `rebuild` on a stamped stack whose base was lost — and the advice here used to be the
  # override incantation, which turned "wait a minute" into `supabase stop --no-backup` against
  # A's rebuild. The override is NEVER printed for claim=1; only the same pair of exits
  # assert_built_by_this_checkout names: wait, or take a separate stack.
  if [ "$claim" = "1" ]; then
    case "$RIG_CLAIMED_BY" in
      "${RIG_STAMP_PREFIX}"*) say "This stack was built by a DIFFERENT checkout: ${RIG_CLAIMED_BY#"$RIG_STAMP_PREFIX"}" ;;
      *)                      say "This stack is stamped, but not by this rig: '$RIG_CLAIMED_BY'" ;;
    esac
    say "  this checkout : $REPO"
    say "What will work from here: let that checkout finish, or give this checkout its own stack"
    say "by setting a unique project_id (and ports) in supabase/config.toml. Destroying this one"
    say "would take out work that is not yours."
    return 0
  fi
  if [ "$n_base" = "1" ] && [ "$claim" = "0" ]; then
    say "What will work from here:  scripts/sql-test-rig.sh rebuild"
    say "  '${BASE}' is on this stack and this checkout built it, so 'rebuild' can restore"
    say "  'postgres' from it and replay the chain. Do NOT reach for 'up': it refuses on a stack"
    say "  that already carries the chain, and this one does."
    return 0
  fi
  if [ "$tables" != "0" ] && [ "$tables" != "unknown" ]; then
    say "What will work from here:  scripts/sql-test-rig.sh down && scripts/sql-test-rig.sh up"
    say "  'postgres' already carries $tables public tables and there is no snapshot this checkout"
    say "  can rebuild from, so 'up' on its own would refuse to build a template from state it did"
    say "  not apply. 'down' deletes the volume, which is what makes the next 'up' genuinely cold."
    if [ "$claim" != "0" ]; then
      # Only claim=2 reaches here — no stamp anywhere, plausibly the operator's own half-built
      # stack. That is the one claim state where offering the override is defensible.
      say "  This stack carries no checkout stamp, so 'down' will itself refuse until you take it"
      say "  over deliberately: MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh down"
    fi
    return 0
  fi
  say "What will work from here:  scripts/sql-test-rig.sh up"
}

# $1 is the verb for the message ("rebuild", "delete the volume of"). Called before anything
# destructive, and AFTER assert_stack_is_ours, so HOSTPORT is known.
assert_built_by_this_checkout() {
  local what="$1" claim=0
  stack_claim || claim=$?
  [ "$claim" = "0" ] && return 0
  say "Refusing to $what the stack on ${HOSTPORT}: this checkout did not build it."
  say "  this checkout : $REPO"
  if [ "$claim" = "2" ]; then
    say "  checkout stamp : absent, on both 'template1' and '${BASE}'"
    say ""
    say "'up' stamps this stack with the checkout that built it, and that stamp is the only thing"
    say "that can tell two worktrees of this repo apart — they share a project_id, so they share"
    say "this stack. With no stamp there is nothing to distinguish your work from someone else's,"
    say "and this command destroys data."
    say_next_step
    say ""
    say "If you are certain you should take this stack over:"
    say "  MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh ..."
  else
    # claim=1: the stamp NAMES the owner, so the override incantation is deliberately not
    # printed — an unstamped stack is plausibly your own half-built one, a stamped one is
    # provably somebody else's, and printing the takeover line here is how a mid-flight
    # sibling gets its stack stopped under it.
    case "$RIG_CLAIMED_BY" in
      "${RIG_STAMP_PREFIX}"*) say "  built by      : ${RIG_CLAIMED_BY#"$RIG_STAMP_PREFIX"}" ;;
      *)                      say "  this stack is stamped, but not by this rig: '$RIG_CLAIMED_BY'" ;;
    esac
    say ""
    say "That is a different checkout of this repo. It shares this stack because project_id is"
    say "committed to git. Destroying it would take out work that is not yours."
    say ""
    say "Give this checkout its own stack by setting a unique project_id (and ports) in"
    say "supabase/config.toml, or let that checkout finish."
  fi
  exit 1
}

now() { python3 -c 'import time;print(time.time())'; }
mark() { python3 -c "import sys;print('  %-44s %7.2fs' % (sys.argv[1], float(sys.argv[2])))" "$1" "$(python3 -c "print($(now)-$2)")"; }

q()  { "$PSQL" "$1" -v ON_ERROR_STOP=1 -q -c "$2"; }
qt() { "$PSQL" "$1" -t -A -c "$2"; }

# A snapshot killed between "shut the door" and "open it again" leaves datallowconn=false in the
# catalogue, which survives `supabase stop`/`start` and stops auth, storage and PostgREST passing
# their health checks — the CLI then tears the stack back down and there is nothing left to
# connect to and fix. A process killed a moment later, inside `rebuild`'s swap, leaves no
# `postgres` at all. Both are repaired here, on the way in, from template1, which is never closed.
#
# This never exits non-zero. It is a healer, not a gate: `down` has to be able to run against a
# stack too broken to repair, because destroying it is the remedy. Commands that actually need
# `postgres` fail on their own assertions immediately after, with the diagnosis already printed.
#
# But a healer still WRITES, and `postgres` is shared by every checkout that resolves to this
# stack. Repairing one that another checkout built is not a repair, it is interference — and it
# was reachable from three commands that go on to refuse, so the file's own headline promise was
# not true of `create database`. The door this would re-open may be one a sibling's snapshot is
# deliberately holding shut, and the `postgres` it would recreate is the exact name a sibling's
# interrupted rebuild is waiting to rename its staged copy into. So every write below asks first.
heal_may_write() {
  local what="$1" claim=0
  stack_claim || claim=$?
  case "$claim" in
    0|2) return 0 ;;     # ours, or nobody's — an unstamped stack is what a fresh `up` starts from
  esac
  say "Not repairing ${HOSTPORT} (${what}): its checkout stamp names a different checkout."
  case "$RIG_CLAIMED_BY" in
    "${RIG_STAMP_PREFIX}"*) say "  built by      : ${RIG_CLAIMED_BY#"$RIG_STAMP_PREFIX"}" ;;
    *)                      say "  stamp         : '$RIG_CLAIMED_BY'" ;;
  esac
  say "  this checkout : $REPO"
  say "Writing to 'postgres' here would reach into a database that checkout is using. Leaving it."
  return 1
}

# Postgres boolean ::text is 'true'/'false'; bare boolean in -t -A mode is 't'/'f'. The shim
# returns 't'/'f'. Emit a stable t|f|absent so a live stack and the fixture share one alphabet —
# an earlier version compared ::text to 'f' and silently never healed a real closed door (A18).
_pg_datallowconn_tf() {
  # $1 = database name
  printf "coalesce((select case when datallowconn then 't' else 'f' end from pg_database where datname='%s'), 'absent')" "$1"
}

heal_stack() {
  local a staged n foreign
  a="$(qt "$CTL_URL" "select $(_pg_datallowconn_tf postgres);" 2>/dev/null || echo unknown)"
  if [ "$a" = "unknown" ]; then
    # The state this healer exists to repair is the same state that makes the connection flaky:
    # while `postgres` is missing the postmaster itself intermittently answers "the database
    # system is not accepting connections". One retry, and then SAY it — falling through to
    # `return 0` read as "nothing to do here" and the next command died on a raw psql error
    # instead of the diagnosis the healer had just declined to make.
    sleep 1
    a="$(qt "$CTL_URL" "select $(_pg_datallowconn_tf postgres);" 2>/dev/null || echo unknown)"
  fi
  if [ "$a" = "unknown" ]; then
    say "Could not read the state of 'postgres' on ${HOSTPORT}: the stack did not answer, twice."
    say "Not repairing anything, because there is nothing to go on. If a command fails immediately"
    say "after this, that error is the real one."
    return 0
  fi
  if [ "$a" = "f" ]; then
    heal_may_write "re-open 'postgres' to connections" || return 0
    q "$CTL_URL" "alter database postgres with allow_connections true;"
    say "Repaired: 'postgres' on ${HOSTPORT} was closed to connections (a snapshot died mid-copy). Re-opened it."
    return 0
  fi
  [ "$a" = "absent" ] || return 0
  # `postgres` is gone. `rebuild` stages its replacement under a rig_ name BEFORE dropping the
  # old one precisely so that this is recoverable: if the staged database is sitting there, the
  # process died mid-swap and all that is left to do is finish it. No ownership question here —
  # the staged name carries THIS checkout's key, which is proof of ownership of that database
  # whatever the base snapshot says.
  staged="$(qt "$CTL_URL" "select datname from pg_database where starts_with(datname, '${RIGPREFIX}newpg_') order by datname limit 1;" 2>/dev/null || echo "")"
  if [ -n "$staged" ]; then
    q "$CTL_URL" "alter database ${staged} rename to postgres;"
    say "Repaired: 'postgres' on ${HOSTPORT} was missing and a staged replacement was waiting."
    say "          Renamed ${staged} into place — a 'rebuild' died between the drop and the swap."
    say "          The chain is NOT applied to it. Run: scripts/sql-test-rig.sh rebuild"
    return 0
  fi
  # Ours is not here, so anything staged belongs to somebody else, and it is waiting for exactly
  # the name we are about to take. Creating `postgres` here would make its rename fail and destroy
  # the one artifact that can finish its swap. This guard is deliberately independent of the
  # stamp: a sibling running an older copy of this script leaves a staged database and no stamp.
  foreign="$(qt "$CTL_URL" "select datname from pg_database where datname like 'rig\\_%\\_newpg\\_%' order by datname limit 1;" 2>/dev/null || echo "")"
  if [ -n "$foreign" ]; then
    say "'postgres' is missing on ${HOSTPORT}, and '${foreign}' is a replacement staged by a"
    say "DIFFERENT checkout, waiting to be renamed into 'postgres'. Taking that name here would"
    say "destroy the only thing that can finish its rebuild, so this rig is leaving it alone."
    say "Let that checkout's next command finish the swap."
    return 0
  fi
  n="$(qt "$CTL_URL" "select count(*) from pg_database where datname='${BASE}';" 2>/dev/null || echo 0)"
  if [ "$n" = "1" ]; then
    heal_may_write "recreate 'postgres' from '${BASE}'" || return 0
    q "$CTL_URL" "create database postgres template ${BASE} owner postgres;"
    say "Repaired: 'postgres' on ${HOSTPORT} was missing. Recreated it from the cold snapshot '${BASE}'."
    say "          The chain is NOT applied to it. Run: scripts/sql-test-rig.sh rebuild"
    return 0
  fi
  say "'postgres' does not exist on ${HOSTPORT}, and there is no '${BASE}' snapshot to restore it from."
  say "Nothing this rig can do repairs that — the stack has no primary database left."
  say "Start over: scripts/sql-test-rig.sh down && scripts/sql-test-rig.sh up"
  return 0
}

# --- snapshot ----------------------------------------------------------------------------
# Copy `postgres` into a staging name, having first shut the door on the stack's reconnecting
# clients. The staged copy is NOT the live snapshot yet — promote_snapshot renames it into place —
# so the existing snapshot survives until its replacement is on disk, and the template's canary
# gets to interrogate the candidate while a rejection still means "drop the candidate" rather
# than "the live template is one the rig judged wrong". Dropping first and copying second meant
# an interrupted snapshot left no template at all; it also held the stack's door shut for the
# whole copy instead of just the copy. The name comes back in RIG_SNAP_STAGED, not on stdout,
# for the same reason as stage_replacement_from_base: a captured `say` is a refusal nobody sees.
RIG_SNAP_STAGED=""
stage_snapshot_of_postgres() {
  local staged="${RIGPREFIX}snap_$$"
  RIG_SNAP_STAGED=""
  q "$CTL_URL" "drop database if exists ${staged};"
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  RIG_DOOR_SHUT=1          # rig_cleanup re-opens it on any exit, including Ctrl-C
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  q "$CTL_URL" "create database ${staged} template postgres owner postgres;"
  q "$CTL_URL" "alter database postgres with allow_connections true;"
  RIG_DOOR_SHUT=0
  RIG_SNAP_STAGED="$staged"
}

# Rename a staged copy over the target snapshot. By the time this runs the replacement already
# exists — and, when the target is the template, has passed its canary — so the old snapshot is
# only ever destroyed in favour of a proven replacement. This helper renames and drops; it never
# creates, so a drop-first rewrite cannot hide inside it.
promote_snapshot() {
  local staged="$1" target="$2"
  q "$CTL_URL" "alter database ${target} with is_template false;" 2>/dev/null || true
  q "$CTL_URL" "drop database if exists ${target};"
  q "$CTL_URL" "alter database ${staged} rename to ${target};"
  q "$CTL_URL" "alter database ${target} with is_template true;"
}

# The base snapshot has no canary — it is a copy of the freshly booted database, and there is
# nothing built yet to compare a clone against — so staging and promotion happen in one move.
snapshot_from_postgres() {
  stage_snapshot_of_postgres
  promote_snapshot "$RIG_SNAP_STAGED" "$1"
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
# of the CANDIDATE — $1, still under its staging name, because a candidate the canary rejects
# must never be reachable under the live template name — and check the things that would
# otherwise fail silently or, worse, pass for the wrong reason. Returns non-zero on failure; the
# CALLER decides what survives (`up` drops the candidate, `rebuild` also puts back the template
# it set aside), because what is safe to keep differs by caller.
verify_template() {
  local cand="$1" probe="${RIGPREFIX}canary_$$" bad=0 a b ta fa k sv cv nset=0 sacl cacl
  q "$CTL_URL" "create database ${probe} template ${cand} owner postgres;"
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
  [ "$bad" = "0" ] || return 1
  say "  canary: a clone matches the source (public-schema ACL, ${fa} functions, ${ta} public tables, ${nset} settings)"
  if [ "$sacl" != "$cacl" ]; then
    say "  canary: the DATABASE-level ACL is not copied by CREATE DATABASE and is not the same on a clone."
    say "          source=${sacl}  clone=${cacl}"
    say "          Inert for supabase/tests (nothing connects as those roles); named here so it is not a surprise."
  fi
}

# $1 names the command asking, because the way OUT of a non-cold database differs by caller and
# "Refusing to build a template" with no exit named is where people used to get stuck.
assert_cold() {
  local caller="$1" n
  n="$(qt "$DB_URL" "select count(*) from pg_tables where schemaname='public';")"
  if [ "$n" != "0" ]; then
    say "Expected an empty public schema before applying the chain, found $n tables."
    say "Refusing to build a template from state we did not apply."
    if [ "$RIG_PARKED" = "1" ]; then
      say "supabase/migrations/ is parked in $PARK right now and will be put back as this exits."
    fi
    if [ "$caller" = "up" ]; then
      say_next_step
    else
      say ""
      say "'rebuild' just restored 'postgres' from '${BASE}', so '${BASE}' is not the cold snapshot"
      say "it is supposed to be. Start over: scripts/sql-test-rig.sh down && scripts/sql-test-rig.sh up"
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
  if [ "$n" -lt "$RIG_MIN_MIGRATIONS" ]; then say "supabase/migrations/ has only $n files. Refusing to run."; exit 1; fi
  mv supabase/migrations/*.sql "$PARK"/
  RIG_PARKED_COUNT="$n"   # apply_chain holds the apply count to exactly this
  RIG_PARKED=1     # rig_cleanup puts them back on ANY exit from here on
}
unpark_migrations() { if compgen -G "$PARK/*.sql" > /dev/null; then mv "$PARK"/*.sql supabase/migrations/; fi; }

apply_chain() {
  # Deviations A and C, then the chain, then the ADR-0050 canonical set, then deviation D — the
  # same four things in the same order as supabase-sql-tests.yml, for the same reasons (see that
  # file's header). D is last because the canonical apply would otherwise overwrite its stub.
  q "$DB_URL" "$RIG_DEV_A"
  q "$DB_URL" "$RIG_DEV_C"
  local ts count f n
  ts=$(now); count=0
  for m in $(ls -1 "$PARK"/*.sql | sort); do
    if ! "$PSQL" "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$m" > "$RIGTMP/migration.log" 2>&1; then
      say "MIGRATION FAILED: $(basename "$m")"; cat "$RIGTMP/migration.log"; exit 1
    fi
    count=$((count + 1))
  done
  # park_migrations guards the count on the way OUT of the tree. These are the guards on the way
  # back IN, and they were missing: an empty $PARK made this loop apply nothing, return success,
  # and let `up` snapshot a database with no chain in it as "Template ready". The park directory
  # can go short underneath a run — a second invocation from this checkout empties it — and a
  # template built from a partial chain is worse than no template, because every result off it
  # looks green. The real guard is EQUALITY with what park_migrations moved; the floor is the
  # cruder backstop for the path where apply_chain is driven without park_migrations.
  if [ -n "$RIG_PARKED_COUNT" ] && [ "$count" -ne "$RIG_PARKED_COUNT" ]; then
    say "Applied $count migrations, but park_migrations moved $RIG_PARKED_COUNT out of this tree."
    say "Refusing to build a template from a partial chain — every test result off it would be a lie."
    say "If another invocation from this checkout is running, let it finish; otherwise check $PARK."
    exit 1
  fi
  if [ "$count" -lt "$RIG_MIN_MIGRATIONS" ]; then
    say "Applied only $count migrations from $PARK, and this chain has never had fewer than $RIG_MIN_MIGRATIONS."
    say "Refusing to build a template from a partial chain — every test result off it would be a lie."
    say "If another invocation from this checkout is running, let it finish; otherwise check $PARK."
    exit 1
  fi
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
  # Deviation D, and it has to be HERE — after the canonical loop above, which is the ONLY thing
  # that defines private.dispatch_organisation_invitation_emails_from_cron() and would replace an
  # earlier stub with the fail-loud body. That body raises without APP_NOTIFICATION_DISPATCH_SECRET
  # in Vault, and since #1168 every mint of an invitation kicks it, so nine test files that are
  # not about invitation email at all die on it.
  q "$DB_URL" "$RIG_DEV_D"
}

# --- commands ----------------------------------------------------------------------------

# How many containers the CLI has running for this checkout's project. Used to decide whether
# there is an existing stack to interrogate, and by `down` to report what it actually stopped.
docker_project_containers() {
  local proj
  proj="$(stack_project)"
  if [ -z "$proj" ] || ! command -v docker > /dev/null 2>&1; then echo 0; return 0; fi
  docker ps -q --filter "label=com.supabase.cli.project=${proj}" 2>/dev/null | wc -l | tr -d ' '
}

# Is there a stack here that can be ASKED anything? Containers alone are not enough: a half-started
# stack has containers and no answer, and `up` must be able to finish starting it. resolve_urls
# REFUSES when nothing resolves, which is right for every other command and wrong for the one whose
# job is to bring the stack up — it would have sent you back to `up`, from `up`.
stack_answers() {
  [ -n "${DB_URL:-}" ] && return 0
  [ -n "$(supabase status -o env 2>/dev/null | sed -n 's/^DB_URL="\(.*\)"$/\1/p')" ]
}

cmd_up() {
  local t0 ts; t0=$(now)
  # If this project already has a stack up, ask it who owns the snapshots BEFORE moving every
  # git-tracked migration out of the tree and editing config.toml. `up` from a non-owning
  # checkout used to park the tree, boot a stack and only then refuse; the cleanup handler put
  # everything back, but you paid a full boot to be told no, and the refusal came after the
  # riskiest thing `up` does to the working tree rather than before it.
  if [ "$(docker_project_containers)" != "0" ] && stack_answers; then
    resolve_urls
    assert_up_may_overwrite_snapshots
  fi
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
  heal_stack
  # `up` overwrites both snapshots, so it is destructive to whoever built them. An absent or
  # unstamped base is fine here — `up` is the command that creates and stamps it — but a base
  # another checkout built is not, and assert_cold would not catch that on its own.
  assert_up_may_overwrite_snapshots
  # The cold proof comes BEFORE the claim, and the order is load-bearing. Stamping first armed a
  # live hazard: `up` against a populated stack nobody had stamped wrote this checkout's name onto
  # template1, THEN refused as not-cold — and the refusal's "down && up" advice now passed `down`'s
  # ownership check, so following the advice ran `supabase stop --no-backup` on a stack this rig
  # never built. Refuse first: a refused `up` leaves no stamp behind for `down` to trust.
  assert_cold up
  # Claim the stack the moment it is proven cold, before building anything on it. This is the
  # stamp `down` reads, and it must land here rather than at the end: everything after this line
  # can fail, and a stack whose volume this checkout created but never claimed is one nobody can
  # `down`. A fresh volume is cold by definition, so on the fresh path the stamp still lands
  # before the first snapshot — a build that dies after this line remains stoppable.
  stamp_stack_with_checkout
  # Deviation B is a CLUSTER-level role grant, so it covers `postgres` and every clone at once.
  q "$SUPER_URL" "$RIG_DEV_B"
  promote_db_settings_cluster_wide
  ts=$(now); snapshot_from_postgres "$BASE"; stamp_base_with_checkout; mark "snapshot $BASE (cold)" "$ts"
  apply_chain
  # The candidate is canaried under its staging name and only takes the live name once it has
  # passed. A candidate the canary judged wrong must never be something `run` can clone.
  ts=$(now); stage_snapshot_of_postgres
  if ! verify_template "$RIG_SNAP_STAGED"; then
    q "$CTL_URL" "drop database if exists ${RIG_SNAP_STAGED};"
    say "The canary rejected the template candidate, so it was dropped rather than installed as"
    say "'${TMPL}'. Whatever the canary printed above is the fault to chase."
    exit 1
  fi
  stamp_template_chain "$RIG_SNAP_STAGED"
  promote_snapshot "$RIG_SNAP_STAGED" "$TMPL"
  mark "snapshot $TMPL (built, canary passed)" "$ts"
  mark "TOTAL" "$t0"
  say "Template ready. scripts/sql-test-rig.sh run"
}

# BUILD the replacement `postgres`, before anything is destroyed, and prove it is the cold
# database `rebuild` promises to restore. A count(*) on pg_database would only prove a catalogue
# row exists; creating the replacement and looking inside it proves the replacement.
#
# The database this mints is not a probe that gets thrown away — it IS the new `postgres`,
# waiting under a staging name. That is what makes the swap at the end a rename rather than a
# copy, and what leaves something recoverable on disk if the process is killed mid-swap.
#
# The name comes back in the global RIG_STAGED rather than on stdout, deliberately. Read through
# `staged="$(stage_replacement_from_base)"` every `say` in it would be captured into the variable
# instead of reaching the operator, and a refusal would abort in total silence.
assert_base_present() {
  local n
  n="$(qt "$CTL_URL" "select count(*) from pg_database where datname='${BASE}';")"
  [ "$n" = "1" ] && return 0
  say "There is no base snapshot '${BASE}' on ${HOSTPORT}."
  say "'rebuild' works by replacing 'postgres' with a fresh copy of that snapshot. Without the"
  say "snapshot there is nothing to replace it with, and dropping it would leave this stack with"
  say "no primary database."
  say "Refusing to touch 'postgres' with nothing to put in its place."
  say ""
  say "How a live stack loses its base snapshot: an 'up' killed inside the snapshot swap, or a"
  say "hand-run 'drop database ${BASE}'. (After a real 'down' you would not get this far — the"
  say "containers are gone and there is no stack to resolve.)"
  say_next_step
  exit 1
}

RIG_STAGED=""
stage_replacement_from_base() {
  local staged="${RIGPREFIX}newpg_$$" tables
  RIG_STAGED=""
  q "$CTL_URL" "drop database if exists ${staged};"
  if ! q "$CTL_URL" "create database ${staged} template ${BASE} owner postgres;"; then
    say "'${BASE}' exists but a database cannot be created from it, so it is not a usable replacement."
    say "Refusing to touch 'postgres'. Rebuild the stack from scratch: scripts/sql-test-rig.sh down && up"
    exit 1
  fi
  tables="$(qt "${OWNER_BASE}/${staged}" "select count(*) from pg_tables where schemaname='public';")"
  if [ "$tables" != "0" ]; then
    q "$CTL_URL" "drop database ${staged};"
    say "'${BASE}' is not a COLD snapshot — a database made from it already has $tables public tables."
    say "Restoring 'postgres' from it would not be a from-zero rebuild. Refusing."
    say "Rebuild the stack from scratch: scripts/sql-test-rig.sh down && up"
    exit 1
  fi
  RIG_STAGED="$staged"
}

cmd_rebuild() {
  resolve_urls
  # Order matters for the message, not just the safety. "There is no base snapshot" is the more
  # useful thing to hear when there is nothing here at all; the stamp check only has something
  # meaningful to say once a base exists to be stamped. BOTH come before heal_stack, which writes
  # to `postgres`: a command that is about to refuse must not have already touched the stack. Both
  # assertions read template1, which is never closed, so neither needs a healthy `postgres` first.
  assert_base_present
  assert_built_by_this_checkout "rebuild"
  heal_stack
  local t0 ts staged; t0=$(now)
  # Restore `postgres` from the cold base snapshot instead of restarting the stack. The SQL costs
  # about what it costs in CI; what `rebuild` saves is the ~30s Docker boot around it.
  stage_replacement_from_base
  staged="$RIG_STAGED"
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
  # The stale template has to stop BEING '${TMPL}' here: while a rebuild is in flight there is no
  # valid template, and a concurrent `run` must fail loudly rather than quietly clone the old one.
  # It must not be DESTROYED here, though — nothing in this file is, until its replacement exists,
  # and this one statement used to be the exception that made the header's promise false. A
  # rebuild interrupted after it left a stack with no template at all. So the old template is
  # renamed aside under this checkout's own rig_ prefix and dropped at the very END, once the
  # candidate has passed its canary and been promoted into place. Killed in between, the bytes
  # are still on disk as a rig_ clone, which `drop --all` bins.
  local stale=""
  if [ "$(qt "$CTL_URL" "select count(*) from pg_database where datname='${TMPL}';")" = "1" ]; then
    stale="${RIGPREFIX}staletmpl_$$"
    q "$CTL_URL" "alter database ${TMPL} with is_template false;"
    q "$CTL_URL" "drop database if exists ${stale};"
    q "$CTL_URL" "alter database ${TMPL} rename to ${stale};"
  fi
  q "$CTL_URL" "alter database postgres with allow_connections false;"
  RIG_DOOR_SHUT=1          # rig_cleanup re-opens it on any exit, including Ctrl-C
  qt "$CTL_URL" "select pg_terminate_backend(pid) from pg_stat_activity where datname='postgres' and pid <> pg_backend_pid();" > /dev/null
  # THE SWAP. The replacement is already on disk, built and proven cold by
  # stage_replacement_from_base, so this is a drop and a rename rather than a drop and a hope.
  # Ctrl-C used to land between these two statements and leave a stack with no `postgres` at all
  # — a state the rig itself could not repair — so INT and TERM are ignored across the pair. A
  # SIGKILL still cannot be caught, but it no longer destroys anything: `$staged` survives on
  # disk and heal_stack renames it into place on the next command.
  trap '' INT TERM
  q "$CTL_URL" "drop database postgres;"
  q "$CTL_URL" "alter database ${staged} rename to postgres;"
  trap 'rig_cleanup INT' INT
  trap 'rig_cleanup TERM' TERM
  RIG_DOOR_SHUT=0
  if [ -n "$saved_grants" ]; then q "$CTL_URL" "$saved_grants"; fi
  if [ -n "$saved_settings" ]; then q "$CTL_URL" "$saved_settings"; fi
  promote_db_settings_cluster_wide
  mark "restore cold postgres from $BASE" "$ts"
  assert_cold rebuild
  park_migrations
  apply_chain
  ts=$(now); stage_snapshot_of_postgres
  if ! verify_template "$RIG_SNAP_STAGED"; then
    # A candidate the canary judged wrong must never be something `run` can clone, so it is
    # dropped — and the template this rebuild set aside goes back under the live name. That
    # template is exactly the one the stack had before this command ran; the moment the chain
    # differs from it, `run`'s freshness check refuses it out loud.
    q "$CTL_URL" "drop database if exists ${RIG_SNAP_STAGED};"
    if [ -n "$stale" ]; then
      q "$CTL_URL" "alter database ${stale} rename to ${TMPL};"
      q "$CTL_URL" "alter database ${TMPL} with is_template true;"
      say "The canary rejected the rebuilt template. The candidate was dropped, and the template"
      say "this rebuild set aside was put back as '${TMPL}' — the same template the stack had"
      say "before this command ran. Whatever the canary printed above is the fault to chase."
    else
      say "The canary rejected the rebuilt template, and there was no previous template to put"
      say "back. The candidate was dropped; this stack has no '${TMPL}' until a rebuild passes."
      say "Whatever the canary printed above is the fault to chase."
    fi
    exit 1
  fi
  stamp_template_chain "$RIG_SNAP_STAGED"
  promote_snapshot "$RIG_SNAP_STAGED" "$TMPL"
  mark "snapshot $TMPL (built, canary passed)" "$ts"
  # The new template passed its canary BEFORE taking the live name. Only now is the one it
  # replaced destroyed.
  if [ -n "$stale" ]; then q "$CTL_URL" "drop database if exists ${stale};"; fi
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
  # Started HERE, not after resolution. It used to start after resolve_urls, the ownership
  # `docker ps` and the template probe, so the TOTAL this command printed was roughly a third of
  # the time the command actually took and the header quoted the smaller number against a
  # wall-clock baseline. Everything this command does is inside its own total now.
  local t0; t0=$(now)
  local jobs=1 expect_fail=0; local -a withs=() names=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -j) jobs="$2"; shift 2 ;;
      --with) withs+=("$2"); shift 2 ;;
      --with-changed)
        # Unstaged, staged AND untracked — a brand-new canonical function used to be skipped
        # from a proof that claims to cover every change. sort -u so a file that is both staged
        # and further modified is applied once, not twice. The pathspec is the DIRECTORY, so the
        # .sql filter has to be applied here: without it a README or a stray .bak dropped in that
        # directory would be handed to `psql -f` and the proof would die on it.
        while IFS= read -r f; do [ -n "$f" ] && withs+=("$f"); done \
          < <( { git diff --name-only -- supabase/schema/functions
                 git diff --cached --name-only -- supabase/schema/functions
                 git ls-files --others --exclude-standard -- supabase/schema/functions; } \
               | grep '\.sql$' | sort -u )
        shift ;;
      --expect-fail) expect_fail=1; shift ;;
      *) names+=("$1"); shift ;;
    esac
  done
  resolve_urls
  # One round trip answers two of the questions: is the template there, and did some earlier run
  # die with `postgres` shut. The chain fingerprint is a separate read further down, because it is
  # only worth asking about a template that is known to exist.
  local probe tmpl_n allowconn
  # Same t/f normalisation as heal_stack — see _pg_datallowconn_tf. A live closed door
  # returns 'false' from ::text; without the CASE the re-open below never fired (A18).
  probe="$(qt "$CTL_URL" "select (select count(*) from pg_database where datname='${TMPL}')::text || ' ' || $(_pg_datallowconn_tf postgres);")"
  tmpl_n="${probe%% *}"; allowconn="${probe##* }"
  if [ "$allowconn" = "f" ]; then
    # `run` has no stamp check — it is deliberately allowed against a sibling's stack, because it
    # only ever mints and drops clones under its own prefix. Re-opening the door is a different
    # matter: the door may be one that sibling's snapshot is holding shut on purpose.
    if heal_may_write "re-open 'postgres' to connections"; then
      q "$CTL_URL" "alter database postgres with allow_connections true;"
      say "Repaired: 'postgres' on ${HOSTPORT} was closed to connections (a snapshot died mid-copy). Re-opened it."
    fi
  fi
  if [ "$tmpl_n" != "1" ]; then
    say "No template '${TMPL}' on ${HOSTPORT}."
    say_next_step
    exit 1
  fi
  # A template is only as good as the chain it was built from. `run` has no ownership check — a
  # sibling's stack is fine, because clones stay under this checkout's prefix — but it does demand
  # that the template MATCH this working tree: same migration files and contents, same deviations,
  # same canonical apply-order. Anything else would hand out green verdicts about somebody else's
  # schema, silently.
  local want have
  want="$(chain_fingerprint)"
  have="$(read_template_chain)"
  if [ "$have" != "$want" ]; then
    say "The template '${TMPL}' on ${HOSTPORT} was not built from this working tree's chain."
    if [ -z "$have" ]; then
      say "  template  : carries no chain fingerprint (an older rig built it, or something else did)"
    else
      say "  template  : chain ${have}"
    fi
    say "  this tree : chain ${want}"
    say "A migration edit, a different branch, or another checkout's build sits between them, and"
    say "every verdict off this template would be about a chain that is not yours. Nothing was run."
    say "Rebuild it: scripts/sql-test-rig.sh rebuild"
    exit 1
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
  export PSQL CTL_URL OWNER_BASE TMPL expect_fail RIGPREFIX
  export RIG_LOGDIR="$RIGTMP/logs"
  export RIG_WITH="$(printf '%s\n' "${withs[@]+"${withs[@]}"}" | tr '\n' '|')"

  printf '%s\n' "${files[@]}" | xargs -P "$jobs" -I{} bash -c '
    t="$1"
    name="$(basename "$t" .test.sql)"
    db="${RIGPREFIX}$(printf "%s%s" "$name" "$$" | cksum | cut -d" " -f1)_$$"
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
  heal_stack
  local tag="${1:-scratch}"
  case "$tag" in *[!A-Za-z0-9_]* ) say "clone tag must be letters, digits or underscore: '$tag'. Refusing."; exit 1 ;; esac
  local db="${RIGPREFIX}${tag}_$$"
  q "$CTL_URL" "create database ${db} template ${TMPL} owner postgres;"
  say "${OWNER_BASE}/${db}"
}

cmd_drop() {
  resolve_urls
  heal_stack
  local force_foreign=0 all=0 d="" a
  for a in "$@"; do
    case "$a" in
      --all) all=1 ;;
      --force-foreign) force_foreign=1 ;;
      *) d="$a" ;;
    esac
  done
  if [ "$all" = "1" ]; then
    # Scoped to THIS checkout's clones. It used to match every rig_ database on the stack, and a
    # sibling worktree's clones are rig_ databases too — one checkout's tidy-up would drop the
    # database another checkout's test was running inside. Postgres refuses to drop a database
    # with a live session, so it surfaced as a loud failure rather than a wrong verdict, but the
    # per-checkout key the rest of the file already uses belongs here too.
    local n_foreign
    while IFS= read -r d; do [ -n "$d" ] && q "$CTL_URL" "drop database ${d};" && say "dropped $d"; done \
      < <(qt "$CTL_URL" "select datname from pg_database where starts_with(datname, '${RIGPREFIX}');")
    n_foreign="$(qt "$CTL_URL" "select count(*) from pg_database where starts_with(datname,'rig_') and not starts_with(datname,'${RIGPREFIX}');")"
    if [ "${n_foreign:-0}" != "0" ]; then
      say "$n_foreign other rig_ clone(s) on this stack belong to a different checkout. Left alone."
      say "Name one explicitly if you really mean it: scripts/sql-test-rig.sh drop <name> --force-foreign"
    fi
  else
    if [ -z "$d" ]; then say "drop needs a database name, or --all."; exit 1; fi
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
    # A rig_ name carrying a DIFFERENT checkout's key is not this checkout's rubbish. It may be
    # another worktree's live clone — or its recovery artifact: a staged replacement
    # (rig_*_newpg_*) or a set-aside template (rig_*_staletmpl_*) is the one thing that can
    # finish that checkout's interrupted swap, and a bare `drop` here used to accept it.
    case "$d" in
      "${RIGPREFIX}"*) ;;
      *)
        if [ "$force_foreign" != "1" ] && [ "${MYCLICK_RIG_ASSUME_OWNED:-0}" != "1" ]; then
          say "'$d' is a rig_ database, but not this checkout's — its name carries a different"
          say "checkout key (this checkout's are named ${RIGPREFIX}*)."
          say "It may be another worktree's live clone, or the staged artifact its interrupted"
          say "swap needs to recover. Refusing on a bare name."
          say "If you really mean it: scripts/sql-test-rig.sh drop $d --force-foreign"
          exit 1
        fi
        say "Dropping another checkout's rig_ database because you told this rig to: $d" ;;
    esac
    q "$CTL_URL" "drop database ${d};"
    say "dropped $d"
  fi
}

cmd_status() {
  resolve_urls
  heal_stack
  say "checkout $REPO -> project $(stack_project) -> ${HOSTPORT}${RIG_STACK_CONTAINER:+ (container $RIG_STACK_CONTAINER)}"
  local claim=0
  stack_claim || claim=$?
  case "$claim" in
    0) say "This stack was built by THIS checkout." ;;
    2) say "This stack carries no checkout stamp, so destructive commands will refuse."
       say_next_step
       say ""
       say "Or take it over deliberately: MYCLICK_RIG_ASSUME_OWNED=1 scripts/sql-test-rig.sh ..." ;;
    *) case "$RIG_CLAIMED_BY" in
         "${RIG_STAMP_PREFIX}"*) say "This stack was built by a DIFFERENT checkout: ${RIG_CLAIMED_BY#"$RIG_STAMP_PREFIX"}" ;;
         *)                      say "This stack carries an unrecognised stamp: '$RIG_CLAIMED_BY'" ;;
       esac ;;
  esac
  "$PSQL" "$CTL_URL" -c "select datname, datistemplate, pg_size_pretty(pg_database_size(datname)) as size from pg_database where datname in ('postgres','${BASE}','${TMPL}') or datname like 'rig\\_%' order by datname;"
}

# `down` deletes a data volume. It used to be the one destructive command that proved nothing at
# all: it read project_id out of config.toml and handed it to the CLI, so a fresh clone of this
# repo — which carries the committed project_id and therefore resolves to whatever stack booted
# first — would stop and DELETE that stack, and setting DB_URL could not steer it away. It now
# goes through the same two proofs as everything else before it destroys anything.
cmd_down() {
  local proj before after
  proj="$(stack_project)"
  if [ -z "$proj" ]; then say "supabase/config.toml has no project_id; there is no stack to stop."; exit 1; fi
  if ! command -v docker > /dev/null 2>&1; then
    say "docker is not on PATH, so the containers for '$proj' cannot be counted or identified."
    say "Refusing to delete a data volume this rig cannot see."
    exit 1
  fi
  before="$(docker_project_containers)"
  if [ "$before" = "0" ]; then
    rm -f "$RIGTMP/dburl"
    say "Nothing is running for project '$proj'. Nothing to stop."
    exit 0
  fi
  # resolve_urls proves the port carries this project's label; the stamp proves the stack is this
  # checkout's rather than a sibling worktree's. There is deliberately NO heal_stack here: this
  # command is about to delete the volume, so repairing the database first buys nothing and used
  # to mean `down` wrote to a stack it then refused to touch. Neither proof needs a healthy
  # `postgres` — both read template1 — so a stack left mid-snapshot is still identified and stopped.
  resolve_urls
  assert_built_by_this_checkout "delete the volume of"
  say "Stopping this checkout's stack: project '$proj' on ${HOSTPORT}${RIG_STACK_CONTAINER:+ (container $RIG_STACK_CONTAINER)}."
  say "'supabase stop --no-backup' DELETES the database volume, so the '$BASE' and '$TMPL'"
  say "snapshots go with it. 'rebuild' needs '$BASE' — after this the next command is 'up'."
  # --project-id names the target explicitly instead of letting the CLI re-derive it from the
  # working directory, so what is stopped is what was just proven.
  supabase stop --project-id "$proj" --no-backup
  after="$(docker_project_containers)"
  rm -f "$RIGTMP/dburl"
  say "containers for '$proj': $before before, $after after."
  if [ "$after" != "0" ]; then
    say "Still running. 'supabase stop' reported success but this project did not stop — check"
    say "that supabase/config.toml's project_id is the stack you meant."
    exit 1
  fi
}

# The dispatch is guarded so that READING this file never runs a command: its own tests parse it to
# assert structural properties ("the drop comes after the build", "no helper installs an EXIT
# handler"), and one of them sources it to drive apply_chain directly. That is not a claim that
# sourcing is free of side effects — it is not. Sourcing sets this file's shell options in the
# calling shell, installs rig_cleanup on the caller's EXIT, creates the scratch directory, and can
# exit the caller outright if a snapshot name fails validation. Source it from a subshell.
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
