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

-- ===========================================================================
-- 2. admin_remove_person — is_admin-gated roster curation (REMOVAL)
-- ===========================================================================
-- The admin's lever over the recognition roster in the immediate-opt-in model: remove a recognised
-- person from THIS Click. is_admin-gated (opt_out_person stays guardian-only; this is the admin path).
-- Forward-only, like all revocation: it stops future recognition + drops the access wraps, but cannot
-- recall already-streamed copies. Marks 'rejected' so a guardian cannot silently re-add (opt_in_person
-- fails loud on 'rejected'); an admin re-admit is a separate, deferred action.
create or replace function public.admin_remove_person(
    p_click_id  uuid,
    p_person_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'admin_remove_person: caller is not an admin of %', p_click_id
            using errcode = '42501';   -- insufficient_privilege
    end if;

    -- Mark REMOVED (reuse 'rejected' = the roster owner's no). Only an in-roster person is removable.
    update public.optin set state = 'rejected'
     where click_id = p_click_id and person_id = p_person_id
       and state in ('pending', 'approved');

    -- Drop the person's group-key wraps for THIS Click (the access-revocation half) — exactly like
    -- opt_out_person. Vault-key wraps are untouched, so the guardian still owns the child's biometric
    -- elsewhere. Members who cached templates keep them (forward-only, the honest limit everywhere).
    delete from public.content_key_wrap ckw
     where ckw.person_id = p_person_id
       and ckw.wrapped_under = 'group_key'
       and ckw.group_key_version_id in (
           select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
       );
end;
$$;

comment on function public.admin_remove_person(uuid, uuid) is
    'data-model.md §7.5 / ADR (immediate opt-in) — an ADMIN removes a recognised person from this Click''s roster (is_admin-gated; opt_out_person stays guardian-only). Marks the opt-in ''rejected'' (the removal stands; a guardian cannot silently re-add) and drops the person''s group-key wraps for the Click. Forward-only: does not recall already-streamed copies.';

-- ===========================================================================
-- 3. EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.opt_in_person(uuid, uuid, text)                      from public, anon;
grant  execute on function public.opt_in_person(uuid, uuid, text)                       to authenticated;

revoke execute on function public.admin_remove_person(uuid, uuid)           from public, anon;
grant  execute on function public.admin_remove_person(uuid, uuid)            to authenticated;
