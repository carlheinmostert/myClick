-- public.upsert_live_activity_push_token
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0068_live_activity_push_tokens.sql, 0071_live_activity_token_burst_hygiene.sql, 0090_restore_live_activity_token_burst_hygiene.sql.
-- True-latest definition taken from 0090_restore_live_activity_token_burst_hygiene.sql.

-- ---------------------------------------------------------------------------
-- 2 of 3 -- upsert_live_activity_push_token
-- ---------------------------------------------------------------------------
-- Restores the one-update-token-per-Click rule that 0068 removed. When a device
-- registers an update token for a Click, every OTHER update token this account
-- holds for that Click is deleted -- they belong to activities that have been
-- superseded. The `token_hex <> v_token` guard is what makes this safe to
-- re-run for the same token: the row being upserted is never its own victim.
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

    if p_token_role = 'update' then
        delete from public.live_activity_push_token lat
         where lat.account_id = v_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update'
           and lat.token_hex <> v_token;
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

-- The two comments below are the one deliberate deviation from 0071's text.
-- 0071 left 0068's comments in place, but both functions now carry behaviour
-- those comments do not mention -- the one-update-token-per-Click purge and the
-- recency ordering. Per the house rule that comments track the code, they are
-- extended here. This is additive documentation only; no behaviour rides on it.
comment on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) is
    'Stores the caller''s ActivityKit push token. Self-scoped via auth.uid(); routing only. An update-role token evicts this account''s other update tokens for the same Click.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) from public, anon;
grant execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) to authenticated;
-- ---------------------------------------------------------------------------
-- ACL -- restated, not changed
-- ---------------------------------------------------------------------------
-- `create or replace` preserves the ACL, so these statements are not required
-- for correctness. They are restated so the intended end state is readable
-- alongside the definitions, following 0089's precedent.
--
-- These restatements were checked against the live ACL on staging BEFORE being
-- written, and each is a verified no-op there:
--
--   upsert_live_activity_push_token          {postgres=X, authenticated=X, service_role=X}
--   list_live_activity_tokens_for_recipient  {postgres=X, service_role=X}
--   resolve_live_activity_push_event         {postgres=X, service_role=X}
--
-- Nothing below widens or narrows any function. Every revoke names BOTH `public`
-- and `anon`: Supabase's bootstrap default privileges grant EXECUTE to anon
-- explicitly AND PostgreSQL defaults to EXECUTE TO PUBLIC, so these are two
-- independent routes and closing one leaves the other standing. See 0089's
-- header, mechanisms 0 and 3.

-- Called from the app by the token's own owner; self-scoped via auth.uid().
revoke execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) from public, anon;
grant  execute on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) to authenticated;
