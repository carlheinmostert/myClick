-- public.accept_capture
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
-- accept_capture(click_id)  [2]
--   The member accepts the photographer role (§7.4). ENFORCES the deferred
--   capture-licence rule: can_capture flips on ONLY if the accepting account
--   holds an applicable licence for this Click. Self-driven (the caller accepts
--   for themselves). Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.accept_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'accept_capture: no authenticated principal';
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = v_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'accept_capture: caller is not a member of %', p_click_id;
    end if;

    -- THE DEFERRED RULE: capture requires an applicable licence.
    --
    -- THIS TEXT IS COPY A PERSON READS, so it has to describe what the product
    -- actually does. It used to say "free_personal is family-only; paid is any",
    -- which was true until ADR-0042 and is now wrong twice over: the free licence
    -- is not family-only (it covers any Click) and it is not permanent (it runs
    -- for the signup trial window and then grants nothing). The two honest reasons
    -- a person lands here are that their trial is over, or that the only seat they
    -- hold is a streaming seat — so say both, and do not name a number that lives
    -- in _signup_trial_window.
    if not public._licence_applies_to_click(v_account_id, p_click_id) then
        raise exception 'accept_capture: no licence grants capture in click % — the free trial you got at signup has ended, and taking photos needs a paid photographer seat. A streaming seat only lets you receive.', p_click_id;
    end if;

    update public.membership
       set can_capture = true,
           state       = 'active'
     where click_id = p_click_id and account_id = v_account_id;
end;
$$;

comment on function public.accept_capture(uuid) is
    'data-model.md §7.4 [2] — member accepts the photographer role; ENFORCES the capture-licence rule (§6.1).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_capture(uuid)                         from public, anon;
grant execute on function public.accept_capture(uuid)                          to authenticated;
