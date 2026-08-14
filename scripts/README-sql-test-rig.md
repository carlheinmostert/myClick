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
every test its own copy. A copy costs a fraction of a second — 0.22-0.50s here, against the
minutes a rebuild from zero costs.

```
scripts/sql-test-rig.sh up            # once: stack + chain from zero + template   (~50s)
scripts/sql-test-rig.sh run 0097      # one test, its own fresh database           (~1s)
scripts/sql-test-rig.sh run           # the whole suite, each test isolated        (~13s)
scripts/sql-test-rig.sh run -j 4      # same, in parallel                          (~5s)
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

That parks `supabase/migrations/`, starts the stack empty, applies the three pre-chain documented
deviations, replays every migration in filename order, applies the full canonical function set on
top (ADR-0050), applies the fourth deviation — which has to follow the canonical apply, because it
stubs a function that apply would otherwise overwrite — and snapshots the result into the template
`myclick_tmpl`. It also keeps a second
snapshot, `myclick_base`, of the freshly booted database — that is what makes `rebuild` fast.

Before the snapshot is allowed to take the live template name, `up` mints a throwaway clone of the
candidate and checks it against the source: that `postgres` can still CREATE in `public`, that the
table and function counts match, and that every custom setting (`app.settings.jwt_secret` and
friends) reads back the same value on the clone as on the source. If any of those stops matching,
the candidate is dropped rather than installed — a template the canary judged wrong is never
something `run` can clone — and on `rebuild` the previous template is put back. You are told
immediately rather than after a day of results from the wrong database.

The template also carries a fingerprint of the chain that built it: the ordered migration files
and their contents, the four deviations, and the canonical apply-order. Every `run` recomputes
that fingerprint from the working tree and refuses a template that does not match, naming
`rebuild`. That fails loud whenever the *migrations* or the canonical file *set* differ — a
forgotten rebuild after a migration edit, a template built by a branch whose chain differs.
Canonical file *content* is deliberately not fingerprinted, and the exclusion covers committed
edits as well as uncommitted ones: a branch switch that changes only canonical function bodies
fingerprints identical, so a plain `run` would quietly test the other branch's bodies. That case
needs an explicit `rebuild`, or `--with-changed` to apply the edited files to each clone.
(Folding content into the fingerprint would force a rebuild on every canonical edit, which is
the rig's headline case.)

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
scripts/sql-test-rig.sh rebuild     # 22s idle-ish, 46s loaded; no stack restart
```

It restores `postgres` from the cold `myclick_base` snapshot, asserts it is empty, replays the whole
chain and the canonical set, and re-snapshots. Still a genuine from-zero build — it just skips the
Docker boot, which was 43s of a 51s cold `up` in one measured run. (The SQL itself is most of what
remains; what `rebuild` saves is the boot around the chain, not the chain.)

Before it destroys anything, `rebuild` **builds** the replacement: it creates the new `postgres`
from `myclick_base` under a `rig_` name and checks it is cold, and only then drops `postgres` and
renames the replacement into place. That is a stronger promise than checking a snapshot exists —
the replacement is on disk before the old database is touched. `INT`/`TERM` are ignored across the
drop-and-rename pair, so a Ctrl-C cannot land between them; and if the process is killed anyway,
the staged database survives and the next command renames it into place rather than leaving a
stack with no primary database.

The stale **template** gets the same treatment. It has to stop being `myclick_tmpl` at the start —
while a rebuild is in flight there is no valid template, and a concurrent `run` must fail loudly
rather than quietly clone the old one — but it is renamed aside under a `rig_` name, not dropped,
and binned only once the new template exists and its canary has passed. It used to be dropped
outright, which is why a rebuild interrupted at the wrong moment left a stack with no template at
all and nothing to rebuild it from.

If there is no base snapshot, it says so and stops, with `postgres` untouched, and names the
command that will work from there.

## Stopping it

```
scripts/sql-test-rig.sh down
```

`down` is `supabase stop --no-backup`, which **deletes the database volume**, and `myclick_base` and
`myclick_tmpl` go with it. `rebuild` needs `myclick_base`, so after `down` the next command is `up`,
not `rebuild`. `down` prints that, prints which project it is stopping, and counts the containers
before and after so it cannot report success for stopping nothing.

`down` followed by `rebuild` is therefore a refusal, not a failure: with the containers gone there
is nothing for `rebuild` to resolve, so it says so and touches nothing. It never leaves a stack
half-destroyed.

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
  worktree rebuild the first one's database. So `up` stamps the stack with the path of the checkout
  that built it, and `rebuild`, `up` and `down` all read that stamp back and refuse a stack somebody
  else built. `status` prints which checkout owns the stack it found.
  `MYCLICK_RIG_ASSUME_OWNED=1` overrides both checks and says so every time.

  There are **two** stamps, and the reason is worth stating because getting it wrong produced a
  dead end on a live stack. `myclick_base` is stamped, which answers "whose *snapshots* are these"
  — the question `up` needs before it overwrites them. `template1` is stamped too, which answers
  "whose *stack* is this". Those are different questions, and with the stamp living only on the
  snapshot, losing the snapshot lost the stack: `rebuild` refused for want of a base, `up` refused
  because `postgres` already carried the chain, and `down` — the way out, and the command the
  refusal names — refused as well, because the proof of ownership went with the snapshot. The only
  exit was the override that switches the whole guard off. `template1` is never dropped and never
  closed, so the stack's stamp survives everything except the `down` that is supposed to end it.
  A stamp naming another checkout on **either** object refuses; either one naming this checkout is
  proof of ownership, which is also what keeps a stack built by an older copy of this script
  usable after a pull.
- **It builds the replacement before destroying anything** (see `rebuild`, above) — including for
  snapshots, where the new copy is made and renamed over the old one rather than the old one being
  dropped first, and including the stale template, which is renamed aside and binned at the end.
  There is no exception left in the file.
- **The proof comes before the write, including the repairing ones.** The stack healer used to run
  ahead of the ownership check in `rebuild` and `down`, so a command that was about to refuse had
  already issued `create database postgres` to the stack it was refusing. Against a sibling
  worktree mid-rebuild that is not a repair — it takes the exact name that worktree's staged
  replacement is waiting for, and destroys its only way back. The healer now asks the same
  ownership question before it writes, and it will not take the `postgres` name while **any**
  checkout has a replacement staged and waiting.
- **A refusal names a command that will actually work.** Four separate dead ends used to say
  "run `up`", and `up` refuses on any stack whose `postgres` already carries the chain — so the
  commonest way to get stuck (a rebuild interrupted after the template went) had no exit named
  anywhere. The advice is now derived from what is actually on the stack: `rebuild` when the base
  snapshot is there and this checkout built it, `down && up` when the volume has to go, `up` when
  there is nothing running.
- **An interrupted run exits non-zero.** Ctrl-C used to print a clean `exit 0` for a suite that had
  run five files of sixty, because bash hands a trap the status of the last completed command and
  `cmd_run`'s is an assignment. Under `--expect-fail` that turned an abandoned mutation proof into
  a green one. Signals now exit 128+signo — 130 for `INT`, 143 for `TERM`.
- **It will not build a template from a partial chain.** The migration count is guarded on the way
  out of the tree *and* on the way back in; an empty park directory used to apply nothing, report
  success, and snapshot a chainless database as "Template ready".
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
  stack the CLI could not boot at all. Every command that goes on to use the stack now notices and
  re-opens it — and a `postgres` that is missing outright is restored, from the staged replacement
  if a `rebuild` died mid-swap, otherwise from `myclick_base`. A wrecked stack used to be the one
  state the rig had no way back from: `rebuild` and `up` both failed on it, and the fix was a
  manual `create database` the script never mentioned. `down` deliberately does **not** repair —
  it is about to delete the volume, so the repair would buy nothing and used to mean `down` wrote
  to a stack it then refused to touch. Neither of its two proofs needs a healthy `postgres`; both
  read `template1`, which is never closed. The door probe must normalise the boolean to `t`/`f`
  in SQL: Postgres's `datallowconn::text` returns `true`/`false`, and an earlier version that
  compared `::text` to `f` silently never healed a live closed door (the shim fixtures return
  `t`/`f`, so the suite stayed green — caught by the A18 sacrificial-stack proof).
- **When it cannot read the stack, it says so.** The probe that reads `postgres`'s state used to
  swallow a connection error as "nothing to do", which is the worst possible reading — the state
  the healer exists to repair is the same state that makes the connection flaky. It now retries
  once and then reports that the stack did not answer, so the error you see next is the real one.

## Measured

On an 8-core M-series Mac, 2026-08-12, with a dozen other agents' Supabase stacks alive alongside
(load average 10–20). **Every figure below is wall clock**, timed around the whole command, on both
sides of the comparison — which was not true of the table this replaces.

| | current approach | this rig |
|---|---|---|
| build the chain, cold | ~50s | 49–72s (`up`) |
| build the chain, stack already up | not possible without a restart | 22s idle-ish, 46s loaded (`rebuild`) |
| one test file, chain already built | 0.07–0.08s (shared database) | 0.9–1.4s (own database) |
| whole suite, sequential | 2.6–4.2s (shared) | 12.7s (isolated) |
| whole suite, `-j 4`–`-j 8` | not possible on one database | 4.6s |
| **break, run, restore, run** | a full rebuild from zero, or **0.58–0.91s** in place | **1.35–1.38s** |
| the rig's own test suite | — | 252 assertions, 2m29s wall / 75s CPU, loaded |

**Read the last row, and read both of its baselines.** Rebuilding from zero for every proof costs
minutes, and against that the rig is an enormous win. But for a canonical-function edit you never
had to rebuild: applying the broken file and then the pristine one straight onto the already-built
shared database is a correct proof, measured here at **0.58–0.91s**. On that one case the rig is
the **slower** of the two.

By how much is a number this file has now got wrong three times in the same direction — "twice",
then "five times" — so it is not going to name a fourth. Measured on this box at load ~10 the rig's
proof cost 1.35–1.38s against 0.58–0.91s in place, about 1.5–2.4x. A reviewer timing the same
machine under different load got 1.9–2.0s against 0.20s, about 10x. The ratio moves with load; the
direction does not. Both pairs of readings are above; use whichever matches your box, and do not
quote a single multiplier.

What the rig buys over the in-place trick is worth having anyway: nothing is left dirty if the
restore is skipped or the process dies, proofs can run in parallel, and a **migration** edit — where
the in-place trick does not work at all — costs `rebuild` rather than a cold boot.

Per-test isolation is **not** free on the whole suite: sequentially it costs about 3–5x the shared
database, and the earlier table understated the shared baseline (it claimed 5.6–9.6s; a bare psql
loop over the same suite — 45 files when this was measured — took 2.6–4.2s). At `-j 4` the
parallelism buys most of it back. In CI
it is a wash for a different reason: the real runner reports `nproc` = 2, so there is little
parallelism to repay the clone cost, and the job went from a median of 132s to 135s. Isolation is
the point; speed on the whole suite is not.

The ownership check adds one `docker ps` — 54–100ms with fifty containers alive, not the "~50ms"
this file used to claim — and the checkout stamp adds two catalogue reads. All of it is inside the
per-command wall-clock figures above, because those now start counting on entry.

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

252 assertions in 60 groups. Measured 2m29s wall / 75s user CPU with a dozen other agents' stacks
running, which is the state this box is usually in; it is faster on an idle machine and faster again
on a CI runner. The `rig-tests` job allows 10 minutes.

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

One caveat on the first of those, because it was overstated here and the correction belongs in the
same paragraph as the claim. On its own it does **not** bite on a reintroduced fallback port: with
the fallback back, the ownership check refuses on the guessed port before any SQL is sent, so the
transcript stays empty either way and only the wording of the refusal changes. What makes it bite
is the combination in test 29 — nothing resolvable for this checkout, a foreign stack alive on the
CLI default 54322, and `MYCLICK_RIG_ASSUME_OWNED=1` exported, which is exactly the arrangement that
would destroy somebody's database. That test goes red on a fallback and stays red however the
message is worded.

Two more coverage holes were closed with the same discipline. The rig's scratch directory outside
the checkout (`/tmp/myclick-rig.<key>`) was never exercised at its default, because every test set
`MYCLICK_RIG_TMPDIR` — and deleting the key from that one line re-creates a defect that was hit
live, where one checkout's `config.toml` was overwritten with a foreign `project_id` and 112
git-tracked migrations were moved into another checkout's park directory. And the workflow's own
runner, which is the gate CI actually runs, carries a second implementation of clone-per-test with
its own collation; the suite's last group extracts that step from the YAML as shipped and proves
that a worker killed before it records a verdict turns the job red rather than vanishing from the
count.

`down` issues no SQL at all, which is exactly why it was the one destructive command with no proof
behind it and why the psql transcript could not see the problem. The fake `supabase` CLI therefore
records its own invocations, and the tests assert that `supabase stop` is never reached when
ownership is not proven.

Every assertion here has been shown to fail: each was checked by breaking the behaviour it covers
in the rig, confirming the suite goes red on that group and only that group, restoring, and
confirming green. A test that has never been seen to fail is not evidence.
