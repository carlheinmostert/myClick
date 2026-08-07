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
--     * paid PHOTOGRAPHER (assigned to, or owned by, the account) → any Click.
--     * free_personal (owned by the account) → any Click, but ONLY while the
--       signup trial window is open (ADR-0042). It used to be "family-category
--       Click, forever"; it is now wider while it runs and it ends. There is no
--       permanent free capture right.
--     * paid STREAMING → no Click at all. It is a receive seat.
--
--   ADR-0055: the product predicate on the paid arm is load-bearing, not tidying.
--   Before migration 0106 every paid seat was a capture seat, so `kind = 'paid'`
--   was a complete test. It is not any more. A school-sponsored parent holds a
--   paid STREAMING seat — a receive-only R49 licence — and accept_capture is
--   granted to `authenticated` and gated only on membership. Without this
--   predicate that parent could self-grant can_capture in every Click they
--   belong to, buying the R99 photographer role for R49. Removing this line
--   re-opens a privilege escalation; it is not a performance filter.
--
--   Existing rows are unaffected: 0106 backfills product = 'photographer' for
--   every seat that predates it, because every seat that predates it is a
--   capture seat.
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

    -- A paid PHOTOGRAPHER licence assigned to (or owned by) the account applies
    -- to any Click. A paid STREAMING licence applies to none: it is a receive
    -- entitlement and confers no capture right anywhere.
    if exists (
        select 1 from public.licence l
        where l.kind = 'paid'
          and l.product = 'photographer'
          and (l.assignee_id = p_account_id or l.owner_id = p_account_id)
    ) then
        return true;
    end if;

    -- THE SIGNUP TRIAL. ADR-0042: the free licence auto-issued at signup is a
    -- time-limited PHOTOGRAPHER licence, so during its window it applies to ANY
    -- Click -- the point is that a new account experiences the whole product.
    -- When the window closes it applies to none and the account pays.
    --
    -- This REPLACES the old rule, which was "family-category Click, forever".
    -- Two things changed and both are deliberate: the trial is wider while it
    -- runs (any Click, not just the family one), and it ends. There is no
    -- permanent free capture right any more.
    --
    -- created_at is the trial's start because create_account issues this licence
    -- exactly once per account, at signup. No expiry column exists and none is
    -- wanted -- see _signup_trial_window.
    if exists (
        select 1 from public.licence l
        where l.kind = 'free_personal'
          and l.owner_id = p_account_id
          and l.created_at + public._signup_trial_window() > now()
    ) then
        return true;
    end if;

    return false;
end;
$$;

comment on function public._licence_applies_to_click(uuid, uuid) is
    'data-model.md §6.1 / ADR-0055 / ADR-0042 — the deferred capture-licence rule: paid PHOTOGRAPHER (any Click), free_personal (any Click, but only while the signup trial window is open — see _signup_trial_window). A paid STREAMING seat confers no capture right anywhere; without that predicate a sponsored parent could self-grant can_capture through accept_capture.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _licence_applies_to_click is an internal helper: revoked from all client
-- roles (only the SECURITY DEFINER callers above invoke it).
-- ===========================================================================
revoke execute on function public._licence_applies_to_click(uuid, uuid)        from public, anon, authenticated;
