-- public.remove_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. Stamps 'removed'. Refuses to remove the last active admin.
-- Idempotent.
--
-- THIS BODY IS REBUILT IN PLACE LATER IN THE SLICE, and that is deliberate.
-- Founder decision D1, 2026-07-28: removal frees the seat AND releases the
-- sponsorship riding on it. The sweep that does so reads licence.organisation_id
-- and licence.product and calls _release_sponsored_receive — none of which exist
-- yet. The rebuild adds the sweep between the state stamp and the audit append;
-- nothing written here is removed by it.
--
-- THE ORGANISATION ROW IS LOCKED BEFORE THE COUNT, for the same write-skew reason
-- spelled out in set_organisation_role: the last-admin guard counts rows it does
-- not write, so two concurrent removals of DIFFERENT admins both pass and leave
-- zero active admins — a state no RPC can recover from, because
-- is_organisation_admin gates reinstatement, invitation and every seat write.
--
-- IT NEVER REPORTS SUCCESS FOR A REMOVAL THAT DID NOT HAPPEN. The prior state is
-- resolved first: no membership row at all raises (a mistyped account id, or an
-- account belonging to a different organisation, must not come back as success
-- with a corroborating audit entry); an already-removed member returns silently,
-- which is what idempotent means here and is why it audits nothing the second
-- time. Only a genuine state change appends. That is remove_member.sql's pattern,
-- and reinstate_organisation_member's.
--
-- REMOVAL IS TERMINAL, and it deliberately does NOT reset role. The removed row
-- keeps whatever role it held, because the row is a record of what this account
-- was, and rewriting it would lose that. Normalising the role is
-- reinstate_organisation_member's job — it brings the account back as 'member'
-- whatever it was, so a departed admin cannot recover governance by being let
-- back in. Nothing else in the system reads role on a 'removed' row:
-- is_organisation_admin requires state = 'active', set_organisation_role only
-- ever touches an ACTIVE row, and accept_organisation_invitation refuses a
-- removed account outright.
-- ---------------------------------------------------------------------------
create or replace function public.remove_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins      int;
    v_prior_state public.organisation_member_state;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'remove_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = p_account_id;
    if v_prior_state is null then
        raise exception 'remove_organisation_member: % has no membership row in %',
            p_account_id, p_organisation_id;
    end if;
    if v_prior_state = 'removed' then
        return;   -- idempotent: already gone, nothing changed, nothing audited
    end if;

    select count(*) into v_admins
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.role = 'admin' and m.state = 'active'
       and m.account_id <> p_account_id;
    if v_admins = 0 then
        raise exception 'remove_organisation_member: refusing to remove the last active admin';
    end if;

    update public.organisation_membership
       set state = 'removed', removed_at = now()
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state <> 'removed';

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id)
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'ADR-0055 — admin removes a member (state -> removed; terminal for every invitation token). Role is deliberately NOT reset: reinstate_organisation_member normalises it to member on the way back in. Raises on an account with no membership row; an already-removed member is a silent no-op. Locks the organisation row so two concurrent removals cannot strand the organisation with zero admins.';

revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
