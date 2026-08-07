-- public.fetch_stream_blob_ciphertext
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0044_stream_publish_and_delivery_gate.sql, 0073_deliver_stream_blob_sidecar.sql, 0076_flow_delivery_meter.sql, 0087_fix_flow_meter_ambiguous_blob_id.sql.
-- True-latest definition taken from 0087_fix_flow_meter_ambiguous_blob_id.sql.

-- ---------------------------------------------------------------------------
-- 0087 — Stream delivery is broken for EVERY recipient: the Flow meter's
--        ON CONFLICT names a column the function also declares as an output.
-- ---------------------------------------------------------------------------
-- SYMPTOM. A recipient opens Stream and every photo renders "Couldn't decrypt —
-- tap to retry". Retry never helps. Device-observed 2026-07-19 across two
-- accounts on two phones.
--
-- IT IS NOT A DECRYPT FAILURE. The client never gets far enough to decrypt. The
-- delivery RPC raises, the `stream-blob-url` edge function maps any error that is
-- neither SQLSTATE `P0002` (404, from `no_data_found`) nor `42501` (403) to a **400**, and the iOS client
-- maps an unrecognised status through its `default:` arm to `StreamRelayError`
-- `.notLive` — which the Stream UI words as "Couldn't decrypt". Three layers of
-- honest-but-lossy mapping turned an ambiguous SQL identifier into a crypto
-- accusation, and sent the investigation into the key hierarchy for hours.
--
-- ROOT CAUSE. 0076 added the ADR-0042 Flow delivery meter to
-- `fetch_stream_blob_ciphertext`:
--
--     insert into public.stream_delivery (blob_id, recipient_account_id, billed_bytes)
--       values (p_blob_id, v_account, coalesce(v_size, 0))
--       on conflict (blob_id, recipient_account_id) do nothing;
--
-- but that function's own signature is
-- `returns table(blob_id uuid, click_id uuid, ...)`, so `blob_id` is ALSO an
-- output parameter and therefore an in-scope plpgsql variable. In the
-- `ON CONFLICT` inference clause Postgres cannot tell the table column from the
-- variable and raises `42702 column reference "blob_id" is ambiguous`. Proven by
-- executing the RPC under the recipient's `request.jwt.claims`, not inferred.
--
-- WHY NOBODY SAW IT. The meter is skipped for your own publications
-- (`if not v_is_own`). The publisher — the only account that had been looking at
-- Stream — never runs the broken statement. Every OTHER member has been unable to
-- open a single streamed photo since 0076 deployed. The blast radius is total for
-- recipients and zero for publishers, which is exactly the shape that hides.
--
-- Corroborating state at the time of this fix: `stream_delivery` and
-- `flow_usage_period` were BOTH EMPTY despite 801 delivery attempts logged on one
-- recipient device in a single morning — the exception rolls the whole
-- transaction back every time, so the meter has never once recorded a delivery or
-- billed a byte. The Flow meter has not merely been broken, it has never worked.
--
-- THE FIX. Name the arbiter by CONSTRAINT instead of by column, so there is no
-- identifier to disambiguate. `stream_delivery_pkey` is the existing primary key
-- `(blob_id, recipient_account_id)` — the same arbiter, stated unambiguously. The
-- ON CONFLICT semantics, the `found` check that guards the debit, and the
-- once-per-recipient-per-photo contract are all unchanged.
--
-- Body is otherwise VERBATIM from 0076 (the true-latest definition — 0044 and
-- 0073 are earlier). `create or replace`, never `drop`: 0032 exists solely because
-- a drop+recreate reset a function's ACL to the PostgreSQL default and left an
-- account-provisioning entry point executable by `anon` on live staging.
-- Idempotent; safe to re-run.
-- ---------------------------------------------------------------------------

create or replace function public.fetch_stream_blob_ciphertext(p_blob_id uuid)
 returns TABLE(blob_id uuid, click_id uuid, group_key_version_id uuid, storage_path text, wrapped_blob_key_b64 text, face_regions_ciphertext_b64 text, expires_at timestamp with time zone)
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account     uuid := auth.uid();
  v_click_id    uuid;
  v_state       public.stream_blob_state;
  v_uploaded_by uuid;
  v_is_own      boolean;
  v_admits      boolean;
  v_size        bigint;
begin
  if v_account is null then
    raise exception 'fetch_stream_blob_ciphertext: no authenticated account';
  end if;

  select sb.click_id, sb.state, sb.uploaded_by, sb.size_bytes
    into v_click_id, v_state, v_uploaded_by, v_size
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    raise exception 'fetch_stream_blob_ciphertext: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  v_is_own := (v_uploaded_by = v_account);

  -- Clause 1: membership (always).
  if not public.is_member(p_click_id := v_click_id) then
    raise exception 'fetch_stream_blob_ciphertext: not a member of the blob''s click'
      using errcode = '42501';
  end if;

  -- Clause 4: liveness (always).
  if v_state <> 'live' then
    raise exception 'fetch_stream_blob_ciphertext: blob is not live (state=%)', v_state
      using errcode = '42501';
  end if;

  -- OWN BLOBS bypass the receive gates: your own publishes are always yours to fetch + decrypt.
  if not v_is_own then
    -- Clauses 3 + 5: receive_scope + standing withdrawal.
    if not public._stream_blob_deliverable_to(v_account, p_blob_id) then
      raise exception 'fetch_stream_blob_ciphertext: blob not deliverable to caller (scope/withdrawal)'
        using errcode = '42501';
    end if;

    -- Clause 2: entitlement. Read-only — this path writes NO entitlement row.
    v_admits := public._stream_entitlement_admits(v_account);
    if not v_admits then
      raise exception 'fetch_stream_blob_ciphertext: no active entitlement'
        using errcode = '42501';
    end if;

    -- THE LATENT-TRIAL BOOTSTRAP IS GONE (ADR-0042). It used to sit right here: on a
    -- recipient's FIRST receive it inserted status='trial' with trial_expires_at
    -- now() + 30 days, or promoted an existing ('none', null) row to the same thing.
    -- That started a SECOND trial clock, at first use rather than at signup, and it is
    -- the write half of the loophole whose read half _stream_entitlement_admits closed:
    -- an account on day 29 of its signup window that received one photo walked away
    -- with a fresh 30 days of free receive, so free receive ran to roughly day 59.
    -- Closing only the read arms narrowed that; it did not close it.
    --
    -- WHAT REPLACES IT: nothing, deliberately. The signup licence IS the trial now, so
    -- an account inside its window is admitted above by the licence arm and needs no
    -- stream_entitlement row to exist at all. An account outside its window must be
    -- denied — and must not have a row minted for it as a side effect of trying, which
    -- is exactly what this block did. There is one clock and licence.created_at holds
    -- it.
    --
    -- The row is still written where somebody genuinely acquires the product:
    -- sync_stream_subscription (they paid) and sponsor_stream_seat (an organisation
    -- paid for them), with _release_sponsored_receive restoring the snapshot on
    -- withdrawal. Those are deliberate grants; this was a side effect of reading.
  end if;

  -- ADR-0042 FLOW DELIVERY METER: after the five gates, immediately before the return. Count ONE delivery
  -- per recipient per photo (the stream_delivery PK), debiting the PUBLISHER (v_uploaded_by) this blob's
  -- size. Skipped on the own-blob path (viewing your own publish is not a paid delivery). A re-open finds
  -- the ledger row already present -> not FOUND -> no second debit. fetch_for_reblur carries NO meter (a
  -- privacy op starts no paid clock).
  if not v_is_own then
    -- 0087: arbiter named by CONSTRAINT, not by column. `on conflict (blob_id, ...)` was ambiguous
    -- against this function's own `blob_id` OUT parameter and raised 42702 on EVERY recipient
    -- delivery. Same arbiter (stream_delivery_pkey IS (blob_id, recipient_account_id)), no identifier
    -- to resolve. Do NOT "simplify" this back to a column list.
    insert into public.stream_delivery (blob_id, recipient_account_id, billed_bytes)
      values (p_blob_id, v_account, coalesce(v_size, 0))
      on conflict on constraint stream_delivery_pkey do nothing;
    if found then
      perform public._flow_debit(v_uploaded_by, coalesce(v_size, 0));
    end if;
  end if;

  return query
  select sb.id, sb.click_id, sb.group_key_version_id, sb.storage_path,
         encode(sb.wrapped_blob_key, 'base64'),
         encode(sb.face_regions_ciphertext, 'base64'),
         sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Restore the exact prior ACL: EXECUTE for authenticated + service_role; PUBLIC/anon revoked.
-- (DROP+CREATE re-introduces the default PUBLIC grant; strip it to avoid loosening the posture.)
grant execute on function public.fetch_stream_blob_ciphertext(uuid) to authenticated, service_role;
revoke execute on function public.fetch_stream_blob_ciphertext(uuid) from public;
revoke execute on function public.fetch_stream_blob_ciphertext(uuid) from anon;
