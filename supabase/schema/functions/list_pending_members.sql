-- public.list_pending_members
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0017_membership_admit_and_pending.sql, 0027_member_display_names.sql, 0067_inviter_pending_visibility.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0067_inviter_pending_visibility.sql.

create or replace function public.list_pending_members(p_click_id uuid)
returns table (
    account_id              uuid,
    joined_at               timestamptz,
    pending_name_ciphertext text
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.created_at,
           encode(m.pending_name_ciphertext, 'base64') as pending_name_ciphertext
      from public.membership m
     where m.click_id = p_click_id
       and m.state = 'pending'
       and (
           public.is_admin(p_click_id)
           or public._is_inviter_with_used_invite(p_click_id)
       )
     order by m.created_at;
$$;

comment on function public.list_pending_members(uuid) is
    'Lists accounts awaiting admission (state=pending). Admins see the full queue; an invite creator with at least one redeemed invite on this Click sees the full pending queue too (rows are account_id + timestamp + a pending-name ciphertext that only decrypts for the inviter it was sealed to). admit_member remains admin-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Mechanism 1. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.list_pending_members(uuid) from public, anon;
grant  execute on function public.list_pending_members(uuid) to authenticated;
