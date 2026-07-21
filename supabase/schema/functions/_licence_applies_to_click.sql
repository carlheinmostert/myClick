-- public._licence_applies_to_click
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
-- _licence_applies_to_click(account_id, click_id) — internal helper.
--   The deferred capture-licence rule (§6.1): does the account hold a licence
--   APPLICABLE to this Click?
--     * paid (assigned to the account) → applies to ANY Click.
--     * free_personal (owned by the account) → applies ONLY to a family-category
--       Click. (The account's own family Click; v1 treats category='family' as
--       the qualifying scope, matching "free_personal valid only for the family
--       Click".)
--   SECURITY DEFINER helper, search_path-pinned, internal (no client grant).
-- ---------------------------------------------------------------------------
create or replace function public._licence_applies_to_click(
    p_account_id uuid,
    p_click_id   uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    select c.category into v_category from public.click c where c.id = p_click_id;
    if v_category is null then
        return false;
    end if;

    -- A paid licence assigned to (or owned by) the account applies to any Click.
    if exists (
        select 1 from public.licence l
        where l.kind = 'paid'
          and (l.assignee_id = p_account_id or l.owner_id = p_account_id)
    ) then
        return true;
    end if;

    -- A free_personal licence applies only to a family-category Click.
    if v_category = 'family' and exists (
        select 1 from public.licence l
        where l.kind = 'free_personal'
          and l.owner_id = p_account_id
    ) then
        return true;
    end if;

    return false;
end;
$$;

comment on function public._licence_applies_to_click(uuid, uuid) is
    'data-model.md §6.1 — the deferred capture-licence rule: paid→any Click, free_personal→family-category Click only.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _licence_applies_to_click is an internal helper: revoked from all client
-- roles (only the SECURITY DEFINER callers above invoke it).
-- ===========================================================================
revoke execute on function public._licence_applies_to_click(uuid, uuid)        from public, anon, authenticated;
