-- public.revoke_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- revoke_organisation_invitation(token)
-- Admin-gated kill switch. Idempotent: re-revoking matches zero rows, raises
-- nothing, and preserves the ORIGINAL revoked_at stamp. A revoked invitation
-- fails peek (silently) and accept (loudly).
--
-- IT CANCELS BOTH KINDS, AND NEEDED NO CHANGE TO DO SO (register decision 3). It
-- resolves the organisation off the row and gates on admin, neither of which cares
-- whether the row names an addressee — so it kills a cohort link and an ADDRESSED
-- invitation with the same body. Only the reading changes: revoking a cohort link
-- kills a credential that may be in many hands, and revoking an addressed
-- invitation cancels one named person's way in. The console shows the second as
-- 'Cancelled' on that person's row.
--
-- KILLING A BEARER CREDENTIAL IS AUDITED, exactly as minting one is. Every other
-- admin act in this task appends (created, member_joined, role_set,
-- member_removed, member_reinstated); an earlier draft left revoke as the single
-- unaudited one, so "was that leaked link ever killed, and by whom" was
-- unanswerable — revoked_at records the instant but there is no revoked_by column
-- and the audit log is the surface built for exactly that question. The append is
-- gated on a row actually changing, so the idempotent second revoke records
-- nothing, and the TOKEN IS NEVER IN THE DETAIL: the audit log is read by more
-- eyes than the invitation is, and a logged bearer token is a live credential.
-- The role and the redemption count are enough to identify which link was killed
-- without handing anybody a working one.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_organisation_invitation(p_invitation_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org     uuid;
    v_role    public.organisation_role;
    v_used    integer;
    v_revoked boolean := false;
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;

    select i.organisation_id, i.role, i.used_count
      into v_org, v_role, v_used
      from public.organisation_invitation i
     where i.id = p_invitation_token::uuid;
    if not found then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'revoke_organisation_invitation: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.organisation_invitation
       set revoked_at = now()
     where id = p_invitation_token::uuid
       and revoked_at is null;   -- idempotent: re-revoke is a no-op

    get diagnostics v_revoked = row_count;

    if v_revoked then
        perform public._audit_append(
            null, 'organisation.invitation_revoked', 'organisation', v_org,
            jsonb_build_object('role', v_role, 'used_count', v_used)
        );
        perform public._organisation_audit_append(
            v_org,
            'organisation.invitation_revoked',
            jsonb_build_object('role', v_role, 'used_count', v_used)
        );
    end if;
end;
$$;

comment on function public.revoke_organisation_invitation(text) is
    'ADR-0055 / register decision 3 — revokes an organisation invitation of EITHER kind (admin-gated, idempotent): a cohort link, or an addressed invitation, which the console shows as Cancelled on that person''s row. Unlike the Click pair, mint and revoke carry the SAME gate, so nobody can create an invitation they cannot kill. Audited on a genuine revoke only, and never with the token in the detail.';

revoke execute on function public.revoke_organisation_invitation(text) from public, anon;
grant execute on function public.revoke_organisation_invitation(text)  to authenticated;
