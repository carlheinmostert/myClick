-- public.reinstate_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- reinstate_organisation_member — RETIRED (A29, 2026-08-14).
--
-- Removal now DELETES the membership row (remove_organisation_member, ADR-0059),
-- so there is nothing left to reinstate: no state to flip, no removed_at to clear,
-- no role to normalise. Bringing somebody back is an ordinary invitation through
-- invite_organisation_members_by_email — the same act as admitting anybody else,
-- with the same proof of the address, and it lands them as 'member' by default,
-- which is the safe default this function used to enforce by hand.
--
-- THE SIGNATURE IS KEPT so a stale client gets this sentence rather than "function
-- does not exist", and the ACL is restated so retirement does not quietly widen it.
-- Same shape as create_organisation_invitation and create_organisation, retired
-- before it.
--
-- HISTORIC AUDIT ROWS STILL CARRY 'organisation.member_reinstated', and the console
-- still labels that action. An action nobody can perform any more is not an action
-- that never happened.
-- ---------------------------------------------------------------------------
create or replace function public.reinstate_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    raise exception 'reinstate_organisation_member: we do not want this function — removal now deletes the membership record, so there is nothing to reinstate; invite them again via invite_organisation_members_by_email'
        using errcode = 'feature_not_supported';
end;
$$;

comment on function public.reinstate_organisation_member(uuid, uuid) is
    'A29 (2026-08-14) — RETIRED. Removal deletes the membership row, so there is no removed state to undo. Always raises. Re-admit somebody through invite_organisation_members_by_email.';

revoke execute on function public.reinstate_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.reinstate_organisation_member(uuid, uuid)  to authenticated;
