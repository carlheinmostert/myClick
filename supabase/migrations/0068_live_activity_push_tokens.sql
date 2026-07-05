-- 0068_live_activity_push_tokens.sql
--
-- ActivityKit push tokens for ADR-0029 Flavor C (push-to-start + per-activity update).
-- Routing only — no names, photos, or biometrics.

create table if not exists public.live_activity_push_token (
    id           uuid primary key default gen_random_uuid(),
    account_id   uuid not null references public.account (id) on delete cascade,
    platform     text not null default 'ios',
    environment  text not null,
    bundle_id    text not null,
    token_hex    text not null,
    token_role   text not null,
    click_id     uuid references public.click (id) on delete cascade,
    activity_id  text,
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now(),
    last_seen_at timestamptz not null default now(),
    constraint live_activity_push_token_platform_check check (platform in ('ios')),
    constraint live_activity_push_token_environment_check check (environment in ('sandbox', 'production')),
    constraint live_activity_push_token_hex_check check (token_hex ~ '^[0-9a-f]+$'),
    constraint live_activity_push_token_role_check check (token_role in ('push_to_start', 'update')),
    constraint live_activity_push_token_update_requires_click check (
        token_role <> 'update' or click_id is not null
    )
);

alter table public.live_activity_push_token enable row level security;

create unique index if not exists live_activity_push_token_unique
    on public.live_activity_push_token (account_id, platform, environment, bundle_id, token_hex);

create index if not exists live_activity_push_token_account_idx
    on public.live_activity_push_token (account_id);

create index if not exists live_activity_push_token_click_idx
    on public.live_activity_push_token (click_id)
    where token_role = 'update';

comment on table public.live_activity_push_token is
    'ActivityKit routing tokens only: push-to-start (per device) and update (per Click activity). No content.';

create or replace function public.upsert_live_activity_push_token(
    p_token_hex    text,
    p_environment  text,
    p_bundle_id    text,
    p_token_role   text,
    p_click_id     uuid default null,
    p_activity_id  text default null,
    p_platform     text default 'ios'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_token_id uuid;
    v_token text := lower(trim(p_token_hex));
begin
    if v_account_id is null then
        raise exception 'upsert_live_activity_push_token: no authenticated principal';
    end if;

    if p_platform <> 'ios' then
        raise exception 'upsert_live_activity_push_token: unsupported platform %', p_platform;
    end if;

    if p_environment not in ('sandbox', 'production') then
        raise exception 'upsert_live_activity_push_token: unsupported environment %', p_environment;
    end if;

    if p_token_role not in ('push_to_start', 'update') then
        raise exception 'upsert_live_activity_push_token: unsupported role %', p_token_role;
    end if;

    if p_token_role = 'update' and p_click_id is null then
        raise exception 'upsert_live_activity_push_token: update role requires click_id';
    end if;

    if v_token is null or v_token = '' or v_token !~ '^[0-9a-f]+$' then
        raise exception 'upsert_live_activity_push_token: token must be lowercase hex';
    end if;

    insert into public.live_activity_push_token (
        account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id
    )
    values (
        v_account_id, p_platform, p_environment, p_bundle_id, v_token, p_token_role, p_click_id, p_activity_id
    )
    on conflict (account_id, platform, environment, bundle_id, token_hex)
    do update set
        token_role = excluded.token_role,
        click_id = excluded.click_id,
        activity_id = excluded.activity_id,
        updated_at = now(),
        last_seen_at = now()
    returning id into v_token_id;

    return v_token_id;
end;
$$;

comment on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) is
    'Stores the caller''s ActivityKit push token. Self-scoped via auth.uid(); routing only.';

create or replace function public.list_live_activity_tokens_for_recipient(
    p_account_id uuid,
    p_click_id   uuid,
    p_token_role text default null
)
returns table (
    token_hex   text,
    environment text,
    bundle_id   text,
    token_role  text,
    click_id    uuid,
    activity_id text
)
language sql
stable
security definer
set search_path = ''
as $$
    select lat.token_hex,
           lat.environment,
           lat.bundle_id,
           lat.token_role,
           lat.click_id,
           lat.activity_id
      from public.live_activity_push_token lat
     where lat.account_id = p_account_id
       and (p_token_role is null or lat.token_role = p_token_role)
       and (
            lat.token_role = 'push_to_start'
            or (lat.token_role = 'update' and lat.click_id = p_click_id)
       );
$$;

comment on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) is
    'Service-role helper: ActivityKit tokens for one recipient + Click. Used by send-stream-notifications.';

-- Extend claim to expose target_account_id for Live Activity fan-out in the edge function.
drop function if exists public.claim_stream_notification_deliveries(integer);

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
    'Service-role RPC for send-stream-notifications. Claims pending Stream poke deliveries and returns routing plus opaque blob metadata.';

revoke execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) from public, anon;
grant execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) to authenticated;

revoke execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) to service_role;

revoke execute on function public.claim_stream_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_stream_notification_deliveries(integer) to service_role;
