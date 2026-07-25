-- public.set_admin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0007_clicks_membership_optin.sql.
-- True-latest definition taken from 0007_clicks_membership_optin.sql.

-- ---------------------------------------------------------------------------
-- set_admin(click_id, account_id, is_admin)
--   Grants or revokes governance rights (§7.4). Admin-gated. Also serves as the
--   admit path: granting/updating admin on a pending member activates them.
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
    update public.membership
       set is_admin = p_is_admin,
           state    = case when state = 'pending' then 'active'::public.membership_state else state end
     where click_id = p_click_id and account_id = p_account_id;
    if not found then
        raise exception 'set_admin: % is not a member of %', p_account_id, p_click_id;
    end if;
end;
$$;

comment on function public.set_admin(uuid, uuid, boolean) is
    'data-model.md §7.4 — grants/revokes admin governance rights (is_admin-gated; activates a pending member).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_admin(uuid, uuid, boolean)               from public, anon;
grant execute on function public.set_admin(uuid, uuid, boolean)                to authenticated;
