-- public.reinstate_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- reinstate_organisation_member(organisation_id, account_id)
--
-- THE ONLY PATH FROM 'removed' BACK TO 'active'. Founder decision, 2026-07-27:
-- removal is terminal for every invitation token, however fresh, so readmission
-- has to be a named admin act rather than something a departed member can do to
-- themselves by finding a link. accept_organisation_invitation refuses a removed
-- account outright and has no timestamp comparison to game.
--
-- IT RESTORES MEMBERSHIP AS 'member', WHATEVER THE ROLE WAS AT REMOVAL. This is
-- the safe default and it is deliberate. Removal does not reset role, so a
-- removed admin's row still reads 'admin'; if reinstatement preserved that, an
-- admin who was removed for cause would recover full seat and sponsorship
-- control the moment somebody let them back in. Re-granting admin is a separate,
-- deliberate set_organisation_role call, which is audited on its own.
--
-- IT DOES NOT RESET joined_at. Founder decision D5, 2026-07-28: joined_at means
-- ORIGINAL TENURE. An earlier draft stamped it now() alongside the state, which
-- destroyed the only record of when the member first joined and pushed every
-- readmitted member to the end of list_organisation_members' `order by
-- m.joined_at` carrying a timestamp indistinguishable from a fresh join. It also
-- contradicted the sibling function: remove_organisation_member preserves role on
-- the removed row precisely because "the row is a record of what this account
-- was", and the same argument applies verbatim here. If a rejoin instant is ever
-- genuinely wanted, it is a separate reinstated_at column, not a clobber of this
-- one. removed_at IS cleared, because it is a record of a removal that has been
-- undone; joined_at is a record of a join that still stands.
--
-- Admin-gated, and idempotent in both directions: the UPDATE is filtered on
-- state = 'removed', so re-calling it on somebody already active changes
-- nothing — in particular it cannot demote an active admin to 'member'. It takes
-- the same organisation-row lock its two siblings take, in the same order, so a
-- reinstatement cannot interleave with a concurrent removal or demotion and the
-- three can never deadlock against one another.
--
-- Fails loud when there is no membership row at all. Reinstatement readmits
-- somebody who was in; it is not a back door for minting a membership without an
-- invitation. Use invite_organisation_members_by_email for that (cohort mint is
-- retired — A22).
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
declare
    v_prior_state public.organisation_member_state;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'reinstate_organisation_member: caller is not an admin of %', p_organisation_id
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
        raise exception 'reinstate_organisation_member: % has no membership row in %; mint an invitation instead',
            p_account_id, p_organisation_id;
    end if;

    -- ADR-0057 — THE CONTACT COLUMNS ARE DELIBERATELY UNTOUCHED HERE. Removal does
    -- not erase the recorded address (ADR-0057 §6), so there is nothing to put
    -- back, and re-reading one off the account on readmission would be a fresh,
    -- unasked-for collection that also silently replaced a dated record with a
    -- newer value. The write-once ratchet would refuse it anyway; not writing is
    -- the honest version of the same rule.
    update public.organisation_membership
       set state      = 'active',
           removed_at = null,
           role       = 'member'
           -- joined_at is deliberately NOT written. See the note above.
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state = 'removed';   -- idempotent, and never touches an active admin

    if v_prior_state = 'removed' then
        perform public._audit_append(
            null, 'organisation.member_reinstated', 'organisation', p_organisation_id,
            jsonb_build_object('account_id', p_account_id, 'role', 'member')
        );
        perform public._organisation_audit_append(
            p_organisation_id,
            'organisation.member_reinstated',
            jsonb_build_object('account_id', p_account_id, 'role', 'member')
        );
    end if;
end;
$$;

comment on function public.reinstate_organisation_member(uuid, uuid) is
    'ADR-0055 — admin readmits a removed member. The ONLY path from removed back to active, because removal is terminal for every invitation token. Restores the membership as ''member'' whatever the role was at removal, so a removed admin does not recover governance by being let back in; re-granting admin is a separate set_organisation_role call. Does NOT reset joined_at: that stamp is original tenure, so a readmitted member does not sort as a fresh joiner. Admin-gated and idempotent; raises when there is no membership row.';

revoke execute on function public.reinstate_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.reinstate_organisation_member(uuid, uuid)  to authenticated;
