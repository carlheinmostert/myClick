-- public.reset_test_organisation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; do NOT add a migration to change it.
--
-- A19 portal E2E — tear a single flagged test Organisation back to a known baseline
-- before a case runs. Orchestrates the existing admin primitives (never hand-deletes
-- membership / invitation rows except where no RPC exists for a pointer cleanup),
-- so every consent / sponsorship invariant those primitives own is preserved.
--
-- THE HARD BOUNDARY. Raises for ANY Organisation whose is_test_rig is not TRUE.
-- That is the whole reason migration 0126's flag exists: a destructive reset must
-- be structurally incapable of touching a real school.
--
-- BASELINE after a successful reset:
--   - founding admin membership remains (created_by, active admin)
--   - every other membership row is DELETED (remove_organisation_member, A29 --
--     it no longer stamps a 'removed' flag, so the roster really is empty rather
--     than full of tombstones the next case would have to read past)
--   - every live invitation is revoked (revoke_organisation_invitation)
--   - every organisation seat is unassigned and any held_for pointer cleared
--     (revoke_licence for assigned seats so sponsorship is released; then a gated
--     pointer clear for lapsed holds — see _seat_is_spare)
--   - every open seat-change request is withdrawn
--   - the Organisation itself, its subscription seat counts, and its audit log
--     rows are left alone (audit is append-only forever; seats stay in the pool)
--
-- Acts AS the founding admin via a transaction-local request.jwt.claim.sub so the
-- reused primitives' admin gates resolve. Idempotent: an already-clean flagged
-- Organisation is a no-op success. service_role EXECUTE only.

create or replace function public.reset_test_organisation(p_organisation_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_is_rig    boolean;
    v_founder   uuid;
    v_prior_sub text := current_setting('request.jwt.claim.sub', true);
    r_invite    record;
    r_member    record;
    r_seat      record;
    r_request   record;
begin
    if p_organisation_id is null then
        raise exception 'reset_test_organisation: organisation id must not be null';
    end if;

    select o.is_test_rig, o.created_by
      into v_is_rig, v_founder
      from public.organisation o
     where o.id = p_organisation_id;
    if v_is_rig is distinct from true then
        raise exception
          'reset_test_organisation: organisation % is not a test-rig Organisation (is_test_rig is not true) — refusing to reset',
          p_organisation_id;
    end if;
    if v_founder is null then
        raise exception
          'reset_test_organisation: organisation % has no created_by — refusing to reset',
          p_organisation_id;
    end if;

    -- Act AS the founding admin so admin-gated primitives resolve.
    perform set_config('request.jwt.claim.sub', v_founder::text, true);

    -- (1) Revoke every LIVE invitation. Held seats become spare via
    --     _organisation_invitation_is_live going false (_seat_is_spare).
    for r_invite in
        select i.id
          from public.organisation_invitation i
         where i.organisation_id = p_organisation_id
           and i.revoked_at is null
           -- Addressed live OR leftover cohort links (A22 retired minting, but a
           -- pre-0123 row could still be unrevoked until this reset kills it).
           and (
                public._organisation_invitation_is_live(i.id)
             or (i.addressee_email is null
                 and i.expiry >= now()
                 and (i.max_uses is null or i.used_count < i.max_uses))
           )
    loop
        perform public.revoke_organisation_invitation(r_invite.id::text);
    end loop;

    -- (2) Remove every member EXCEPT the founder. remove_organisation_member
    --     returns their seats, releases sponsorship, cancels any live invitation to
    --     their recorded address, and DELETES the row (A29).
    --
    --     NOT filtered on state = 'active' any more. remove_organisation_member
    --     raises when there is no row, and it deletes whatever row it finds -- so a
    --     vestigial 'removed' row left over from before A29 would survive an
    --     active-only sweep and the baseline this function promises would be false.
    --     Enumerating every non-founder row and deleting it is the honest reading of
    --     "every other membership is deleted".
    for r_member in
        select m.account_id
          from public.organisation_membership m
         where m.organisation_id = p_organisation_id
           and m.account_id is distinct from v_founder
    loop
        perform public.remove_organisation_member(p_organisation_id, r_member.account_id);
    end loop;

    -- (3) Unassign every still-assigned Organisation seat through revoke_licence
    --     so sponsorship release stays in one copy. Then clear stale held_for
    --     pointers (revoking an invitation leaves the pointer set; writers that
    --     re-assign need it null — see _seat_is_spare).
    for r_seat in
        select l.id
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.assignee_id is not null
    loop
        perform public.revoke_licence(r_seat.id);
    end loop;

    update public.licence
       set held_for_invitation_id = null
     where organisation_id = p_organisation_id
       and held_for_invitation_id is not null
       and assignee_id is null;

    -- (4) Withdraw every open seat-change request (basket).
    for r_request in
        select q.id
          from public.organisation_seat_change_request q
         where q.organisation_id = p_organisation_id
           and q.state = 'open'
    loop
        perform public.withdraw_organisation_seat_change_request(r_request.id);
    end loop;

    perform set_config('request.jwt.claim.sub', coalesce(v_prior_sub, ''), true);
end;
$$;

comment on function public.reset_test_organisation(uuid) is
    'A19 portal E2E — tear a single flagged test Organisation back to baseline (founder admin only; invitations revoked; every other membership row DELETED per A29; seats unassigned; open basket withdrawn). RAISES for any Organisation where organisation.is_test_rig is not TRUE. SECURITY DEFINER; acts AS created_by via a transaction-local request.jwt.claim.sub; idempotent; service_role EXECUTE only.';

revoke execute on function public.reset_test_organisation(uuid) from public, anon, authenticated;
grant  execute on function public.reset_test_organisation(uuid) to service_role;
