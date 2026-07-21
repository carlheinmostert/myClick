-- public.opt_in_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0007_clicks_membership_optin.sql, 0025_pii_age_band_ciphertext.sql, 0053_immediate_optin_admin_remove.sql.
-- True-latest definition taken from 0053_immediate_optin_admin_remove.sql.

-- 0053_immediate_optin_admin_remove.sql
--
-- CONSENT MODEL CHANGE (see ADR — "Guardian opt-in is immediate; admin curates by removal").
-- A guardian opting their OWN child into a Click is now IMMEDIATE and authoritative — no admin
-- pre-approval. The three gates that protect a child entering a Click's recognition roster are already
-- in place: (1) you are a member, (2) is_guardian (you cannot opt in a child you don't guard), and
-- (3) the opt-in IS the guardian's consent. The admin curates the roster by REMOVAL (post-hoc), not by
-- gatekeeping. So:
--   1. opt_in_person now mints state='approved' directly (was 'pending'). approve_optin is retained but
--      becomes vestigial/optional (an institution-only pre-approval gate is a DEFERRED future option).
--   2. NEW admin_remove_person — is_admin-gated removal of a recognised person from THIS
--      Click's roster, mirroring opt_out_person's group-wrap cleanup but gated on the admin (opt_out_person
--      stays guardian-only). It marks the opt-in 'rejected' so the admin's removal STANDS — a guardian
--      cannot silently re-add a child an admin removed (opt_in_person fails loud on a 'rejected' row).
--
-- Additive + idempotent (CREATE OR REPLACE). No schema/enum change (optin_state already has all states).
-- Conventions mirrored from 0007: SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE
-- authenticated-only.

-- ===========================================================================
-- 1. opt_in_person — IMMEDIATE, guardian-authoritative (mints 'approved')
-- ===========================================================================
create or replace function public.opt_in_person(
    p_click_id    uuid,
    p_person_id   uuid,
    p_consent_ref text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_optin_id uuid;
begin
    -- The biometric self-protection rule, enforced as code (§8.3.2): only a guardian opts in a child.
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_in_person: caller is not a guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.click c where c.id = p_click_id and c.archived_at is null) then
        raise exception 'opt_in_person: click % not found or archived', p_click_id;
    end if;

    -- An admin REMOVED this child from the Click (state 'rejected'). The admin's removal stands — a
    -- guardian cannot silently re-add. Fail loud (no silent fallback); an admin must re-admit.
    if exists (select 1 from public.optin o
                where o.person_id = p_person_id and o.click_id = p_click_id and o.state = 'rejected') then
        raise exception 'opt_in_person: % was removed from this Click by an admin and cannot be re-added by a guardian', p_person_id;
    end if;

    -- IMMEDIATE: mint 'approved' (was 'pending'). A guardian re-opting-in after their OWN opt-out (or a
    -- legacy 'pending') revives to 'approved'; an already-'approved' row stays approved (idempotent).
    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'approved', p_consent_ref)
    on conflict (person_id, click_id) do update
        set state       = case
                              when public.optin.state in ('opted_out', 'pending') then 'approved'::public.optin_state
                              else public.optin.state
                           end,
            consent_ref = coalesce(excluded.consent_ref, public.optin.consent_ref)
    returning id into v_optin_id;

    return v_optin_id;
end;
$$;

comment on function public.opt_in_person(uuid, uuid, text) is
    'data-model.md §7.5 / ADR (immediate opt-in) — a guardian opts their OWN child into a Click. is_guardian-gated. IMMEDIATE: mints state=''approved'' directly (no admin pre-approval). Raises if the child was removed by an admin (state ''rejected''): the admin''s removal stands until an admin re-admits.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.opt_in_person(uuid, uuid, text)              from public, anon;
grant execute on function public.opt_in_person(uuid, uuid, text)               to authenticated;
revoke execute on function public.opt_in_person(uuid, uuid, text)          from public, anon;
grant  execute on function public.opt_in_person(uuid, uuid, text)          to authenticated;
-- ===========================================================================
-- 3. EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.opt_in_person(uuid, uuid, text)                      from public, anon;
grant  execute on function public.opt_in_person(uuid, uuid, text)                       to authenticated;
