-- 0090_restore_live_activity_token_burst_hygiene.sql
--
-- RESTORATION -- re-applies the three function bodies introduced by
-- 0071_live_activity_token_burst_hygiene.sql, which were silently reverted on
-- staging by 0068 and 0069 landing AFTER 0071 in wall-clock order.
--
-- Tracked against the Live Activity burst-hygiene work (0071, commit b9ab1d08).
--
-- ---------------------------------------------------------------------------
-- WHAT HAPPENED
-- ---------------------------------------------------------------------------
-- 0071 was applied to staging and recorded in supabase_migrations.schema_migrations
-- with its correct final text. 0068 and 0069 were then applied AFTERWARDS, in
-- wall-clock terms, and each contains the ORIGINAL pre-hygiene definition of
-- functions that 0071 had already modified. `create or replace function` is
-- last-writer-wins, so 0068 and 0069 overwrote 0071 wholesale.
--
-- The ledger shows the inversion directly:
--
--   version            name
--   -----------------  ---------------------------------
--   0071               live_activity_token_burst_hygiene     <- bare 4-digit
--   20260706195019     0068_live_activity_push_tokens        <- apply-time stamp
--   20260706195039     0069_live_activity_push_session       <- apply-time stamp
--
-- Sorted by `version`, 0071 precedes both. Applied in time, it came first and
-- was buried. 0071 is currently INERT on staging: not merely mis-ordered, but
-- absent in all three of its effects.
--
-- Verified empirically rather than by reading SQL. md5(pg_proc.prosrc) for all
-- three live functions on staging (ref gjwsgizrruxhviuffhqj) matches the bodies
-- in 0068/0069 byte-for-byte, and matches none of the bodies in 0071:
--
--   upsert_live_activity_push_token          live 0f8826..ea38 == 0068  (0071 is 4559bb..12ca)
--   list_live_activity_tokens_for_recipient  live a31cd3..4921 == 0068  (0071 is 273250..49b0)
--   resolve_live_activity_push_event         live 2e1796..aeb0 == 0069  (0071 is 337b22..022b)
--
-- ---------------------------------------------------------------------------
-- WHY A NEW ORDINAL AND NOT A RE-RUN OF 0071 -- do not "tidy" this away
-- ---------------------------------------------------------------------------
-- The obvious repair is to re-run 0071. It does not work. A row with
-- version = '0071' already exists in supabase_migrations.schema_migrations, and
-- `version` is the primary key of that table; re-running 0071 under its own
-- version conflicts on the PK. 0071's file is also correct as written and has
-- never been amended (single commit b9ab1d08, `git log --follow` clean) -- there
-- is nothing to fix IN 0071. The problem is not its content, it is that its
-- content was overwritten after the fact.
--
-- So this is a NEW forward migration that restates 0071's three bodies at a
-- fresh ordinal. It is deliberately redundant with 0071 on a database that has
-- never had 0068/0069 replayed over it, and that redundancy is the point: it is
-- what makes the file safe to apply anywhere, in any order, without reasoning
-- about which of 0068/0069/0071 ran last.
--
-- DO NOT collapse this into 0071. DO NOT delete it as a duplicate of 0071. On
-- staging it is the only thing standing between the deployed schema and the
-- pre-hygiene behaviour.
--
-- ---------------------------------------------------------------------------
-- THE STRUCTURAL ROOT CAUSE -- NOT FIXED HERE
-- ---------------------------------------------------------------------------
-- `supabase_migrations.schema_migrations.version` carries two incompatible
-- formats at once: 7 rows are bare 4-digit ordinals (0071 among them) and 90
-- rows are apply-time timestamps whose real migration number lives in `name`.
-- Migration number and application order are therefore fully decoupled, and any
-- 4-digit row can be silently overtaken by a timestamped one applied later.
--
-- This migration repairs one instance of the damage. It does NOT repair the
-- mechanism, and nothing here prevents a recurrence. Reconciling the ledger to a
-- single version format is separate work and should be tracked as such.
--
-- ---------------------------------------------------------------------------
-- WHAT WAS BROKEN, USER-FACING
-- ---------------------------------------------------------------------------
-- Without the three changes below, stale per-activity update tokens accumulate
-- against a (recipient, Click) pair and the dispatcher picks an arbitrary one --
-- in practice the OLDEST, because an unordered sequential scan returns physical
-- insertion order. Pushing an ActivityKit update to a token belonging to a
-- dismissed activity is silently dropped by APNs: no error, no retry, no signal.
--
-- Concretely: on a locked iPhone the Live Activity photo-count tile stops
-- updating partway through a capture burst. That is exactly the bug 0071 was
-- written to fix, and it is live on staging today.
--
-- ---------------------------------------------------------------------------
-- CREATE OR REPLACE ONLY -- NEVER DROP AND RECREATE
-- ---------------------------------------------------------------------------
-- DROP FUNCTION discards the ACL, and CREATE FUNCTION then re-applies Supabase's
-- bootstrap defaults, restoring EXECUTE to PUBLIC and to anon together. That is a
-- separate confirmed defect class in this repo -- migration 0089, applied to
-- staging today, exists to clean up exactly that. `create or replace` preserves
-- the ACL, the owner, and the comment, and is the only safe form here.
--
-- Each function's security posture is preserved verbatim from 0071: all three
-- stay SECURITY DEFINER with `set search_path = ''`, and
-- list_live_activity_tokens_for_recipient stays `language sql stable`.
--
-- IDEMPOTENCY
-- `create or replace function`, `comment on function`, and the revoke/grant
-- restatements at the foot are all idempotent. A second apply is a clean no-op.

-- ---------------------------------------------------------------------------
-- 1 of 3 -- resolve_live_activity_push_event
-- ---------------------------------------------------------------------------
-- Restores BOTH stale-update-token purges that 0069 removed: the one in the
-- `if not found` branch (first poke for this recipient+Click) and the one in the
-- `else` branch (the quiet gap has elapsed, so a fresh push-to-start is owed and
-- any surviving update token belongs to an activity the user no longer has).
-- Missing either one leaves a token from a dismissed activity in the table.
create or replace function public.resolve_live_activity_push_event(
    p_account_id          uuid,
    p_click_id            uuid,
    p_quiet_gap_seconds   integer default 900
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_now timestamptz := now();
    v_prev timestamptz;
    v_gap interval := make_interval(secs => greatest(1, coalesce(p_quiet_gap_seconds, 900)));
    v_event text;
begin
    select s.last_poked_at
      into v_prev
      from public.live_activity_push_session s
     where s.account_id = p_account_id
       and s.click_id = p_click_id
     for update;

    if not found then
        insert into public.live_activity_push_session (account_id, click_id, last_poked_at)
        values (p_account_id, p_click_id, v_now);

        delete from public.live_activity_push_token lat
         where lat.account_id = p_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update';

        return 'start';
    end if;

    if v_prev > v_now - v_gap then
        v_event := 'update';
    else
        v_event := 'start';

        delete from public.live_activity_push_token lat
         where lat.account_id = p_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update';
    end if;

    update public.live_activity_push_session
       set last_poked_at = v_now
     where account_id = p_account_id
       and click_id = p_click_id;

    return v_event;
end;
$$;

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

-- ---------------------------------------------------------------------------
-- 3 of 3 -- list_live_activity_tokens_for_recipient
-- ---------------------------------------------------------------------------
-- Restores the trailing ORDER BY that 0068 removed -- 0068's version terminates
-- the WHERE clause with `);` and returns rows unordered. Update tokens come back
-- newest-first by last_seen_at so the dispatcher reaches the live activity, not
-- whichever row the sequential scan happened to surface first. The
-- `case when ... = 'update'` wrapper confines the recency ordering to update
-- tokens; push_to_start rows have no meaningful recency here and sort by role.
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
       )
     order by
           case when lat.token_role = 'update' then lat.last_seen_at end desc nulls last,
           lat.token_role;
$$;

-- ---------------------------------------------------------------------------
-- COMMENTS
-- ---------------------------------------------------------------------------
-- `create or replace function` preserves the existing comment, so 0069's stale
-- text survived on resolve_live_activity_push_event and is live today. 0071
-- restated it; restated again here.
comment on function public.resolve_live_activity_push_event(uuid, uuid, integer) is
    'Service-role helper: returns start|update for the next Live Activity push, clears stale update tokens on start, and advances the burst window.';

-- The two comments below are the one deliberate deviation from 0071's text.
-- 0071 left 0068's comments in place, but both functions now carry behaviour
-- those comments do not mention -- the one-update-token-per-Click purge and the
-- recency ordering. Per the house rule that comments track the code, they are
-- extended here. This is additive documentation only; no behaviour rides on it.
comment on function public.upsert_live_activity_push_token(text, text, text, text, uuid, text, text) is
    'Stores the caller''s ActivityKit push token. Self-scoped via auth.uid(); routing only. An update-role token evicts this account''s other update tokens for the same Click.';

comment on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) is
    'Service-role helper: ActivityKit tokens for one recipient + Click, update tokens newest-first. Used by send-stream-notifications.';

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

-- Service-role only: reads another account's routing tokens, so `authenticated`
-- is revoked here as well as public and anon.
revoke execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) from public, anon, authenticated;
grant  execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) to service_role;

-- Service-role only: mutates another account's burst window and deletes their
-- tokens, so `authenticated` is revoked here as well as public and anon.
revoke execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) from public, anon, authenticated;
grant  execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) to service_role;
