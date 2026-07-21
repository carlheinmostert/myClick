-- public.reject_optin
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
-- reject_optin(optin_id, reason)
--   Admin rejects (§7.5). Admin-gated. Stamps 'rejected'.
-- ---------------------------------------------------------------------------
create or replace function public.reject_optin(
    p_optin_id uuid,
    p_reason   text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id from public.optin where id = p_optin_id;
    if v_click_id is null then
        raise exception 'reject_optin: optin % not found', p_optin_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'reject_optin: caller is not an admin of the opt-in''s Click';
    end if;

    update public.optin set state = 'rejected'
     where id = p_optin_id and state = 'pending';
end;
$$;

comment on function public.reject_optin(uuid, text) is
    'data-model.md §7.5 — admin rejects a pending opt-in (is_admin-gated).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.reject_optin(uuid, text)                     from public, anon;
grant execute on function public.reject_optin(uuid, text)                      to authenticated;
