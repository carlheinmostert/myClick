# myClick — Supabase backend

## Table of Contents

1. [What this is](#what-this-is)
2. [The deny-all-RLS + RPC-door model](#the-deny-all-rls--rpc-door-model)
3. [Project and how migrations are applied](#project-and-how-migrations-are-applied)
4. [Schema ↔ data-model.md mapping](#schema--data-modelmd-mapping)
5. [Migration files](#migration-files)
6. [Naming and type conventions](#naming-and-type-conventions)
7. [Assumptions where the spec was silent](#assumptions-where-the-spec-was-silent)
8. [What later phases add (2b/2c/2d)](#what-later-phases-add-2b2c2d)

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
sensible SQL files. They were applied to the remote project as **named
migrations** via the Supabase MCP `apply_migration` tool (recorded in the
project's migration history), each named after its file (e.g.
`enums_and_core_entities`). The remote `public` schema was confirmed **empty**
before the first apply.

To re-apply from scratch against a fresh project (e.g. local stack via
`supabase db reset`, or a new remote), run the files in numeric order:
`0001` → `0002` → `0003` → `0004`. Order matters — later files reference tables
and types created by earlier ones.

After applying, two advisor checks are run (`get_advisors` for `security` and
`performance`); the security advisors must confirm RLS is enabled on every table
with no exposed-table warnings.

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

- **`canCapture` only with an applicable licence** (§6.1) — `free_personal` is
  valid only for the family Click, `paid` for any Click. Cross-table +
  Click-category-aware → enforced in `propose_capture`/`accept_capture` (§7.4).
- **`EventExclusion` may reference only an event-kind premises** (§5.2) —
  requires a cross-row check against `premises.kind` → enforced in
  `event_exclude_person` (§7.5).
- **"At least one primary guardian per person"** — the DB enforces *at most one*
  (partial unique index); the RPC layer guarantees *at least one* because
  `create_person` always mints the caller's primary guardianship (§7.3).

## Migration files

| File | Implements | Tables / types |
|------|-----------|----------------|
| [`0001_enums_and_core_entities.sql`](migrations/0001_enums_and_core_entities.sql) | data-model.md §3 | enums (`auth_provider`, `age_band`, `guardianship_role`, `click_category`, `membership_state`, `optin_state`); `account`, `person`, `guardianship`, `click`, `membership`, `optin` |
| [`0002_crypto_artifact_storage.sql`](migrations/0002_crypto_artifact_storage.sql) | data-model.md §4 | enum (`wrapped_under`); `embedding`, `group_key_version`, `content_key_wrap`, `group_key_wrap` |
| [`0003_premises.sql`](migrations/0003_premises.sql) | data-model.md §5 | enum (`premises_kind`); `premises`, `event_exclusion` |
| [`0004_commercial.sql`](migrations/0004_commercial.sql) | data-model.md §6 | enums (`subscription_provider`, `licence_kind`); `subscription`, `licence` |

Every file ends by enabling RLS on each table it creates.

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
4. **No FK from `account` to `auth.users`** — auth wiring is Phase 2c; the link
   (`auth.uid()` → `account.id`, §8.4) is added then.
5. **`subscription.provider` value `apple_iap`** — the spec writes the value as
   `apple_iap` (§6.1); used verbatim.

## What later phases add (2b/2c/2d)

- **2b — RPC surface (data-model.md §7) + access control (§8).** The eight
  `SECURITY DEFINER` RPC families, the authorisation predicates
  (`is_self`, `is_guardian`, `is_member`, `is_admin`, `is_licence_owner`/
  `is_assignee`), server-side audit writes, and the `EXECUTE` grants that open
  the RPC door. The deferred constraints listed above are enforced here. This is
  the privacy-core layer — it gets the staging→main promotion review.
- **2c — auth wiring.** Supabase email magic-link auth, the `auth.users` ↔
  `account` link, and `auth.uid()` resolution inside RPCs (§8.4).
- **2d — the Storage Port adapter (Swift).** The client-side adapter that
  satisfies the protocol's abstract Storage Port by calling the family-6
  key-distribution RPCs, plus the app-domain client calls. This is where Swift
  enters.

Generated TypeScript types for the current schema live in
[`types/database.types.ts`](types/database.types.ts).
