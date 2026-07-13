# Streaming SQL control-plane — recovered from deployed staging

## Contents

1. [What this is](#what-this-is)
2. [Critical: this is NOT reconciled with `supabase/migrations/`](#critical-this-is-not-reconciled-with-supabasemigrations)
3. [X69 coordination — the edge function is deliberately absent](#x69-coordination--the-edge-function-is-deliberately-absent)
4. [How this folder was produced](#how-this-folder-was-produced)

---

## What this is

This folder is the **streaming SQL control-plane** (the Slice 6 / streaming-relay
RPCs, tables, storage buckets, entitlement/consent dials, rotation re-seal, TTL
shred job, etc.) **recovered from the deployed Supabase staging branch
`gjwsgizrruxhviuffhqj`**.

These migrations were **applied out-of-band** directly against the staging
database and were **missing from git**. This folder homes them so the deployed
backend has a source-of-record in the repo.

- **20 `.sql` files.**
- **Each filename is the DB's applied `schema_migrations.version`** (the leading
  timestamp), followed by the migration's original descriptive name — exactly as
  the row is recorded in `supabase_migrations.schema_migrations` on staging.
- **Each file's SQL is `array_to_string(statements, ';')`** — the `statements`
  array of that `schema_migrations` row, rejoined with semicolons. It is the
  applied text as the DB recorded it, not a hand-edited migration.

## Critical: this is NOT reconciled with `supabase/migrations/`

Git's `supabase/migrations/` and the staging database use **divergent numbering
for overlapping objects.** This is not a cosmetic difference — the two histories
have drifted apart:

- The same object is numbered differently in each history. For example, git has
  `supabase/migrations/0052_streaming_click_settings.sql`, while the staging DB
  recorded the same object under version `20260627071259_streaming_click_settings`.
- The DB's entire `20260625*` batch (files `0032_streaming_consent_dials` through
  `0051_authorize_stream_upload` in this folder) is **absent from git's
  `supabase/migrations/`**.

Because of this, **the two are NOT reconciled**, and a `supabase db push` from
git's `migrations/` would very likely conflict with what is already applied on
staging.

**This folder is a CAPTURE-OF-RECORD ONLY.** It is deliberately kept **out of the
apply sequence** — it is not wired into `supabase/migrations/`, it is not meant to
be `db push`-ed, and it is not a migration you run. It exists so the deployed
streaming backend is auditable and recoverable from git.

**Reconciling the two histories is an owed, careful follow-up — it is NOT done
here.** Merging these into the real migration sequence (or otherwise squaring the
DB's applied history with git) needs deliberate work against both staging and
prod; do not attempt it as a side effect of consuming this folder.

## X69 coordination — the edge function is deliberately absent

The streaming relay's `stream-blob-url` **edge function is owned by workline
X69** (branch `feat/rats-and-mice`). X69 already homed the **canonical `v7`** of
that function — the version with the **deliver-sidecar fix** (it attaches the
face-regions sidecar on deliver) plus its companion migration
`0073_deliver_stream_blob_sidecar`.

**This recovery deliberately does NOT home the edge function.** An earlier copy in
this worktree was a stale **`v6`** baseline; homing it here would have created a
competing copy and clobbered X69's newer work, so it was dropped.

If/when the edge function is migrated (e.g. an R2 storage migration), **build on
X69's `v7`** — keep the sidecar-on-deliver attach. Do **not** start from the `v6`
baseline.
