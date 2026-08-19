# Canonical database function definitions

## Table of contents

1. [What this is](#what-this-is)
2. [The rule](#the-rule)
3. [What still belongs in a migration](#what-still-belongs-in-a-migration)
4. [How these get applied](#how-these-get-applied)
5. [Apply order is generated, not hand-sorted](#apply-order-is-generated-not-hand-sorted)
   - [The same list, kept a second time, in `config.toml`](#the-same-list-kept-a-second-time-in-configtoml)
6. [Verifying against a live database](#verifying-against-a-live-database)
7. [The live-activity incident — why this directory exists](#the-live-activity-incident--why-this-directory-exists)
8. [Known gaps](#known-gaps)

---

## What this is

One file per database function, at [`functions/`](functions/), named for the function
(`<name>.sql`, or `<schema>.<name>.sql` outside `public`). Each holds the complete
`create or replace function` statement, the function's `comment on function`, and its
`revoke`/`grant` posture.

This exists because [`../migrations/`](../migrations/) is append-only, so every function change
used to ship as a NEW file carrying `create or replace function` — a command that overwrites
whatever is live with exactly the text it is handed, without complaint. Copy a stale body, edit
it, ship it, and every change made to that function since silently disappears.

**The reason that was invisible is the whole point.** Code review catches deletions because git
paints them red. When the change is a new file, nothing was removed as far as git is concerned —
the diff is all green — and the actual removal happens inside the database at apply time, where
nobody is looking. It cost us `join_click`'s receive_scope rule for three weeks and the
restrictive EXECUTE grants on three functions.

Full reasoning: [ADR-0050](../../docs/adr/0050-canonical-function-files-one-file-per-function.md).

## The rule

**To change a function, edit its file here. Do not write a migration.**

git then diffs it like any other source file, and a dropped line shows up red, in review, before
it ships.

## What still belongs in a migration

Everything genuinely incremental — the things that cannot be re-derived from a desired end state:

- tables, columns, constraints, indexes
- types and enum values
- RLS enablement and policies
- **data backfills** — a one-shot `update` repairing existing rows is a historical event and must
  never be blindly re-run

A signature change (different return type or argument names) also belongs in a migration:
`CREATE OR REPLACE` refuses those, so it needs a deliberate `drop` + `create`, which is not
idempotent and therefore is not a canonical-file operation.

Existing migrations are **not** rewritten. The function definitions inside them become inert
history — superseded on every deploy by the file here.

## How these get applied

`CREATE OR REPLACE FUNCTION` is idempotent: re-applying an unchanged definition is a no-op that
leaves the same body, the same OID, and the same privileges (it preserves the existing ACL rather
than resetting it). So the rule is deliberately dumb:

> **Apply every file here on every deploy, in the generated order. Do not track which ones
> changed.**

That removes the "did I forget one?" question, and it makes the database converge on the repo
rather than on the sequence of edits that happened to reach it. If the database has drifted, the
next deploy corrects it.

- **Staging deploy** — [`scripts/apply-migrations.sh`](../../scripts/apply-migrations.sh)
  applies the pending migrations first, then these files are applied in the order from
  `apply-order`. Both run in the same CI job, in that order, and a failure in the first stops
  the second. (Migrations used to be relayed by hand via the MCP `apply_migration` tool — see
  [ADR-0043](../../docs/adr/0043-home-out-of-band-migrations-into-git-replay-folder.md) for the
  ledger that hand-relay left behind, which is why the applier matches on `name`.)
- **Fresh database** (`supabase db reset`) — migrations run first, then these, via
  `[db.seed] sql_paths` in [`../config.toml`](../config.toml). Seeding runs after migrations,
  which is exactly the ordering needed, and it is the framework's own hook rather than a bespoke
  runner.

## Apply order is generated, not hand-sorted

```
python3 scripts/sql_functions.py apply-order
```

Two rules, and the second is not optional:

1. **`plpgsql` bodies are not resolved at creation time.** With `check_function_bodies = on`
   Postgres syntax-checks the body but does not resolve the tables or functions it references, so
   these can be created in any order. They go first, alphabetically.
2. **`language sql` bodies ARE resolved at creation time.** The parser resolves every referenced
   relation and function, so one whose callee does not exist yet fails outright. These are
   topologically sorted by the calls they make.

**Alphabetical is not sufficient** — `fetch_rotation_reseal_inputs` calls `is_admin` and sorts
before it, so a naive alphabetical apply fails on a fresh database.

(The split used to be quoted here as "122 of 146 are `plpgsql`, these 24 are sorted". Both
numbers were years of commits out of date and neither was load-bearing, so they are gone rather
than re-pinned: `python3 scripts/sql_functions.py seed-paths` prints the live count on every run,
and a number with nothing checking it is a fact that drifts silently.)

### The same list, kept a second time, in `config.toml`

`[db.seed] sql_paths` in [`../config.toml`](../config.toml) is generated from `apply-order`, and
it is the **only** thing `supabase db reset` reads. The staging deploy never touches it — that
path reads the directory — so when the two disagree, `db reset` seeds what is listed, exits 0,
prints a success line, and hands you a database quietly missing whatever was forgotten. It had
reached 217 listed against 227 files on disk before anyone noticed.

So it is checked rather than remembered:

```
python3 scripts/sql_functions.py seed-paths            # refuse if the list is not apply-order
python3 scripts/sql_functions.py seed-paths --write    # regenerate it
```

The check runs as the `Seed sql_paths` job of `.github/workflows/migration-hygiene.yml`, on every
PR that touches `supabase/**` — which is every PR that could possibly cause the drift, since both
sides of the comparison live there. It also refuses `[db.seed] enabled = false`, the state
`scripts/sql-test-rig.sh` sets for the duration of one `supabase start`: committed by accident,
it makes `db reset` create zero functions and still exit 0. `tests/test_seed_paths.py` is the
gate's own test suite.

**Adding or removing a function is two commands, not one:** write the file, then run
`seed-paths --write`.

`apply-order` reads the **directory**, so a hand-authored file that no migration defines is still
deployed. `extract` reads the **migrations**, so it never overwrites such a file. That pairing is
deliberate — see the provenance note under [Verifying against a live database](#verifying-against-a-live-database).

## Verifying against a live database

Extraction and editing are both instances of the bug this structure exists to prevent, so the
definitions are checked against what is *actually live*, never trusted on their own authority:

```
python3 scripts/sql_functions.py manifest-sql        # emits a READ-ONLY query
# run it against staging, save the single returned value to a file
python3 scripts/sql_functions.py verify --live <file>
```

The comparison is exact rather than approximate because Postgres stores `pg_proc.prosrc`
byte-for-byte as supplied — it normalises a function's header, never its body. Results are tiered
`EXACT` / `COSMETIC` / `COMMENTS` / `DRIFT`; the first two are proof, the last two are diagnostic
and anything in `DRIFT` is quarantined for a human. See ADR-0050 §2.6.

Never point this at production (`wmfunnzchykqkkeuqmev`). Staging is `gjwsgizrruxhviuffhqj`.

**What `verify` does not cover.** It resolves each definition out of the *migration history* and
compares that to live. For the 145 files `extract` writes, the file and the resolved text are the
same bytes, so the check covers them. It does **not** cover a **hand-authored** file — one whose
function no migration defines as literal text. There is exactly one
(`_stream_notification_recipient_eligible`, below); `verify` reports it `UNRESOLVED` rather than
passing it, which is the honest outcome, but it means the standing gate does not re-check it on
later runs. It was checked once, by hand, by hashing the body out of the file and comparing to
`pg_proc.prosrc` — `EXACT`, md5 `b0700536f34d9f93b49f619fbec2259f`. **Closing this properly means
teaching `verify` to hash bodies out of the canonical files as well as out of the migrations**,
which is also what the long-term gate needs: once functions are edited in place, the migrations
stop being the thing worth comparing.

## The live-activity incident — why this directory exists

This one is kept in full, because it is the sharpest evidence for the whole ADR-0050 change and
the argument gets weaker every time someone summarises it.

**What was seen.** Migration `0071_live_activity_token_burst_hygiene.sql` was recorded as applied
in `schema_migrations`, and staging was not running it. `list_live_activity_tokens_for_recipient`
was missing its `order by last_seen_at` entirely. Three RPCs were affected. The conversion
quarantined them rather than adopting either side.

**What actually happened.** `0068` and `0069` were applied *after* `0071`, and both carry the
original pre-hygiene bodies. Their `create or replace` silently reverted it. Nothing failed,
nothing was logged, and `schema_migrations` went on truthfully reporting that `0071` had been
applied — because it had. Applying a migration and having its effect survive are two different
facts, and only the first one was being tracked.

**Read that again, because it is the entire thesis.** Every individual step was correct. `0071`
was correct. `0068` and `0069` were correct when written. Applying them was reasonable. The defect
lived only in the *order*, it was invisible in git (three separate all-green diffs, nothing red
anywhere), and it was invisible in the migration ledger. It cost real behaviour for weeks and was
found only by diffing text against `pg_proc.prosrc`. An append-only migration directory cannot
express "this is the current definition" — it can only express "this happened", and those diverge
the moment two branches touch one function.

**How it was closed.** `0090_restore_live_activity_token_burst_hygiene.sql` was written, applied
to staging, and merged. Re-verified against live `pg_proc.prosrc`: all three now resolve from
`0090` and match **`EXACT`**.

| RPC | tier | resolved from |
| --- | --- | --- |
| `list_live_activity_tokens_for_recipient` | `EXACT` | `0090` |
| `resolve_live_activity_push_event` | `EXACT` | `0090` |
| `upsert_live_activity_push_token` | `EXACT` | `0090` |

Under the rule at the top of this file the reversion could not have happened: there is one file
per function, `0068` and `0069` would have been edits to it, and git would have painted the lost
`order by` red in review.

## Known gaps

Recorded rather than papered over.

### 1. `_stream_notification_recipient_eligible` is hand-authored, not extracted — CLOSED, with a caveat

It now has a file, and the file's body is byte-identical to live (`EXACT`). But it was written
**from the live database**, not from a migration, and that is a weaker claim than every other file
here. `0065` defines the function inside a `DO` block holding two complete bodies as string
literals, choosing between them with `execute` at apply time. There is no literal text to extract,
so which body a database runs depends on *when* it was migrated. Full reasoning is in the file's
own header; the short version is that this file records **what staging runs**, where the others
prove **that git's intent matches what staging runs**. `verify` reports it `UNRESOLVED` rather than
green — see [What `verify` does not cover](#verifying-against-a-live-database).

### 2. Schema `private` and the orphan cron dispatchers — HOMED, but the from-zero replay is still broken

**The orphans are closed.** The real count was **two**, not three. Enumerating the live `private`
schema finds three functions, but `drain_stream_blob_r2_deletions_from_cron` was already defined by
`0075` and was never an orphan. The two that existed nowhere in git —
`dispatch_approval_notifications_from_cron` (absent entirely) and
`dispatch_stream_notifications_from_cron` (named only in a comment in `0075` and a revoke in
`0089`) — are homed by `0092_home_private_schema_and_cron_dispatchers.sql`, along with
`create schema if not exists private` and the schema's ACL. Bodies were transcribed byte-for-byte
from `pg_proc.prosrc`; `verify` now reports **0** functions on staging but not in git.

**The replay is still broken, and `0092` cannot fix it.** A from-zero `supabase db reset` fails
*earlier* than `0092`, at two points. Measured on `postgres:15`, not assumed:

| migration | statement | error |
| --- | --- | --- |
| `0075:60` | `create or replace function private.drain_...` | `schema "private" does not exist` |
| `0089:207` | `revoke execute on function private.dispatch_stream_notifications_from_cron()...` | `function ... does not exist` |

Both need their prerequisite to exist *before* they run, and anything at ordinal `0092` runs after
both. Fixing it means **editing `0075` and `0089` in place** — rewriting migrations that have
already been reviewed and applied. That is a judgement call about rewriting applied history, so it
is left for a human rather than taken silently. A letter-suffixed ordinal (`0074a`) is not an
escape hatch: the Supabase CLI derives the version from the leading digits and silently *skips* a
non-conforming name, which `scripts/check-migration-ordinals.py` exists to prevent.

Note that the replay is already blocked before either point by the known `0065` ordinal collision
(#757), so this is one of several things standing between here and a working from-zero rebuild.

### 3. `0085` and `0091` are in git but not applied to staging — not a conversion defect

The gate reports 2 `DRIFT` and 3 `NOT-ON-STAGING`. All five trace to two unapplied migrations, and
the diagnosis is confirmed rather than inferred — staging matches the definition immediately
*preceding* `0085` in both cases:

| function | gate result | what staging is actually running |
| --- | --- | --- |
| `create_account` | `DRIFT` | `EXACT` match with `0018` — the definition before `0085` |
| `publish_identity_key` | `DRIFT` | `COSMETIC` match with `0006` — the definition before `0085` |
| `claim_identity_key` | `NOT-ON-STAGING` | new in `0085`, never applied |
| `get_world_id` | `NOT-ON-STAGING` | new in `0091`, never applied |
| `world_is_immutable` | `NOT-ON-STAGING` | new in `0091`, never applied |

So the files here are correct and staging is behind them. This is the same shape the live-activity
incident had before `0090` landed, with one important difference: there, git and the ledger
disagreed about what was deployed; here they agree, and staging is simply not caught up. Applying
`0085` and `0091` clears all five. Until then this is **git ahead of staging**, which is a deploy
state, not drift.
