# Canonical database function definitions

## Table of contents

1. [What this is](#what-this-is)
2. [The rule](#the-rule)
3. [What still belongs in a migration](#what-still-belongs-in-a-migration)
4. [How these get applied](#how-these-get-applied)
5. [Apply order is generated, not hand-sorted](#apply-order-is-generated-not-hand-sorted)
6. [Verifying against a live database](#verifying-against-a-live-database)
7. [Known gaps](#known-gaps)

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

- **Staging deploy** — migrations are applied by hand via the MCP `apply_migration` tool
  (see [ADR-0043](../../docs/adr/0043-home-out-of-band-migrations-into-git-replay-folder.md)),
  then these files are applied in the order from `apply-order`.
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
   these can be created in any order. 117 of 141 functions are `plpgsql`.
2. **`language sql` bodies ARE resolved at creation time.** The parser resolves every referenced
   relation and function, so one whose callee does not exist yet fails outright. These 24 are
   topologically sorted by the calls they make.

**Alphabetical is not sufficient** — `fetch_rotation_reseal_inputs` calls `is_admin` and sorts
before it, so a naive alphabetical apply fails on a fresh database. The `sql_paths` list in
`config.toml` is generated from this command; regenerate it when adding or removing a function.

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

## Known gaps

Recorded rather than papered over. All three are owed follow-ups from the ADR-0050 conversion:

- **`_stream_notification_recipient_eligible` has no file.** It is live on staging but migration
  `0065` defines it through conditional dynamic SQL inside a `DO` block that branches between two
  bodies at apply time, so a canonical file cannot be derived mechanically from text that does not
  exist as a literal. It needs hand-authoring from the live definition.
- **Schema `private` is created by no migration**, but
  `private.drain_stream_blob_r2_deletions_from_cron.sql` is in the apply list. A from-zero
  `supabase db reset` will therefore fail on it until the missing `create schema private` is
  homed into a migration — the same out-of-band class ADR-0043 dealt with for the streaming
  batch. Two further `private` cron dispatchers are live on staging and absent from git entirely.
- **Three live-activity RPCs are quarantined for real drift.** `0071` is recorded as applied in
  `schema_migrations`, but staging is not running what it says — `list_live_activity_tokens_for_recipient`
  is missing its `order by` on `last_seen_at` entirely. The files here carry the git (intended)
  definition; applying them is what would actually deploy `0071`'s burst-hygiene behaviour. That
  is a deliberate decision for a human, not something this conversion should have made silently.
