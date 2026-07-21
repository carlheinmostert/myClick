-- public.admin_remove_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0053_immediate_optin_admin_remove.sql.
-- True-latest definition taken from 0053_immediate_optin_admin_remove.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.admin_remove_person(uuid, uuid)           from public, anon;
grant  execute on function public.admin_remove_person(uuid, uuid)            to authenticated;
