# Running SQL tests and mutation proofs fast

## Table of contents

1. [The one thing to know](#the-one-thing-to-know)
2. [Setup, once per machine](#setup-once-per-machine)
3. [The loop](#the-loop)
4. [Proving a test can fail](#proving-a-test-can-fail)
5. [After editing a migration](#after-editing-a-migration)
6. [Measured](#measured)
7. [Why it is built this way](#why-it-is-built-this-way)
8. [What this does not cover](#what-this-does-not-cover)

---

## The one thing to know

**Do not rebuild the database to run one test.** Build it once into a Postgres template, then give
every test its own copy. A copy costs about a tenth of a second.

```
scripts/sql-test-rig.sh up            # once: stack + chain from zero + template   (~50s)
scripts/sql-test-rig.sh run 0097      # one test, its own fresh database           (~0.4s)
scripts/sql-test-rig.sh run           # all 45, each isolated                      (~9s)
scripts/sql-test-rig.sh run -j 8      # same, in parallel                          (~5s)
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

The last thing `up` does is mint a throwaway clone and check it against the source. If a clone ever
stops matching what it was copied from, you are told immediately rather than after a day of results
from the wrong database.

## The loop

```
scripts/sql-test-rig.sh run                    # everything
scripts/sql-test-rig.sh run 0097 0111          # by prefix
scripts/sql-test-rig.sh run -j 8               # parallel
scripts/sql-test-rig.sh clone poke             # a scratch database to poke at; prints its URL
scripts/sql-test-rig.sh drop --all             # bin every scratch database
scripts/sql-test-rig.sh status
```

Names are loose: `0097`, `0097_publish_stream_blob_streaming_enabled_gate`, or the full path all
select the same file.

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

`--with-changed` picks up every modified file under `supabase/schema/functions/`, staged or not, so
you rarely have to name it.

## After editing a migration

A migration changes the chain, so the template is stale and has to be rebuilt. That does **not**
need a stack restart:

```
scripts/sql-test-rig.sh rebuild     # ~15s
```

It restores `postgres` from the cold `myclick_base` snapshot, asserts it is empty, replays the whole
chain and the canonical set, and re-snapshots. Still a genuine from-zero build — it just skips the
28 seconds of Docker.

## Measured

On an 8-core M-series Mac, 2026-08-12, with other agents' work running alongside (load average
swung between 4 and 16, so these are ranges over repeated runs, not single readings).

| | current approach | this rig |
|---|---|---|
| build the chain, cold | 44–54s | 42–51s |
| build the chain, stack already up | not possible without a restart | 13.5–15.6s (`rebuild`) |
| one test file, nothing built yet | 47–54s, then 0.09s | 48–51s, then 0.27s |
| one test file, chain already built | 0.09s (shared database) | 0.27–0.46s (own database) |
| whole suite, sequential | 5.6–9.6s (shared) | 8.9–13.9s (isolated) |
| whole suite, `-j 8` | not possible on one database | 3.4–10.1s |
| **break, run, restore, run** | **128.9s** | **1.2s** |

**Read the last row, and ignore the rest.** Per-test isolation costs a clone each and buys
parallelism back; the two roughly cancel. Two paired end-to-end runs of the CI job's local
equivalent, back to back: 61.8s old / 56.5s new, then 53.2s old / 52.8s new. That is the same
within noise, and it is not why this exists.

This exists because the mutation proof went from over two minutes to about one second. A session
with thirty proofs in it goes from an hour of waiting to under a minute.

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
