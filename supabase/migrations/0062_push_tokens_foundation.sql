-- 0062_push_tokens_foundation.sql
--
-- APNs foundation for app notifications. Stores only Apple routing tokens and
-- exposes them through one SECURITY DEFINER RPC. The app never touches the table
-- directly; every write goes through upsert_push_token.

create table if not exists public.push_token (
    id           uuid primary key default gen_random_uuid(),
    account_id   uuid not null references public.account (id) on delete cascade,
    platform     text not null default 'ios',
    environment  text not null,
    bundle_id    text not null,
    token_hex    text not null,
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now(),
    last_seen_at timestamptz not null default now(),
    constraint push_token_platform_check check (platform in ('ios')),
    constraint push_token_environment_check check (environment in ('sandbox', 'production')),
    constraint push_token_hex_check check (token_hex ~ '^[0-9a-f]+$')
);

alter table public.push_token enable row level security;

create unique index if not exists push_token_account_token_unique
    on public.push_token (account_id, platform, environment, bundle_id, token_hex);

create index if not exists push_token_account_idx
    on public.push_token (account_id);

comment on table public.push_token is
    'APNs routing tokens only: per-account iOS device token, environment, and bundle id. No names, images, biometrics, or notification content.';

create or replace function public.upsert_push_token(
    p_token_hex   text,
    p_environment text,
    p_bundle_id   text,
    p_platform    text default 'ios'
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
        raise exception 'upsert_push_token: no authenticated principal';
    end if;

    if p_platform <> 'ios' then
        raise exception 'upsert_push_token: unsupported platform %', p_platform;
    end if;

    if p_environment not in ('sandbox', 'production') then
        raise exception 'upsert_push_token: unsupported environment %', p_environment;
    end if;

    if v_token is null or v_token = '' or v_token !~ '^[0-9a-f]+$' then
        raise exception 'upsert_push_token: token must be lowercase hex';
    end if;

    insert into public.push_token (account_id, platform, environment, bundle_id, token_hex)
    values (v_account_id, p_platform, p_environment, p_bundle_id, v_token)
    on conflict (account_id, platform, environment, bundle_id, token_hex)
    do update set
        updated_at = now(),
        last_seen_at = now()
    returning id into v_token_id;

    return v_token_id;
end;
$$;

comment on function public.upsert_push_token(text, text, text, text) is
    'Stores the caller''s APNs routing token for notification delivery. Self-scoped via auth.uid(); payload/content is never stored.';

revoke execute on function public.upsert_push_token(text, text, text, text) from public, anon;
grant execute on function public.upsert_push_token(text, text, text, text) to authenticated;
