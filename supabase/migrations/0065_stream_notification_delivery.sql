-- 0065_stream_notification_delivery.sql
--
-- Backend APNs delivery path for Stream publish pokes (PROTOCOL.md §12, ADR-0030).
--
-- Privacy posture: the outbox stores Apple routing tokens plus opaque blob routing
-- metadata (blob_id, click_id, group_key_version_id, wrapped_blob_key_b64,
-- storage_path, recent_count). Signed URLs are minted at dispatch time in the
-- send-stream-notifications edge function — never persisted here. No names,
-- photos, biometrics, or decrypted content enter APNs payloads from the server.

create table if not exists public.stream_notification_delivery (
    id                     uuid primary key default gen_random_uuid(),
    push_token_id          uuid not null references public.push_token (id) on delete cascade,
    target_account_id      uuid not null references public.account (id) on delete cascade,
    blob_id                uuid not null references public.stream_blob (id) on delete cascade,
    click_id               uuid not null references public.click (id) on delete cascade,
    group_key_version_id   uuid not null references public.group_key_version (id),
    storage_path           text not null,
    wrapped_blob_key_b64   text not null,
    recent_count           integer not null default 1,
    state                  text not null default 'pending',
    attempt_count          integer not null default 0,
    available_at           timestamptz not null default now(),
    locked_at              timestamptz,
    sent_at                timestamptz,
    last_error             text,
    created_at             timestamptz not null default now(),
    updated_at             timestamptz not null default now(),
    constraint stream_notification_delivery_state_check
        check (state in ('pending', 'sending', 'sent', 'failed')),
    constraint stream_notification_delivery_recent_count_check
        check (recent_count >= 1)
);

alter table public.stream_notification_delivery enable row level security;

create index if not exists stream_notification_delivery_pending_idx
    on public.stream_notification_delivery (state, available_at, created_at)
    where state = 'pending';

create index if not exists stream_notification_delivery_token_idx
    on public.stream_notification_delivery (push_token_id);

create index if not exists stream_notification_delivery_target_idx
    on public.stream_notification_delivery (target_account_id);

create index if not exists stream_notification_delivery_blob_idx
    on public.stream_notification_delivery (blob_id);

-- One live delivery per device per blob; sent/failed history is retained.
create unique index if not exists stream_notification_delivery_live_unique
    on public.stream_notification_delivery (push_token_id, blob_id)
    where state in ('pending', 'sending');

comment on table public.stream_notification_delivery is
    'APNs outbox for Stream publish pokes. Stores routing tokens and opaque blob metadata only; signed_url is minted at dispatch. No readable names/photos/biometrics/content.';

-- ---------------------------------------------------------------------------
-- Per-member Stream push poke preference (orthogonal to receive_scope).
--
-- receive_scope (0052) controls in-app stream filtering: off | mine | all.
-- stream_notifications_enabled controls APNs pokes only. Enqueue requires BOTH
-- receive_scope <> 'off' AND stream_notifications_enabled = true. A member with
-- receive_scope = 'mine'|'all' but stream_notifications_enabled = false still
-- receives in-app stream content but no push pokes. Default true: on when the
-- member is stream-eligible; members opt out via set_stream_notifications_enabled.
-- ---------------------------------------------------------------------------
alter table public.membership
    add column if not exists stream_notifications_enabled boolean not null default true;

comment on column public.membership.stream_notifications_enabled is
    'Per-member APNs poke preference for Stream publishes (migration 0065). Orthogonal to receive_scope: receive_scope gates in-app stream delivery; this column gates push pokes only. Default true; set by the member via set_stream_notifications_enabled.';

create or replace function public.set_stream_notifications_enabled(
    p_click_id uuid,
    p_enabled  boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_updated    integer;
begin
    if v_account_id is null then
        raise exception 'set_stream_notifications_enabled: no authenticated principal';
    end if;
    if p_click_id is null or p_enabled is null then
        raise exception 'set_stream_notifications_enabled: click_id and enabled are both required'
            using errcode = '23502';
    end if;

    update public.membership
       set stream_notifications_enabled = p_enabled
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active';

    get diagnostics v_updated = row_count;
    if v_updated = 0 then
        raise exception 'set_stream_notifications_enabled: caller is not an active member of %', p_click_id
            using errcode = '42501';
    end if;
end;
$$;

comment on function public.set_stream_notifications_enabled(uuid, boolean) is
    'Caller-scoped: a member toggles their OWN Stream push poke preference for a Click. Does not change receive_scope or another member''s row.';

-- ---------------------------------------------------------------------------
-- list_click_members — ALSO return stream_notifications_enabled (member-gated read).
--
-- Based on the LATEST list_click_members (migration 0058). The ONLY change: add
-- stream_notifications_enabled so the member-list surface can show the viewer's own
-- push-poke toggle. is_member-gated INSIDE the query (unchanged): a non-member gets
-- an empty result. The return type changes, so the old function is dropped first.
-- ---------------------------------------------------------------------------
drop function if exists public.list_click_members(uuid);

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id                   uuid,
    is_admin                     boolean,
    can_capture                  boolean,
    member_name_ciphertext       text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version          integer,
    receive_scope                public.receive_scope,
    capture_request_state        text,     -- none | requested | approved | declined (ADR-0025)
    stream_notifications_enabled boolean   -- (0065) per-member APNs poke preference
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope,
           m.capture_request_state,
           m.stream_notifications_enabled
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture, receive_scope, capture_request_state, stream_notifications_enabled) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. capture_request_state (none|requested|approved|declined) exposes the photographer request-and-approve status. stream_notifications_enabled (0065) is the member''s own APNs poke preference for Stream publishes. is_member-gated inside the query: a non-member gets an empty result.';

-- ---------------------------------------------------------------------------
-- Recipient gate: prefer the full five-clause helper when Slice D is present;
-- otherwise fall back to a documented stub matching ADR-0030 intent.
-- ---------------------------------------------------------------------------
do $$
begin
    if to_regprocedure('public._stream_blob_deliverable_to(uuid,uuid)') is not null then
        execute $fn$
create or replace function public._stream_notification_recipient_eligible(
    p_account_id uuid,
    p_blob_id    uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $body$
begin
    if to_regprocedure('public._stream_entitlement_admits(uuid)') is not null then
        if not public._stream_entitlement_admits(p_account_id) then
            return false;
        end if;
    end if;

    if not exists (
        select 1
          from public.membership m
          join public.stream_blob sb on sb.click_id = m.click_id
         where sb.id = p_blob_id
           and m.account_id = p_account_id
           and m.state = 'active'
           and m.stream_notifications_enabled
    ) then
        return false;
    end if;

    return public._stream_blob_deliverable_to(p_account_id, p_blob_id);
end;
$body$;
        $fn$;
    else
        execute $fn$
create or replace function public._stream_notification_recipient_eligible(
    p_account_id uuid,
    p_blob_id    uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $body$
declare
    v_click_id uuid;
begin
    -- TODO(staging): replace stub with _stream_blob_deliverable_to once Slice D
    -- stream migrations are applied. Stub implements ADR-0030 intent: active member
    -- with receive_scope <> off, stream_notifications_enabled, for a live blob.
    select sb.click_id into v_click_id
      from public.stream_blob sb
     where sb.id = p_blob_id
       and sb.state = 'live';

    if v_click_id is null then
        return false;
    end if;

    return exists (
        select 1
          from public.membership m
         where m.click_id = v_click_id
           and m.account_id = p_account_id
           and m.state = 'active'
           and m.receive_scope <> 'off'
           and m.stream_notifications_enabled
    );
end;
$body$;
        $fn$;
    end if;
end $$;

comment on function public._stream_notification_recipient_eligible(uuid, uuid) is
    'Internal helper: evaluates whether an account should receive a Stream poke for a blob. Uses _stream_blob_deliverable_to when present; otherwise a documented stub.';

create or replace function public._enqueue_stream_notifications(p_blob_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_blob            public.stream_blob%rowtype;
    v_recent_count    integer;
    v_count           integer := 0;
begin
    select * into v_blob
      from public.stream_blob sb
     where sb.id = p_blob_id;

    if v_blob.id is null then
        raise exception '_enqueue_stream_notifications: blob % not found', p_blob_id;
    end if;

    if v_blob.state <> 'live' then
        return 0;
    end if;

    select greatest(count(*)::integer, 1) into v_recent_count
      from public.stream_blob sb
     where sb.click_id = v_blob.click_id
       and sb.state = 'live'
       and sb.uploaded_at >= now() - interval '5 minutes';

    insert into public.stream_notification_delivery (
        push_token_id,
        target_account_id,
        blob_id,
        click_id,
        group_key_version_id,
        storage_path,
        wrapped_blob_key_b64,
        recent_count
    )
    select pt.id,
           m.account_id,
           v_blob.id,
           v_blob.click_id,
           v_blob.group_key_version_id,
           v_blob.storage_path,
           encode(v_blob.wrapped_blob_key, 'base64'),
           v_recent_count
      from public.membership m
      join public.push_token pt on pt.account_id = m.account_id
     where m.click_id = v_blob.click_id
       and m.state = 'active'
       and m.receive_scope <> 'off'
       and m.stream_notifications_enabled
       and m.account_id <> v_blob.uploaded_by
       and public._stream_notification_recipient_eligible(m.account_id, p_blob_id)
    on conflict (push_token_id, blob_id)
        where state in ('pending', 'sending')
    do update set
        recent_count = excluded.recent_count,
        available_at = now(),
        updated_at = now(),
        last_error = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_stream_notifications(uuid) is
    'Internal helper: enqueues content-light Stream poke deliveries for eligible recipients with registered push tokens. Uses the full delivery gate when _stream_blob_deliverable_to exists.';

drop function if exists public.claim_stream_notification_deliveries(integer);

create or replace function public.claim_stream_notification_deliveries(p_limit integer default 50)
returns table (
    delivery_id            uuid,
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
         where (
                (d.state = 'pending' and d.available_at <= now())
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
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
                   d.push_token_id,
                   d.blob_id,
                   d.click_id,
                   d.group_key_version_id,
                   d.storage_path,
                   d.wrapped_blob_key_b64,
                   d.recent_count
    )
    select u.id,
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
    'Service-role RPC for send-stream-notifications. Claims pending Stream poke deliveries and returns APNs routing plus opaque blob metadata. signed_url is minted by the edge function at dispatch.';

drop function if exists public.mark_stream_notification_delivery(uuid, text, text);

create or replace function public.mark_stream_notification_delivery(
    p_delivery_id uuid,
    p_state       text,
    p_error       text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_stream_notification_delivery: unsupported state %', p_state;
    end if;

    update public.stream_notification_delivery
       set state = case
               when p_state = 'pending' and attempt_count >= 5 then 'failed'
               else p_state
           end,
           sent_at = case when p_state = 'sent' then now() else sent_at end,
           locked_at = null,
           last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           available_at = case
               when p_state = 'pending' and attempt_count < 5 then
                   now() + (least(60, 5 * greatest(attempt_count, 1)) * interval '1 minute')
               else available_at
           end,
           updated_at = now()
     where id = p_delivery_id
       and state = 'sending'
     returning state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_stream_notification_delivery(uuid, text, text) is
    'Service-role RPC for the Stream poke sender to mark a claimed delivery sent, failed, or pending for bounded retry.';

-- publish_stream_blob overlay: enqueue pokes only on a NEW publish insert.
-- Idempotent retries return the existing blob id before INSERT and never reach here.
create or replace function public.publish_stream_blob(
    p_click_id                      uuid,
    p_expected_group_key_version_id uuid,
    p_storage_path                  text,
    p_wrapped_blob_key_b64          text,
    p_face_regions_ciphertext_b64   text,
    p_subject_person_ids            uuid[],
    p_publish_batch_id              uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account       uuid := auth.uid();
    v_can_capture   boolean;
    v_current_gkv   uuid;
    v_epoch         int;
    v_ttl_days      int;
    v_blob_id       uuid;
    v_pid           uuid;
begin
    if v_account is null then
        raise exception 'publish_stream_blob: no authenticated account';
    end if;

    select m.can_capture into v_can_capture
      from public.membership m
     where m.click_id = p_click_id
       and m.account_id = v_account
       and m.state = 'active';

    if v_can_capture is null then
        raise exception 'publish_stream_blob: caller is not an active member of click %', p_click_id
            using errcode = '42501';
    end if;
    if not v_can_capture then
        raise exception 'publish_stream_blob: caller lacks can_capture in click %', p_click_id
            using errcode = '42501';
    end if;

    if p_publish_batch_id is not null then
        select sb.id into v_blob_id
          from public.stream_blob sb
         where sb.publish_batch_id = p_publish_batch_id
           and sb.click_id = p_click_id;
        if v_blob_id is not null then
            return v_blob_id;
        end if;
    end if;

    select gkv.id into v_current_gkv
      from public.group_key_version gkv
     where gkv.click_id = p_click_id
     order by gkv.version desc
     limit 1;

    if v_current_gkv is null then
        raise exception 'publish_stream_blob: click % has no group key version', p_click_id;
    end if;
    if p_expected_group_key_version_id is distinct from v_current_gkv then
        raise exception 'publish_stream_blob: expected group key version % is not current (%); re-sync and re-wrap',
            p_expected_group_key_version_id, v_current_gkv
            using errcode = '40001';
    end if;

    select coalesce(cde.epoch, 0) into v_epoch
      from public.click c
      left join public.click_distribution_epoch cde on cde.click_id = c.id
     where c.id = p_click_id;

    select c.stream_ttl_days into v_ttl_days
      from public.click c
     where c.id = p_click_id;

    insert into public.stream_blob (
        click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, publish_batch_id
    ) values (
        p_click_id,
        v_current_gkv,
        v_account,
        now(),
        now() + make_interval(days => coalesce(v_ttl_days, 30)),
        p_storage_path,
        decode(p_wrapped_blob_key_b64, 'base64'),
        decode(p_face_regions_ciphertext_b64, 'base64'),
        v_epoch,
        0,
        'live',
        p_publish_batch_id
    )
    returning id into v_blob_id;

    if p_subject_person_ids is not null then
        foreach v_pid in array p_subject_person_ids loop
            insert into public.stream_blob_subject (blob_id, person_id)
            values (v_blob_id, v_pid)
            on conflict (blob_id, person_id) do nothing;
        end loop;
    end if;

    perform public._enqueue_stream_notifications(v_blob_id);

    return v_blob_id;
end;
$$;

comment on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid) is
    'PROTOCOL.md §11.2 / §11.9 — publishes a shared-copy stream blob; on a NEW insert enqueues content-light Stream poke deliveries for eligible recipients. Idempotent retries return the existing blob without re-enqueueing.';

revoke execute on function public._stream_notification_recipient_eligible(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._enqueue_stream_notifications(uuid) from public, anon, authenticated;

revoke execute on function public.claim_stream_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_stream_notification_deliveries(integer) to service_role;

revoke execute on function public.mark_stream_notification_delivery(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mark_stream_notification_delivery(uuid, text, text) to service_role;

revoke execute on function public.set_stream_notifications_enabled(uuid, boolean) from public, anon;
grant execute on function public.set_stream_notifications_enabled(uuid, boolean) to authenticated;
