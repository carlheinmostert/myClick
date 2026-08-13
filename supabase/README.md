# myClick — Supabase backend

## Table of Contents

1. [What this is](#what-this-is)
2. [The deny-all-RLS + RPC-door model](#the-deny-all-rls--rpc-door-model)
3. [Project and how migrations are applied](#project-and-how-migrations-are-applied)
4. [Applying SQL functions](#applying-sql-functions)
5. [Never run `supabase db push` or `supabase link`](#never-run-supabase-db-push-or-supabase-link)
6. [Schema ↔ data-model.md mapping](#schema--data-modelmd-mapping)
7. [Migration files](#migration-files)
8. [Naming and type conventions](#naming-and-type-conventions)
9. [Assumptions where the spec was silent](#assumptions-where-the-spec-was-silent)
10. [Auth in v1 (email magic link)](#auth-in-v1-email-magic-link)
11. [What later phases add (2b/2c/2d)](#what-later-phases-add-2b2c2d)

---

## What this is

This is the first backend code in the myClick repo. It is **Phase 2a** of Slice 2:
the persistent **schema** plus **deny-all RLS**, as version-controlled Supabase
migrations. It implements the entities specified in
[`docs/data-model.md`](../docs/data-model.md) §3 (core), §4 (crypto-artifact
storage), §5 (premises), and §6 (commercial).

It is **schema only**. There are no RPCs, no auth wiring, and no Swift here —
those land in later phases (see [§8](#what-later-phases-add-2b2c2d)). The
cryptographic protocol ([`myclick-protocol/PROTOCOL.md`](../docs/) — a sibling
repo) is out of scope: this phase builds the **storage the ciphertext lives in**,
so every crypto field (identity public key, embedding ciphertext, key wraps) is
an opaque `bytea`. The protocol defines what those bytes mean.

## The deny-all-RLS + RPC-door model

This is the headline of the phase, straight from data-model.md §8.1.

- **Every table has Row-Level Security enabled and zero policies.** With RLS on
  and no policy, the `anon` and `authenticated` roles are denied all row access —
  no select, insert, update, or delete on any row.
- **No table privileges are granted to clients.** `anon`/`authenticated` are not
  granted `SELECT`/`INSERT`/`UPDATE`/`DELETE` on any table (Postgres default — we
  add nothing).
- **The only future way in is the RPC door.** All reads and writes will pass
  through enumerated `SECURITY DEFINER` functions (data-model.md §7), each of
  which runs privileged (bypassing RLS) and carries its own authorisation
  predicate (§8.2). Clients will be granted `EXECUTE` on those functions and
  nothing else. That RPC surface is **Phase 2b — not built here.**

The effect: even if application logic were bypassed, a client has no privilege to
touch a row directly. This is the "no direct DB access" rule from `CLAUDE.md`,
enforced at the Postgres level as defence in depth.

Because there are no policies and no RPCs yet, **the database is currently
inert from a client's perspective** — which is exactly the intended end state of
2a. The advisor run (below) confirms RLS is enabled on every table.

## Project and how migrations are applied

- **Supabase project:** `myClick`
- **Project ref:** `wmfunnzchykqkkeuqmev`
- **Region:** `eu-west-1`

Migrations live in [`migrations/`](migrations/) as numbered, idempotent-where-
sensible SQL files. The early history was applied to the remote project as
**named migrations** via the Supabase MCP `apply_migration` tool (recorded in
the project's migration history), each named after its file (e.g.
`enums_and_core_entities`). The remote `public` schema was confirmed **empty**
before the first apply. That hand-relay is what left the ledger with three
different name forms and two different version forms, which is why the tooling
below matches on `name` and never on `version`.

**Migrations are no longer relayed to STAGING by hand** (`gjwsgizrruxhviuffhqj`) — the
deploy applies them, and [Applying SQL functions](#applying-sql-functions) below
describes the pair of scripts and the order they run in. **Production
(`wmfunnzchykqkkeuqmev`, the ref named at the top of this section) is not part of
that.** `scripts/apply-migrations.sh` refuses a connection string naming production
before it connects, always, with no flag that permits it; getting production caught
up is a deliberate act that this tooling does not perform and that nobody has
scheduled. The hand-relay described above is history for staging only.

Still performed by a person, against a local stack or a brand-new project: to build
the schema from scratch, run the files in numeric order, `0001` → `0002` → `0003` →
`0004`. Order matters — later files reference tables and types created by earlier
ones. `scripts/apply-migrations.sh --from-zero` does exactly this and refuses any
host that is not local. Note that a from-zero replay also needs the three
environment deviations `supabase-sql-tests.yml` applies (see its summary step): a
stock `supabase start` stack dies at `0072_get_account_id_by_email.sql` with
`must be owner of table users` without them.

After applying, two advisor checks are run (`get_advisors` for `security` and
`performance`); the security advisors must confirm RLS is enabled on every table
with no exposed-table warnings.

## Applying SQL functions

Since [ADR-0050](../docs/adr/) SQL functions do **not** live in migrations. They are canonical
files under [`schema/functions/`](schema/functions/), one per function, **edited in place** so
git diffs them like source and a deleted line shows up red in review instead of vanishing
inside the database at apply time.

Migrations own tables, columns, types, indexes, policies and data backfills. Functions live in
`schema/functions/`. Both are applied by CI, in that order, inside one job:

| | Who applies it | How |
|---|---|---|
| **Migrations** | CI, automatically, **first** | [`scripts/apply-migrations.sh`](../scripts/apply-migrations.sh) |
| **Functions** | CI, automatically, **second** | [`scripts/apply-schema-functions.sh`](../scripts/apply-schema-functions.sh) |

Migrations used to be a hand-relay via the Supabase MCP, on the reasoning that the ordering
below is too important to automate. That had it backwards — ordering is the one thing a
pipeline holds better than a person, because a person has to *remember* and a pipeline cannot
forget. So the ordering requirement is kept as a **property of the pipeline** and the manual
step is gone.

### How the migration half applies

[`scripts/apply-migrations.sh`](../scripts/apply-migrations.sh) applies exactly the migrations
the target is missing, in filename order, **one transaction per file**, and records each in
`supabase_migrations.schema_migrations` inside that same transaction. Re-running applies
nothing and exits 0.

- **Which are missing** is decided on the ledger's `name` column via the same two-pass matcher
  the function apply uses (see [below](#never-run-supabase-db-push-or-supabase-link) for why
  `version` cannot be used). Pass 1 matches the full file stem. Pass 2 matches the
  **declared aliases** in `DECLARED_LEDGER_ALIASES` — the 84 hand-relayed rows whose name is
  not the file stem, each written down against the exact file it belongs to, so a migration
  [ADR-0043](../docs/adr/) renumbered still finds its row.
- **Pass 2 is a written record and not a rule**, and that is the difference between a refusal
  and a silent skip. It used to strip the ordinal off both sides and match what was left, which
  makes any unplaced row a *donor*: delete an applied `0004_delta.sql`, commit a genuinely new
  `0066_delta.sql`, and the new migration is handed that row, reported as applied, and skipped
  in silence — exit 0, functions land, and nothing catches it, because contiguity sees an empty
  missing set and proof h1 calls this same matcher. A declared table cannot do that: a row
  vouches only for the stem it was recorded against, and a *missing* declaration strands an
  applied file (a refusal somebody reads) rather than blessing a new one.
- **Every ledger row must be accounted for too.** The eight rows with no git file at all
  (companions ADR-0043 merged into their parents) are **declared by name** in
  `DECLARED_ORPHAN_LEDGER_ROWS`. An *undeclared* leftover is refused, which is what catches a
  migration file renamed or deleted after it was applied. Both declarations record **staging's**
  history — the only hosted ledger this tooling may touch — and
  `tests/fixtures/staging-ledger-2026-08-13.txt` holds that ledger's 120 row names so the unit
  suite proves the declarations still resolve it.
- **A missing set must be a contiguous tail** of the sorted files. A gap in the middle means
  either an applied migration was renamed so its ledger row no longer matches it, or a later
  migration was applied out of band — and applying is the wrong answer to both. Position alone
  cannot catch a rename of the *newest* migration (the missing set is still a tail); the
  unaccounted-row check above is what does. There is no override flag on either.
- **Two appliers cannot double-apply.** Each migration takes a transaction-scoped advisory lock
  and then re-checks the ledger *under that lock* before running, so a second run that was
  waiting refuses by name instead of replaying a one-shot backfill. The schema job also has a
  fixed concurrency group, so two deploy tags queue rather than race; the lock is the tooth
  that does not depend on that staying configured.
- **New ledger rows get a 14-digit UTC `version`** (one second per file, ascending) and the
  **full file stem** as `name`. Not the filename ordinal: `version` is `text` and the primary
  key, so `0113` would sort *before* every timestamped row back to June 2026, and `0065`
  already exists as a version. `created_by` records `ci:ios-deploy:<tag>`, so a CI relay is
  distinguishable from a hand-relayed row forever.
- **A failure stops the ship.** The failing migration rolls back whole and is not recorded,
  the migrations before it stay committed and recorded, the functions are never applied, and
  no build is uploaded. The next run resumes at the file that failed. This holds only while
  one file is one transaction, which psql cannot enforce — a `commit;` inside a migration would
  end it early with no error at all — so `sql_functions.py lint-migrations` refuses transaction
  control, psql meta-commands, and statements that cannot run in a transaction block
  (`CREATE INDEX CONCURRENTLY`, `VACUUM`, `ALTER SYSTEM`). It runs on every PR and again inside
  the applier.
- **The pipeline is database-forward-only, and that is the general shape of the one above.**
  The coupling runs in exactly one direction: a failed apply blocks the ship, but nothing that
  fails *after* the apply can undo it. The schema job is `ubuntu-latest` and the TestFlight
  upload is the self-hosted Mac mini, so a tag pushed while the mini is asleep migrates staging
  and ships nothing; the same is true if the function apply fails after the migrations landed,
  or if fastlane fails, or if the archive does not sign. In every case staging ends up ahead of
  every installed build and nothing rolls it back. Given migrations that are additive and
  idempotent that is the safe direction — an old app against a newer database is the case the
  schema is written for, and the reverse is the one that cuts people off at the shutter — but
  it is now a **routine** consequence of a sleeping desktop rather than a rare one, and nothing
  preflights whether a macOS runner is online before the database is changed. Recovery is
  re-tagging once it is awake: the applier is idempotent and exits 0 having applied nothing.

**Six teeth keep the MIGRATION half off production.** The first three gate what the pipeline
*believes it is doing*; the last three gate what the connection string and the database
*actually are*, which is the failure the first three cannot see. Teeth 1-3 belong to the
workflow and therefore cover both halves of the job; teeth 4-6 live in
`apply-migrations.sh` and cover only it. The function applier carries the production denylist
(tooth 5) and nothing else, which is enough **in the deploy** — the migration plan step runs
first, with `--require-staging`, against the same connection string, and a refusal there fails
the job before a function is touched — but a hand-run of `apply-schema-functions.sh` has the
denylist alone. That is stated in its own header rather than left to be inferred from here.

| | tooth | gates on |
|---|---|---|
| 1 | the schema job is tags-only | a push to `main` — the production path — never instantiates it |
| 2 | the apply step's `deploy-staging-` prefix, re-asserted inside the step body | the tag, twice |
| 3 | `environment: staging` | the connection string exists nowhere else |
| 4 | `--require-staging` | the URL's **host** must be `<staging ref>.supabase.co` or a subdomain of it — or the shared Supavisor pooler, in which case the **username** (`postgres.<ref>`) must route to it |
| 5 | the production-ref denylist | **always on, no flag permits it**; refuses before connecting |
| 6 | `STAGING_WORLD_ID` repository variable | `public.world.id` on the target must match |

These five string teeth are **identity tests, not text tests**, and the difference is the whole
of round 3. Each of the three below read the right value and matched it too loosely, and each
printed a verdict blessing a database it had not actually identified:

| the loose match | what walked through it |
|---|---|
| host *contains* the staging ref | `gjwsgizrruxhviuffhqj.evil.example.com` — anyone can put the ref in a host they own, so the ref is now required as its own label **under `supabase.co`**, which only Supabase can issue |
| `--from-zero` host matches `127.*` | `127.evil.example.com` is a **name**, not a loopback address, and it resolves wherever its owner points it — the run blessed it as local and created a ledger on it. After `127.` there may now be digits and dots and nothing else |
| the denylist reads literal text | libpq percent-**decodes** the authority as well as the query, so `wmfunnzchykqkkeuqme%76` *is* production's ref written where a literal match cannot see it. An encoded host, port or username is refused outright — before the denylist runs, since the denylist is what it defeats |

A percent-encoded **password** is still fine: a password decides nothing about where the
connection lands, and refusing it would break a legitimate secret for no gain.

Teeth 4 and 5 are matched differently on purpose. The **denylist** tests the whole
connection string, because over-refusing costs nothing. The **allowlist** tests the parsed
host only, because over-accepting is the entire risk: `…/postgres?application_name=gjwsgi…`
names the staging ref in a parameter that decides nothing while connecting elsewhere. The one
deliberate exception is the shared **Supavisor pooler** (`*.pooler.supabase.com`) — the only
IPv4 path to a Supabase branch, and GitHub-hosted runners are IPv4-only, so it is the path the
deploy actually takes to staging. There the host names no project at all; the **username**
carries the project ref (`postgres.<ref>`), and Supavisor routes the connection by that
suffix. Unlike a query parameter, the username decides where the connection lands, so for
that one host shape tooth 4 accepts iff the username ends with the staging ref — a pooler URL
with a wrong username, or no userinfo at all, is still refused.

Both teeth read the URL's **authority**, and libpq reads more than that. Anything that sends
the connection somewhere the authority does not name is **refused outright** rather than
modelled, because a check that has to emulate libpq's parser is a check that is wrong the
first time libpq changes — and each of these was demonstrated printing *"host names the
staging project ref"* while transacting with a different database:

| refused | why it is not just decoration |
|---|---|
| a URL with **no host** | libpq fills it in from `PGHOST`, so every text check reads a string while psql connects elsewhere |
| **`hostaddr=`** in the URL | redirects the TCP connection while leaving `host` in place for TLS/SNI |
| **`PGHOSTADDR`** in the environment | the same thing, from outside the string, and it applies even when the URL names a host |
| **`?host=`** / **`?port=`** | in a libpq URI a query parameter of that name *overrides* the authority — and it defeats `--from-zero`'s local-host gate in the direction that replays the entire chain |
| **`host-a,host-b`** | libpq tries each in turn; the parse sees the first, the connection may land on the second |
| a **percent-encoded** query | libpq decodes the keyword before matching it, so `%68ost=` is `host=` |
| a **percent-encoded** host, port or username | the same decode applies to the authority — `l%6Fcalhost`, `:5584%32` and `postgre%73` were all demonstrated connecting as their decoded forms |

A parameter that decides nothing — `sslmode`, `application_name` — is still accepted.
`tests/test_target_identity.sh` runs the real script against every one of these shapes with a
fake URL, on every PR, and asserts both that the refusal fires and that the acceptance line is
absent.

Tooth 6 is the one that catches a correctly-named staging URL sitting in front of restored
production data — [`0091_world_singleton`](migrations/0091_world_singleton.sql) exists for
exactly that case. **It is off until `vars.STAGING_WORLD_ID` is set**, which it is not yet, so
five of the six are live today; the applier prints `world pin: NOT ARMED` rather than passing
quietly.

### Why the function half refuses to get ahead

Ordering is load-bearing, not tidiness. `0111_signup_trial_reset_for_existing_accounts` gives
every existing account a fresh 30-day trial from 2026-09-01, and the functions
`publish_stream_blob` and `authorize_stream_upload` start **enforcing** that trial. If the
functions reach a database before that migration does, every account already outside the
window is cut off from sending a photo — silently, at the shutter.

So the function half **refuses to run** while any migration in git is missing from the target,
and proves afterwards that nobody is locked out rather than assuming it. What changed when
migrations started applying automatically ahead of it is its **job**: it is no longer the
mechanism holding the ordering; it is the **proof** that the migration applier did its work,
re-read from the ledger independently rather than taken on the applier's word.

The refusal itself was **widened**, not left alone, and it is worth knowing because it can now
stop a ship for a reason it never used to. It calls the same matcher, so it also refuses on an
**undeclared leftover ledger row** — a migration file renamed or deleted after it was applied.
That state used to pass here silently. It now blocks the canonical functions and the TestFlight
upload, and the fix is a human one: restore the filename, or record the row in
`DECLARED_ORPHAN_LEDGER_ROWS`.
In order, the script:

1. refuses if `supabase/` has uncommitted changes;
2. **lints** — no `DROP`, no transaction control, no psql meta-command in a canonical file. A
   `DROP` discards the function's `GRANT`s; that is exactly how `create_account` sat executable
   by `public` and `anon` for fourteen migrations after `0018` dropped and recreated it, until
   `0032` caught it. The trap is specific: `CREATE OR REPLACE` **refuses** to change a return
   type or a parameter name, and the natural reaction to that error is to paste a `DROP` above
   it. Put the signature change in a migration that restates the grants instead;
3. **checks ordering** — every migration in git must be in the target's ledger. An empty ledger
   read also refuses: "no rows" is not "nothing missing";
4. **plans** — classifies every canonical file as EXACT / COMMENTS-ONLY / COSMETIC / DRIFT /
   NOT-ON-TARGET;
5. applies all files in **one transaction**, so a failure part-way rolls the whole set back;
6. **proves it** — the plan is clean (with a canary that must be caught, so a comparison that
   has gone blind cannot pass as clean), the function count covers the canonical set, `EXECUTE`
   grants to `public`/`anon` did not increase, and no `free_personal` licence has fallen outside
   its trial window.

### The two tags

Both are pushed on request; nobody opens the Actions UI.

| Tag | What happens |
|---|---|
| `schema-check-*` | **Plan only.** Lists the migrations that would be applied and, once none are pending, plans the functions. Applies nothing, ships nothing. |
| `deploy-staging-*` | **Applies** the pending migrations, then the functions, then ships the dev build to TestFlight. |

On a `schema-check-*` tag with migrations still pending, the *function* plan is skipped rather
than run: the canonical functions must never be planned against a database that is behind them,
and failing a "look" action for correctly reporting a state that a "ship" action would have
fixed tells nobody anything. The migration plan above it has already named every pending file.

They are separate prefixes because the deploy is coupled to the schema job: a failed apply
blocks the ship. Without a plan-only prefix, "just checking what this would do" would archive,
sign and upload a build as a side effect — and would ship an app enforcing a licence against a
database that may not have had the migration applied yet.

To run either script by hand against a database you hold a connection string for:

```sh
TARGET_DB_URL='postgres://…' DRY_RUN=1 scripts/apply-migrations.sh         # plan only
TARGET_DB_URL='postgres://…'           scripts/apply-migrations.sh         # apply
TARGET_DB_URL='postgres://…' DRY_RUN=1 scripts/apply-schema-functions.sh   # plan only
TARGET_DB_URL='postgres://…'           scripts/apply-schema-functions.sh   # apply
```

Neither has a default connection and neither will guess one.

## Never run `supabase db push` or `supabase link`

**Do not run `supabase db push`, `supabase link`, or the Supabase MCP `merge_branch` /
`rebase_branch` / `reset_branch` tools against staging or production.** These are live wires.

`db push` compares `supabase/migrations/` against `supabase_migrations.schema_migrations` and
applies everything it believes is outstanding. On these projects that ledger does **not** hold
filename ordinals — the migrations were relayed by hand, so `version` holds a relay timestamp
like `20260730070529`, and `name` sometimes carries an ordinal that disagrees with git's
(fourteen do, because [ADR-0043](../docs/adr/) renumbered the out-of-band streaming block into
a reserved gap when homing it). The CLI would therefore see almost the entire history as
unapplied and **replay ~99 migrations into a live database**.

**[`scripts/apply-migrations.sh`](../scripts/apply-migrations.sh) is not a re-implementation of
`db push`, and the difference is the whole reason it exists.** `db push` keys on `version`,
which on these projects means comparing a filename ordinal against a hand-relay timestamp —
that is the mismatch that would replay ~99 migrations. The applier keys on `name`, through the
same two-pass matcher the function apply uses, which is the only column that survives the mixed
history. It never rewrites, deletes or reconciles an existing ledger row, and it only ever
compares in one direction (git → ledger), so the eight ledger rows with no git file are left
exactly alone.

`supabase link` is the step that points the CLI at a remote project in the first place, which is
what makes the above a single keystroke away.

Staging is additionally a **non-persistent preview branch of production**, so `merge_branch`
would push staging's state *into production*.

`supabase db reset` is also unusable here: it dies on the duplicate `0065` ordinal, and it
re-seeds cluster globals, wiping the role grant migration `0072` depends on.

## Schema ↔ data-model.md mapping

The data model uses camelCase entity and field names; Postgres folds unquoted
identifiers to lowercase, so columns are snake_case. Table names are singular,
matching the spec's entity names.

| data-model.md entity | §  | Table | Notable columns (spec → SQL) |
|----------------------|----|-------|------------------------------|
| Account | 3.1 | `account` | `authProvider`→`auth_provider`, `authRef`→`auth_ref`, `identityPublicKey`→`identity_public_key` (bytea), `licenceState`→`licence_state` |
| Person | 3.1 | `person` | `displayName`→`display_name`, `isSelf`→`is_self`, `ageBand`→`age_band` |
| Guardianship | 3.2 | `guardianship` | `role` (`primary`/`co`); one primary per person (partial unique index) |
| Click | 3.1 | `click` | `name`, `category` (`family`/`school`/`peer`) |
| Membership | 3.1, 3.3 | `membership` | `canCapture`→`can_capture`, `isAdmin`→`is_admin`, `state` |
| OptIn | 3.1, 3.3 | `optin` | `state`, `optedInAt`→`opted_in_at`, `consent_ref`; roster = approved opt-ins |
| Embedding | 4.2 | `embedding` | `templateIndex`→`template_index` (0..5), `ciphertext` (bytea), `modelVersion`→`model_version` |
| GroupKeyVersion | 4.2 | `group_key_version` | `version`, `createdAt`→`created_at` |
| ContentKeyWrap | 4.2 | `content_key_wrap` | `wrappedUnder`→`wrapped_under` (`vault_key`/`group_key`), `wrappedContentKey`→`wrapped_content_key` (bytea), group-key ref |
| GroupKeyWrap | 4.2 | `group_key_wrap` | `wrappedGroupKey`→`wrapped_group_key` (bytea), belongs to a version, received by an account |
| Premises | 5.1 | `premises` | `kind` (`permanent`/`event`), `polygon` (GeoJSON jsonb), `start_at`/`end_at` |
| EventExclusion | 5.2 | `event_exclusion` | Person↔Premises opt-out |
| Subscription | 6.1 | `subscription` | `provider` (`apple_iap`/`web`/`invoice`), `externalRef`→`external_ref`, `paidSeatCount`→`paid_seat_count`, `tier`, `renewsAt`→`renews_at`, `trialEndsAt`→`trial_ends_at` |
| Licence | 6.1 | `licence` | `kind` (`free_personal`/`paid`), `owner_id`, `assignee_id` |

### Constraints intentionally deferred to the RPC layer (2b)

Some rules in the spec are cross-table or category-aware and cannot be a simple
column CHECK. They are documented at the relevant table and enforced in the RPCs:

- **`canCapture` only with an applicable licence** (§6.1, ADR-0042 / ADR-0055) —
  `free_personal` is the SIGNUP TRIAL: it applies to any Click while
  `_signup_trial_window()` from its `created_at` is still open, and to no Click
  once that window closes. There is no permanent free capture right. `paid` +
  `photographer` applies to any Click; `paid` + `streaming` applies to no Click
  at all — it is a receive seat, and treating it as a capture licence would sell
  the R99 role for R49. Cross-table + product-aware → enforced in
  `propose_capture`/`accept_capture` (§7.4) via `_licence_applies_to_click`.
- **`EventExclusion` may reference only an event-kind premises** (§5.2) —
  requires a cross-row check against `premises.kind` → enforced in
  `event_exclude_person` (§7.5).
- **"At least one primary guardian per person"** — the DB enforces *at most one*
  (partial unique index); the RPC layer guarantees *at least one* because
  `create_person` always mints the caller's primary guardianship (§7.3).

## Migration files

**Out-of-band applies:** `0070_get_my_clicks_hub_revision.sql` was patched on staging
(2026-07-05) with `extensions.digest(...)` before the repo migration landed — see the
STAGING NOTE in that file. Do not run destructive `schema_migrations` reconciliation;
fresh projects apply the committed file in order.

**Streaming control-plane homed (2026-07-13):** the Slice-C/D streaming relay
(`0039`–`0051`) was applied out-of-band to staging and is now homed into this replay
folder verbatim, in the reserved gap, in deployed apply order — so a fresh
`supabase db reset` reproduces the deployed streaming backend. **Pure-integer versions
only:** the Supabase CLI derives a migration's version from the leading digits of the
filename, so a letter-suffixed version (`0045a`) would be silently skipped; the three
immediate follow-on companions are merged into their parents and `list_my_published_stream`
is folded into `0044`. Non-destructive: nothing was re-applied and `schema_migrations`
was not touched. See [ADR-0043](../docs/adr/0043-home-out-of-band-migrations-into-git-replay-folder.md).

| File | Implements | Tables / types |
|------|-----------|----------------|
| [`0001_enums_and_core_entities.sql`](migrations/0001_enums_and_core_entities.sql) | data-model.md §3 | enums (`auth_provider`, `age_band`, `guardianship_role`, `click_category`, `membership_state`, `optin_state`); `account`, `person`, `guardianship`, `click`, `membership`, `optin` |
| [`0002_crypto_artifact_storage.sql`](migrations/0002_crypto_artifact_storage.sql) | data-model.md §4 | enum (`wrapped_under`); `embedding`, `group_key_version`, `content_key_wrap`, `group_key_wrap` |
| [`0003_premises.sql`](migrations/0003_premises.sql) | data-model.md §5 | enum (`premises_kind`); `premises`, `event_exclusion` |
| [`0004_commercial.sql`](migrations/0004_commercial.sql) | data-model.md §6 | enums (`subscription_provider`, `licence_kind`); `subscription`, `licence` |
| [`0005_predicates.sql`](migrations/0005_predicates.sql) | data-model.md §8.2 | predicate helpers: `is_self`, `is_guardian`, `is_member`, `is_admin`, `is_licence_owner`, `is_assignee` (+ `current_account_id`) |
| [`0006_accounts_persons.sql`](migrations/0006_accounts_persons.sql) | data-model.md §7.2-§7.3 | Family 1 (account/identity) + Family 2 (person/enrolment) RPCs |
| [`0007_clicks_membership_optin.sql`](migrations/0007_clicks_membership_optin.sql) | data-model.md §7.4-§7.5 | Family 3 (click/membership) + Family 4 (opt-in/roster) RPCs; the capture-licence rule |
| [`0008_premises.sql`](migrations/0008_premises.sql) | data-model.md §7.6 | Family 5 (premises) RPCs; the event-exclusion event-kind-only rule |
| [`0009_key_distribution.sql`](migrations/0009_key_distribution.sql) | data-model.md §7.7 | Family 6 (key-distribution storage port) RPCs `[P]`; opaque bytea in/out |
| [`0010_licences_billing.sql`](migrations/0010_licences_billing.sql) | data-model.md §7.8 | Family 7 (licences/billing) RPCs |
| [`0011_approvals_audit.sql`](migrations/0011_approvals_audit.sql) | data-model.md §7.9, §7.1 | Family 8 (approvals/audit) RPCs + the `audit_log` table |
| [`0012_auth_wiring.sql`](migrations/0012_auth_wiring.sql) | data-model.md §8.4 | Auth wiring (2c): FK `account.id` → `auth.users(id)` `ON DELETE CASCADE`; drops the `gen_random_uuid()` default on `account.id` (it must equal `auth.uid()`). No RPCs, no RLS policies. |

The schema files (`0001`-`0004`) each end by enabling RLS on the tables they
create; `0011` does the same for the `audit_log` table it adds. The RPC files
(`0005`-`0011`) add **no** RLS policies — the tables stay deny-all — and grant
`EXECUTE` on each function to the `authenticated` role only (revoking it from
`public`/`anon`; internal helpers `_audit_append` and `_licence_applies_to_click`
are revoked from `authenticated` too). Every function pins `set search_path = ''`
and schema-qualifies all identifiers (no `function_search_path_mutable`).

## Naming and type conventions

- **snake_case columns**, singular table names.
- **`uuid` primary keys** with `gen_random_uuid()` defaults.
- **`timestamptz`** for all timestamps, `now()` defaults on `created_at`.
- **Opaque `bytea`** for every cryptographic field — the storage holds
  ciphertext, never plaintext keys (data-model.md §4.3).
- **Enums** for closed, stable vocabularies; **`text`** where the vocabulary is
  deliberately open or unsettled (`subscription.tier`, `licence_state`,
  `model_version`, `consent_ref`, `external_ref`).
- **GeoJSON polygons as `jsonb`**, not PostGIS geometry — point-in-polygon is
  evaluated on-device; there is no server-side geo engine in v1 (§5.1).
- **`on delete cascade`** down ownership edges (an account's memberships,
  a person's embeddings, a Click's premises, a version's wraps), so a
  hard-delete of a principal cleans up its dependent crypto artifacts.

## Assumptions where the spec was silent

Recorded inline in the migration comments and gathered here:

1. **`age_band` values** (§3.1) — the spec names the field and its purpose
   (re-enrolment cadence) but not the band labels. Chosen
   `unknown`/`infant`/`child`/`teen`/`adult` with an `unknown` default; the RPC
   layer owns the cadence semantics. Extendable via `ALTER TYPE ... ADD VALUE`.
2. **`subscription.tier`** (§6.1) — listed as a field but not enumerated (the
   model deliberately avoids "separate plan tiers"). Stored as `text` so the
   billing layer sets it from the provider with no schema change.
3. **`account.licence_state`** (§3.1) — kept as a denormalised `text` convenience
   stamp; the authoritative entitlement lives in `subscription`/`licence`.
   Nullable until the RPC layer computes it.
4. **FK from `account` to `auth.users`** — added in Phase 2c (`0012`). The link
   (`auth.uid()` → `account.id`, §8.4) is now `account.id` → `auth.users(id)`
   `ON DELETE CASCADE`, and the `gen_random_uuid()` default on `account.id` is
   dropped (the id must equal `auth.uid()`, set by `create_account`). See
   [Auth in v1](#auth-in-v1-email-magic-link).
5. **`subscription.provider` value `apple_iap`** — the spec writes the value as
   `apple_iap` (§6.1); used verbatim.

## Auth in v1 (email magic link)

v1 authentication is **Supabase email magic link only** (data-model.md §8.4).
There are no federated logins, so App Store Review Guideline 4.8 does not apply.
Inside an RPC, `auth.uid()` resolves to `account_id`.

### The v1 auth flow

1. The client calls `supabase.auth.signInWithOtp({ email })`. Supabase emails a
   magic link (a one-time link / OTP).
2. On **first** sign-in via that link, GoTrue mints the `auth.users` row for that
   email and issues a JWT whose `sub` claim is the new user's UUID.
3. The client calls **`create_account(auth_ref, identity_pubkey)`** (the explicit
   provisioning entry point). Inside it, `account.id := auth.uid()` (= the JWT
   `sub`), and the FK to `auth.users(id)` is satisfied because step 2 created that
   row. `create_account` also mints the account's `free_personal` licence and is
   idempotent, so a repeat call is a safe no-op.

There is **no auto-provision trigger** on `auth.users`: provisioning is a
deliberate client action, matching §8.4. (The auth row appearing does not, by
itself, create an `account` row.)

### What the FK guarantees (and the delete semantics)

`0012` adds `account.id` → `auth.users(id)` `ON DELETE CASCADE` and drops the
`gen_random_uuid()` default on `account.id`:

- **Every account is backed by a real auth user** — `create_account` cannot mint
  an `account` for a `sub` that has no `auth.users` row (it fails on the FK).
- **`ON DELETE CASCADE` is the right-to-erasure hard-delete path.**
  `close_account()` is a **soft** delete (stamps `closed_at`; a 30-day grace
  precedes erasure) and never touches `auth.users`, so the cascade does not fire
  during the grace window. The **hard** delete is performed by deleting the
  `auth.users` row; the cascade then removes `public.account`, which in turn
  cascades through the existing 2a ownership FKs (memberships, guardianships,
  licences, embeddings, …), cleaning up every dependent application and crypto
  artifact in one shot.

### Config that needs the Supabase dashboard for PRODUCTION (Carl's gate)

These are **dashboard / project-config** items, not migrations — they are **not**
applied here and must be set by Carl on the production project before launch:

- **Custom SMTP provider** for magic-link deliverability (the built-in email
  sender is rate-limited and not for production volume).
- **Site URL + redirect-URL allow-list** so magic links return to the app's
  deep-link / universal-link target.
- **The magic-link email template** (sender, subject, body — founder voice).

> **Dev/staging needs none of the above to test.** Supabase's built-in
> (rate-limited) email sender works out of the box, so the flow above can be
> exercised on staging without any SMTP/redirect/template configuration.

## What later phases add (2b/2c/2d)

- **2b — RPC surface (data-model.md §7) + access control (§8). _Built_ in
  migrations `0005`-`0011`.** The eight `SECURITY DEFINER` RPC families, the
  authorisation predicates (`is_self`, `is_guardian`, `is_member`, `is_admin`,
  `is_licence_owner`/`is_assignee`), server-side audit writes (`audit_log` +
  `_audit_append`), and the `EXECUTE` grants that open the RPC door. The deferred
  constraints listed above are enforced here (the capture-licence rule in
  `accept_capture`; the event-kind-only rule in `event_exclude_person`). This is
  the privacy-core layer — it gets the staging→main promotion review.

  _Advisor note:_ the `0029_authenticated_security_definer_function_executable`
  security advisor fires `WARN` on every public RPC, because the whole design is
  "deny-all tables + `EXECUTE`-only `SECURITY DEFINER` functions for
  `authenticated`" (§8.1). That is the intended posture, not a defect — the
  authorisation lives inside each function body via the §8.2 predicates. The
  advisor's remediation (revoke `EXECUTE`, or switch to `SECURITY INVOKER`) would
  break the RPC door or the RLS bypass the functions need. A future hardening
  option is to move the RPCs into a dedicated non-exposed schema (e.g. `api`) and
  expose only thin wrappers; tracked as a 2c/hardening item, not in 2b scope.
  The `function_search_path_mutable` advisor shows **zero** findings.
- **2c — auth wiring. _Built_ in migration `0012`.** The `auth.users` ↔
  `account` FK (`ON DELETE CASCADE`), the dropped `gen_random_uuid()` default on
  `account.id`, and the documented email-magic-link flow (§8.4). `auth.uid()`
  resolution inside RPCs already shipped in 2b (`create_account` sets
  `account.id := auth.uid()`). See [Auth in v1](#auth-in-v1-email-magic-link).
  The production-only dashboard config (SMTP, redirect allow-list, email
  template) is Carl's gate, listed there.
- **2d — the Storage Port adapter (Swift).** The client-side adapter that
  satisfies the protocol's abstract Storage Port by calling the family-6
  key-distribution RPCs, plus the app-domain client calls. This is where Swift
  enters.

Generated TypeScript types for the current schema live in
[`types/database.types.ts`](types/database.types.ts).
