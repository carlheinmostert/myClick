-- public._signup_trial_window
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.

-- ---------------------------------------------------------------------------
-- HOW LONG THE SIGNUP TRIAL LASTS. One constant, one place.
--
-- ADR-0042: signing up includes a free PHOTOGRAPHER licence for a limited
-- period, so a new account experiences the whole product -- capture in any
-- Click, and (because a photographer licence carries the streaming product)
-- receiving too. When the window closes the free licence grants nothing and the
-- account pays.
--
-- WHY THERE IS NO EXPIRY COLUMN. public.licence has no expiry, and this window
-- deliberately does not add one: the free licence is auto-issued by
-- create_account exactly once per account, so licence.created_at IS the start of
-- the trial and created_at + this window IS its end. A stored expiry would be a
-- second copy of a date the row already carries, and two copies of one date is
-- how they come to disagree.
--
-- WHY ONE WINDOW RATHER THAN TWO. Before this, an account carried a permanent
-- family-only capture right AND a separate 30-day streaming trial on
-- stream_entitlement -- two clocks that could and did disagree, which is exactly
-- how a founder ended up with a working camera and a refusal to receive on the
-- same account on the same morning. Both gates now read this one function.
--
-- Mirrors _organisation_flow_grace_window: immutable, pinned search_path,
-- granted to nobody. It is read by _licence_applies_to_click and
-- _stream_entitlement_admits, both of which are SECURITY DEFINER and run as the
-- owner, so no caller needs EXECUTE.
-- ---------------------------------------------------------------------------

create or replace function public._signup_trial_window()
returns interval
language sql
immutable
set search_path = ''
as $$
    select interval '30 days';
$$;

comment on function public._signup_trial_window() is
    'ADR-0042 — how long the free signup PHOTOGRAPHER licence lasts. Measured from licence.created_at, which create_account stamps once per account, so this window plus that timestamp is the whole trial. Read by _licence_applies_to_click (capture) and _stream_entitlement_admits (receive), so both halves of the product expire together rather than on two clocks that can disagree.';

-- EXECUTE posture. Internal helper; no caller needs it.
revoke all on function public._signup_trial_window() from public, anon, authenticated;
