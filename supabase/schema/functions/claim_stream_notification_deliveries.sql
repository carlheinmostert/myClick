-- public.claim_stream_notification_deliveries
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0065_stream_notification_delivery.sql, 0068_live_activity_push_tokens.sql, 0093_outbox_wrap_crypto_shred.sql.
-- True-latest definition taken from 0093_outbox_wrap_crypto_shred.sql.

create or replace function public.claim_stream_notification_deliveries(p_limit integer default 50)
returns table (
    delivery_id            uuid,
    target_account_id      uuid,
    token_hex              text,
    environment            text,
    bundle_id              text,
    blob_id                uuid,
    click_id               uuid,
    group_key_version_id   uuid,
    storage_path           text,
    wrapped_blob_key_b64   text,
    recent_count           integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select d.id
          from public.stream_notification_delivery d
          join public.stream_blob sb on sb.id = d.blob_id
         where (
                (d.state = 'pending' and d.available_at <= now())
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
           -- AN17/SB2 FAIL-CLOSED GUARD: never claim a delivery whose blob's wrap is gone.
           -- The outbox keeps its own copy of wrapped_blob_key_b64, but that copy is STALE once
           -- the blob is shredded/superseded — _shred_outbox_wrap nulls it in the same txn, yet
           -- a claim that raced just ahead of the shred, or a row whose outbox copy was missed,
           -- must not dispatch signed_url + a dead wrap. The wrap on stream_blob is the SINGLE
           -- source of truth for "is this blob still openable". If it is null, leave the outbox
           -- row unclaimed (it is not destroyed — a retention pass owns row deletion) rather
           -- than re-deliver a destroyed blob. Fail-closed: no wrap, no dispatch.
           and sb.wrapped_blob_key is not null
         order by d.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.stream_notification_delivery d
           set state = 'sending',
               locked_at = now(),
               attempt_count = d.attempt_count + 1,
               updated_at = now()
          from claimed
         where d.id = claimed.id
         returning d.id,
                   d.target_account_id,
                   d.push_token_id,
                   d.blob_id,
                   d.click_id,
                   d.group_key_version_id,
                   d.storage_path,
                   d.wrapped_blob_key_b64,
                   d.recent_count
    )
    select u.id,
           u.target_account_id,
           pt.token_hex,
           pt.environment,
           pt.bundle_id,
           u.blob_id,
           u.click_id,
           u.group_key_version_id,
           u.storage_path,
           u.wrapped_blob_key_b64,
           u.recent_count
      from updated u
      join public.push_token pt on pt.id = u.push_token_id
     order by u.id;
end;
$$;

comment on function public.claim_stream_notification_deliveries(integer) is
    'Service-role RPC for send-stream-notifications. Claims pending Stream poke deliveries and returns routing plus opaque blob metadata. signed_url is minted by the edge function at dispatch. AN17/SB2: fail-closed — a delivery whose blob''s wrapped_blob_key is null is never claimed (the blob is shredded/superseded; the outbox copy is untrusted).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.claim_stream_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_stream_notification_deliveries(integer) to service_role;
