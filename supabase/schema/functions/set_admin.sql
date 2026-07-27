-- public.set_admin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0007_clicks_membership_optin.sql, 0101_membership_activation_only_by_admit_member.sql.
-- True-latest definition taken from 0101_membership_activation_only_by_admit_member.sql.

-- ---------------------------------------------------------------------------
-- set_admin(click_id, account_id, is_admin)
--   Grants or revokes governance rights (§7.4). Admin-gated. ACTIVE MEMBERSHIPS
--   ONLY (0101) — it no longer serves as an admit path, and it can no longer
--   write is_admin onto a dead membership. 0007 documented it as "also serves as
--   the admit path"; 0017 introduced admit_member as THE admin-gated admission
--   and never removed this older one.
-- ---------------------------------------------------------------------------
create or replace function public.set_admin(
    p_click_id   uuid,
    p_account_id uuid,
    p_is_admin   boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'set_admin: caller is not an admin of %', p_click_id;
    end if;
    -- TWO changes, one cause. (a) `and state = 'active'`: this UPDATE had NO state filter at all,
    -- so is_admin could be written onto a 'left' or 'removed' membership. is_admin() requires
    -- state = 'active', so the flag was inert where it stood — but join_click revives 'left' ->
    -- 'pending' and writes state ONLY, so the member came back already carrying governance rights
    -- nobody re-granted. (b) the `case when state = 'pending' then 'active'` activation is DROPPED:
    -- it is a pre-0017 fossil from when 0007 documented this as "also serves as the admit path".
    -- 0017 made admit_member the admission and never removed it. It activated a member without
    -- distributing the group key (ADR-0011 / PROTOCOL.md §6.2 — the admin device wraps the key and
    -- only then admits; PendingMembersModel aborts the admit if the distribute fails), without the
    -- member-request-approved notification, and without stamping admitted_at — so a re-joiner
    -- promoted this way came back active on the join window of their ORIGINAL admission and
    -- recovered the whole back catalogue published while they were gone.
    update public.membership
       set is_admin = p_is_admin
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active';
    if not found then
        raise exception 'set_admin: % is not an active member of %', p_account_id, p_click_id;
    end if;
end;
$$;

comment on function public.set_admin(uuid, uuid, boolean) is
    'data-model.md §7.4 — grants/revokes admin governance rights on an ACTIVE membership only (is_admin-gated; raises for a pending, left, removed or absent membership). NO LONGER ADMITS (migration 0101): it previously carried `state = case when state = ''pending'' then ''active'' end`, a pre-0017 fossil that activated a member without distributing the group key (ADR-0011 / PROTOCOL.md §6.2), without the member-request-approved notification and without stamping admitted_at — admit_member is now the sole writer of the pending->active edge. The added state filter also means is_admin can no longer be written onto a dead membership, so it cannot survive a leave-and-rejoin (join_click''s conflict path writes state only).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_admin(uuid, uuid, boolean)               from public, anon;
grant execute on function public.set_admin(uuid, uuid, boolean)                to authenticated;
