-- public._shred_outbox_wrap
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0093_outbox_wrap_crypto_shred.sql.
-- True-latest definition taken from 0093_outbox_wrap_crypto_shred.sql.

-- 0093_outbox_wrap_crypto_shred.sql
--
-- AN17/SB2: make Stream crypto-shred TOTAL across the notification outbox.
--
-- THE BUG
--   stream_notification_delivery (the APNs outbox for Stream pokes) keeps a SECOND copy of the
--   per-blob wrapped key (wrapped_blob_key_b64) plus its storage_path per enqueued poke
--   (migration 0065). The crypto-shred that nulls stream_blob.wrapped_blob_key NEVER touched
--   these outbox copies — no shred step, no cleanup job, no cascade (the FK on delete cascade
--   only fires on a row DELETE; shred is an UPDATE that nulls). So:
--     - Migrations 0074/0075's promise "unrecoverable the instant the wrap is gone" was FALSE:
--       stream_blob.wrapped_blob_key was NOT the sole persistence of the wrap.
--     - A poke CLAIMED AFTER the shred still dispatched signed_url + the wrap to devices — the
--       blob was re-deliverable from the outbox copy even after the user believed it destroyed.
--
-- THE FIX (Carl's rule: shred must be total)
--   1. Every path that nulls stream_blob.wrapped_blob_key now nulls the outbox copy in the SAME
--      transaction, via the new shared helper public._shred_outbox_wrap(blob_id). It nulls
--      wrapped_blob_key_b64 AND storage_path on EVERY outbox row for the blob (pending + sent
--      history), because storage_path alone lets a holder mint a fresh signed_url to the
--      ciphertext. Callers: _shred_blob_object (retract / admin-retract / TTL-expiry) and
--      republish_stream_blob (supersede).
--   2. claim_stream_notification_deliveries gains a FAIL-CLOSED guard: a delivery whose blob's
--      wrapped_blob_key is null is NOT claimed — left unclaimed, never dispatched. The blob-side
--      wrap is the single source of truth for "is this blob still openable"; the outbox copy is
--      treated as untrusted after shred.
--   3. A one-shot backfill (section 5) nulls the wrap + storage_path on outbox rows whose blob
--      is ALREADY shredded/superseded, closing the historical leak.
--
-- WHY THE FULL BODIES ARE RESTATED HERE (ADR-0050 / precedent 0090)
--   Function bodies canonically live in supabase/schema/functions/<name>.sql, edited in place
--   so git diffs them. This migration restates the three changed bodies VERBATIM from those
--   canonical files so that (a) the migration ledger records the change, and (b)
--   `sql_functions.py extract` resolves the corrected body from here as true-latest and stays
--      in sync with the canonical files. The canonical files are re-applied on every deploy
--      (CI + seed, after migrations); the two are kept byte-identical. This mirrors how 0090
--      restated the live-activity burst-hygiene bodies.
--
-- ROW DELETION (intentionally NOT done)
--   Sent-history outbox rows are NOT deleted. The outbox table has no retention/TTL column of
--   its own (only the blob's expires_at, which the outbox row does not carry), so an age-gated
--   purge would be a guess. Fail-closed per the brief: shredding the wrap (nulling) is safe;
--   deleting rows is not without a retention policy. Nulling the secret material is sufficient
--   to close the re-delivery hole. A retention policy for stale sent/failed outbox rows is
--   flagged as a separate follow-up.

-- ===========================================================================
-- 1. public._shred_outbox_wrap — NEW shared helper. Single owner of the outbox
--    half of every crypto-shred. Canonical: supabase/schema/functions/_shred_outbox_wrap.sql.
-- ===========================================================================
create or replace function public._shred_outbox_wrap(p_blob_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  -- Null BOTH the wrap copy and its storage path on every outbox row for this blob, regardless
  -- of state. The 'sent'/'failed' history rows are retained (no row deletion without a
  -- retention policy — fail-closed per AN17/SB2 brief); only the secret material is destroyed.
  update public.stream_notification_delivery
     set wrapped_blob_key_b64 = null,
         storage_path         = null,
         updated_at           = now()
   where blob_id = p_blob_id
     and (wrapped_blob_key_b64 is not null or storage_path is not null);
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._shred_outbox_wrap(uuid) from public;
revoke all on function public._shred_outbox_wrap(uuid) from anon;
revoke all on function public._shred_outbox_wrap(uuid) from authenticated;
