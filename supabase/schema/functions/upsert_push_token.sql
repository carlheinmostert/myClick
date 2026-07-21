-- public.upsert_push_token
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0062_push_tokens_foundation.sql, 0066_member_request_inviter_notifications.sql.
-- True-latest definition taken from 0066_member_request_inviter_notifications.sql.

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

    perform public._backfill_approval_notifications_for_account(v_account_id);

    return v_token_id;
end;
$$;

comment on function public.upsert_push_token(text, text, text, text) is
    'Stores the caller''s APNs routing token for notification delivery. Self-scoped via auth.uid(); after upsert, backfills any outstanding approval-required notifications the account should receive.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.upsert_push_token(text, text, text, text) from public, anon;
grant execute on function public.upsert_push_token(text, text, text, text) to authenticated;
