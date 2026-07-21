-- public._is_inviter_with_used_invite
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0067_inviter_pending_visibility.sql.
-- True-latest definition taken from 0067_inviter_pending_visibility.sql.

-- 0067_inviter_pending_visibility.sql
--
-- 0066 enqueued member-request APNs for the invite creator, but list_pending_members and
-- my_actionable_counts stayed admin-only — so a non-admin hub sharer got a push (or backfill
-- row) with nowhere useful to land in-app, and backfill missed pending joins when the invite
-- was already redeemed (used_count > 0) but not revoked. This migration widens read surfaces
-- for invite creators without granting admit_member (still admin-gated).

-- Helper: caller created an invite on this Click that has been redeemed at least once.
create or replace function public._is_inviter_with_used_invite(p_click_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
          from public.invite i
         where i.click_id = p_click_id
           and i.created_by = auth.uid()
           and i.used_count > 0
    );
$$;

comment on function public._is_inviter_with_used_invite(uuid) is
    'Internal predicate: true when the caller created an invite on this Click that has been redeemed at least once (used_count > 0).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public._is_inviter_with_used_invite(uuid) from public, anon, authenticated;
