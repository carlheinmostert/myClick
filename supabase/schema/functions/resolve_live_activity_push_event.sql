-- public.resolve_live_activity_push_event
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0069_live_activity_push_session.sql, 0071_live_activity_token_burst_hygiene.sql, 0090_restore_live_activity_token_burst_hygiene.sql.
-- True-latest definition taken from 0090_restore_live_activity_token_burst_hygiene.sql.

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
-- COMMENTS
-- ---------------------------------------------------------------------------
-- `create or replace function` preserves the existing comment, so 0069's stale
-- text survived on resolve_live_activity_push_event and is live today. 0071
-- restated it; restated again here.
comment on function public.resolve_live_activity_push_event(uuid, uuid, integer) is
    'Service-role helper: returns start|update for the next Live Activity push, clears stale update tokens on start, and advances the burst window.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) from public, anon, authenticated;
grant execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) to service_role;
-- Service-role only: mutates another account's burst window and deletes their
-- tokens, so `authenticated` is revoked here as well as public and anon.
revoke execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) from public, anon, authenticated;
grant  execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) to service_role;
