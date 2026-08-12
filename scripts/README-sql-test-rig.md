# Running SQL tests and mutation proofs fast

## Table of contents

1. [The one thing to know](#the-one-thing-to-know)
2. [Setup, once per machine](#setup-once-per-machine)
3. [The loop](#the-loop)
4. [Proving a test can fail](#proving-a-test-can-fail)
5. [After editing a migration](#after-editing-a-migration)
6. [Stopping it](#stopping-it)
7. [What it refuses to do](#what-it-refuses-to-do)
8. [Measured](#measured)
9. [Why it is built this way](#why-it-is-built-this-way)
10. [What this does not cover](#what-this-does-not-cover)
11. [The rig's own tests](#the-rigs-own-tests)

---

## The one thing to know

**Do not rebuild the database to run one test.** Build it once into a Postgres template, then give
every test its own copy. A copy costs about a tenth of a second.

```
scripts/sql-test-rig.sh up            # once: stack + chain from zero + template   (~50s)
scripts/sql-test-rig.sh run 0097      # one test, its own fresh database           (~0.7s)
scripts/sql-test-rig.sh run           # all 45, each isolated                      (~9s)
scripts/sql-test-rig.sh run -j 4      # same, in parallel                          (~4s)
```

`.github/workflows/supabase-sql-tests.yml` builds the identical template the identical way. This
script is the local sibling, not a second opinion.

## Setup, once per machine

Needs Docker running, the Supabase CLI, and `psql`. `psql` is keg-only on Homebrew — the script
finds it at `/opt/homebrew/opt/libpq/bin/psql` without needing it linked. If you have neither,
`brew install libpq`.

```
scripts/sql-test-rig.sh up
```

That parks `supabase/migrations/`, starts the stack empty, applies the three documented deviations,
replays all 112 migrations in filename order, applies the 187-file canonical function set on top
(ADR-0050), and snapshots the result into the template `myclick_tmpl`. It also keeps a second
snapshot, `myclick_base`, of the freshly booted database — that is what makes `rebuild` fast.

The last thing `up` does is mint a throwaway clone and check it against the source: that `postgres`
can still CREATE in `public`, that the table and function counts match, and that every custom
setting (`app.settings.jwt_secret` and friends) reads back the same value on the clone as on the
source. If any of those stops matching you are told immediately rather than after a day of results
from the wrong database.

One thing is deliberately reported rather than asserted. `CREATE DATABASE ... TEMPLATE` does not
copy the DATABASE-level ACL, and unlike the settings it cannot be promoted to cluster scope, so a
clone's `datacl` is the Postgres default rather than the source's. Nothing in `supabase/tests/`
connects as the roles that ACL names, so it is inert — the canary prints it so it is never a
surprise, and does not pretend a clone is identical in that one respect.

## The loop

```
scripts/sql-test-rig.sh run                    # everything
scripts/sql-test-rig.sh run 0097 0111          # by prefix
scripts/sql-test-rig.sh run -j 8               # parallel
scripts/sql-test-rig.sh clone poke             # a scratch database to poke at; prints its URL
scripts/sql-test-rig.sh drop --all             # bin every scratch database
scripts/sql-test-rig.sh status
```

Names are a prefix of the file's basename: `0097`, `0097_publish_stream_blob_streaming_enabled_gate`,
or the full path all select the same file. It is a prefix, not a pattern — `00.7` matches nothing
and is refused rather than quietly running two unrelated files. Naming the same file twice runs it
once.

## Proving a test can fail

This is the expensive thing done cheaply, and the reason the rig exists.

A **canonical function** edit never touches the template. `--with` applies your edited file to the
throwaway clone, so there is nothing to undo in the database afterwards:

```
$EDITOR supabase/schema/functions/publish_stream_blob.sql        # break the gate
scripts/sql-test-rig.sh run --with-changed --expect-fail 0097    # must report PASS
git checkout supabase/schema/functions/publish_stream_blob.sql
scripts/sql-test-rig.sh run 0097                                 # must report PASS
```

`--expect-fail` inverts the verdict, so the proof reads the way you mean it: PASS means the test
noticed. A test that still passes with the guard removed reports
`FAIL (still passes — the mutation did not bite)`, which is the finding you were looking for.

**What a green `--expect-fail` does and does not prove.** It proves your edit made the test fail.
It does not prove the test guards the thing you edited — deleting the function outright also turns
the test red and also reports PASS. It is a floor, not a certificate, and step 4 above is what
closes the loop, so do not skip it. Two failures are never counted as the expected one, because in
both the mutation never reached the database: a clone that will not mint (`CLONE-FAIL`) and a
`--with` file that will not apply (`WITH-FAIL`) stay FAIL even under `--expect-fail`.

`--with-changed` picks up every changed `.sql` file under `supabase/schema/functions/` — unstaged,
staged and untracked, each applied once — so you rarely have to name it. A brand-new function file
counts; a `README` or a stray `.bak` in that directory does not.

## After editing a migration

A migration changes the chain, so the template is stale and has to be rebuilt. That does **not**
need a stack restart:

```
scripts/sql-test-rig.sh rebuild     # 15-30s, depending on how loaded the machine is
```

It restores `postgres` from the cold `myclick_base` snapshot, asserts it is empty, replays the whole
chain and the canonical set, and re-snapshots. Still a genuine from-zero build — it just skips the
30 seconds of Docker. (The SQL itself is most of the remaining time; what `rebuild` saves is the
boot around it, not the chain.)

Before it destroys anything, `rebuild` **builds** the replacement: it creates the new `postgres`
from `myclick_base` under a `rig_` name and checks it is cold, and only then drops `postgres` and
renames the replacement into place. That is a stronger promise than checking a snapshot exists —
the replacement is on disk before the old database is touched. `INT`/`TERM` are ignored across the
drop-and-rename pair, so a Ctrl-C cannot land between them; and if the process is killed anyway,
the staged database survives and the next command renames it into place rather than leaving a
stack with no primary database.

If there is no base snapshot — the state `down` leaves behind — it says so and stops, with
`postgres` untouched.

## Stopping it

```
scripts/sql-test-rig.sh down
```

`down` is `supabase stop --no-backup`, which **deletes the database volume**, and `myclick_base` and
`myclick_tmpl` go with it. `rebuild` needs `myclick_base`, so after `down` the next command is `up`,
not `rebuild`. `down` prints that, prints which project it is stopping, and counts the containers
before and after so it cannot report success for stopping nothing.

## What it refuses to do

This machine routinely runs a dozen Supabase stacks at once, one per agent worktree, and the CLI's
default port 54322 belongs to whichever stack booted first. The rig drops databases, so:

- **It never guesses a connection.** If `DB_URL` is unset, this checkout has no cached URL that
  still answers, and `supabase status` reports nothing, it refuses and tells you to run `up`. There
  is no fallback port.
- **It proves the stack is this PROJECT's.** Whatever URL it resolves, it checks that the container
  publishing that port carries `com.supabase.cli.project=<project_id>` from this checkout's
  `supabase/config.toml`. Answering on a port is not the same as being yours — ports get recycled.
- **And then it proves the stack is this CHECKOUT's, which is a different question.** `project_id`
  is committed to git, so every clone and every worktree of this repo is the same project to the
  CLI and they all resolve to the same stack. The label check alone would happily let a second
  worktree rebuild the first one's database. So `up` stamps `myclick_base` with the path of the
  checkout that built it, and `rebuild`, `up` and `down` all read that stamp back and refuse a
  stack somebody else built. `status` prints which checkout owns the stack it found.
  `MYCLICK_RIG_ASSUME_OWNED=1` overrides both checks and says so every time.
- **It builds the replacement before destroying anything** (see `rebuild`, above) — including for
  snapshots, where the new copy is made and renamed over the old one rather than the old one being
  dropped first.
- **`down` is held to the same proof as everything else.** It deletes a data volume, which is the
  most destructive thing in the file, and it used to prove nothing at all — it read `project_id`
  out of `config.toml` and handed it to the CLI, so a fresh clone of this repo would stop and
  delete whichever stack booted first, and setting `DB_URL` could not steer it away.
- **`drop` takes a bare `rig_` name or nothing**, and `drop --all` only bins clones minted by
  **this** checkout — a sibling worktree's clones are `rig_` databases too. It is not a general
  database-deleting tool, and `MYCLICK_TEMPLATE_DB` / `MYCLICK_BASE_DB` are validated the same way.
- **Everything it keeps outside the checkout is per-checkout** — parked migrations, the
  `config.toml` backup, the logs, the URL cache. Two worktrees running at once cannot swap each
  other's git-tracked files, and a park directory belonging to another checkout is refused rather
  than adopted.
- **Any exit puts the working tree back.** `supabase/migrations/` is moved aside while the stack
  boots empty; one handler restores it (and `config.toml`) on success, on failure and on Ctrl-C, and
  says where the files were.
- **A stack left broken mid-snapshot is repaired on the way in.** `datallowconn=false` lives in the
  catalogue and survives a restart, so a process killed inside the snapshot window used to leave a
  stack the CLI could not boot at all. Every command, `down` included, now notices and re-opens it
  — and a `postgres` that is missing outright is restored, from the staged replacement if a
  `rebuild` died mid-swap, otherwise from `myclick_base`. A wrecked stack used to be the one state
  the rig had no way back from: `rebuild` and `up` both failed on it, and the fix was a manual
  `create database` the script never mentioned.

## Measured

On an 8-core M-series Mac, 2026-08-12, with other agents' work running alongside (load average
swung between 4 and 16, so these are ranges over repeated runs, not single readings).

| | current approach | this rig |
|---|---|---|
| build the chain, cold | 44–54s | 42–53s |
| build the chain, stack already up | not possible without a restart | 15–30s (`rebuild`) |
| one test file, nothing built yet | 47–54s, then 0.09s | 46–53s, then 0.7s |
| one test file, chain already built | 0.09s (shared database) | 0.6–0.8s (own database) |
| whole suite, sequential | 5.6–9.6s (shared) | 8.9–13.9s (isolated) |
| whole suite, `-j 4`–`-j 8` | not possible on one database | 3.5–10.1s |
| **break, run, restore, run** | **128.9s** rebuilding from zero, or **0.24s** in place | **1.3–1.9s** |

**Read the last row, and read both of its baselines.** Rebuilding from zero for every proof costs
over two minutes, and against that the rig is a hundredfold win. But for a canonical-function edit
you never had to rebuild: applying the broken file and then the pristine one straight onto the
already-built shared database is a correct proof and costs **0.24s measured** (three runs, 0.24s
each), so on that one case the rig is about **five times slower** than the cheapest thing that
already worked. An earlier version of this file said 0.4s and "roughly twice as slow"; both were
optimistic in the same direction, and the honest ratio is 5x.

What the rig buys over the in-place trick is worth having anyway: nothing is left dirty if the
restore is skipped or the process dies, proofs can run in parallel, and a **migration** edit — where
the in-place trick does not work at all — costs `rebuild` rather than a cold boot.

Per-test isolation costs a clone each and buys parallelism back; the two roughly cancel, so the
whole-suite figures are a wash, and that is not why this exists. In CI it is also a wash: the real
runner reports `nproc` = 2, so there is little parallelism to repay the clone cost, and the job went
from a median of 132s to 135s.

Timings are from an 8-core M-series Mac with other agents' stacks running alongside. The ownership
check adds one `docker ps` (~50ms) per invocation, and the checkout stamp adds one more catalogue
read; both are inside the 1.3–1.9s above.

## Why it is built this way

Three constraints, all discovered the hard way. The script's own header carries the full version.

- **The chain only applies to `postgres`.** Migration 0050 runs `create extension if not exists
  pg_cron`, and pg_cron refuses to be created outside the database named in `cron.database_name`.
  So the template cannot be built by applying the chain into a side database — it must be a
  snapshot of `postgres` taken afterwards.
- **Nothing may be connected to a database while it is being copied**, and `CREATE DATABASE` must
  be issued from somewhere else. `template1` is the control database. PostgREST and storage-api
  hold connections to `postgres` and reconnect on a loop, so every snapshot closes the door
  (`allow_connections false`) before terminating them, then re-opens it.
- **Clones must be created `OWNER postgres`.** The `public` schema belongs to `pg_database_owner`,
  which resolves to the owner of the *current* database. Get this wrong and the clone belongs to
  `supabase_admin`, `postgres` quietly loses `CREATE` on `public`, and tests fail with "permission
  denied for schema public" while every catalogue row still looks identical to the source.

`supabase db reset` is not used and is not coming back: it re-seeds cluster globals and wipes the
`supabase_auth_admin` grant that migration 0072 depends on.

## What this does not cover

Only `supabase/tests/*.test.sql`. The console suite under `tests/console/` is plain Node and has
nothing to do with this rig — the repo has no `package.json` anywhere, so run those the way their
own workflow does, with the glob form rather than a bare directory path.

## The rig's own tests

```
scripts/test-sql-test-rig.sh        # no stack, no Docker, no Postgres
```

138 assertions in 32 groups. It costs about 40s of CPU; wall-clock was 24s on an idle machine and
59s with six other agents' stacks running, which is the state this box is usually in.

The rig can drop a database, so it has its own regression suite, run by the `rig-tests` job in
`.github/workflows/supabase-sql-tests.yml` on every PR. Everything dangerous the rig does is a
string it hands to `psql`, `supabase` or `docker`, and it finds all three on `PATH`, so the tests
put fakes there that record the statements and never open a socket. Each test builds a throwaway
repo under `mktemp` and copies the rig into it, so the rig cannot reach a real checkout.

The two assertions that would have caught the defects this suite was written for are properties,
not string matches, so they survive rewording: **every URL the rig emits must carry a host:port the
fixture supplied** (with nothing resolvable the transcript must be empty — refuse before touching
anything), and **no statement that destroys X may appear before one that BUILDS X's replacement**.
Every refusal test is paired with an anti-vacuity control, because a script that refused everything
would otherwise pass.

`down` issues no SQL at all, which is exactly why it was the one destructive command with no proof
behind it and why the psql transcript could not see the problem. The fake `supabase` CLI therefore
records its own invocations, and the tests assert that `supabase stop` is never reached when
ownership is not proven.

Every assertion here has been shown to fail: each was checked by breaking the behaviour it covers
in the rig, confirming the suite goes red on that group and only that group, restoring, and
confirming green. A test that has never been seen to fail is not evidence.
