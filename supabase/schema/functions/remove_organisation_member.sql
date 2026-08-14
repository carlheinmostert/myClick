-- public.remove_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. Stamps 'removed', RETURNS EVERY SEAT THE ACCOUNT HELD FROM THIS
-- ORGANISATION, and releases any sponsorship riding on one. Refuses to remove the
-- last active admin. Idempotent.
--
-- THE SEAT SWEEP IS THE POINT (founder decision D1, 2026-07-28). An earlier draft
-- left seat reclamation as a separate admin act, which meant an administrator
-- could remove a sponsored parent and the school would keep paying for a seat
-- held by somebody it had removed, while that person kept receiving every photo
-- published to every Click they were still in — nothing would notice, because
-- _stream_entitlement_admits gates on entitlement status alone and there is no
-- trigger on public.licence. The same held for a removed staffer, whose
-- photographer seat kept redirecting their publishes onto the school's Flow pool
-- and kept contributing 200 GB to the pool's bundle.
--
-- ONE LOOP HANDLES BOTH PRODUCTS. Each seat is unassigned and then passed to
-- _release_sponsored_receive, which reads the seat's own product: a streaming
-- seat releases the sponsorship riding on it (restoring the parent's
-- pre-sponsorship state, per D2, unless another organisation's seat still funds
-- them, per D3), and a photographer seat is simply returned to the pool because
-- the helper does nothing for one. There is no second code path to keep in step.
--
-- The unassign comes BEFORE the helper call, matching every other writer. The
-- helper excludes the seat it was handed from its own survivor check either way,
-- so the order is a consistency choice rather than a correctness one — but a
-- reader should not have to work that out.
--
-- THIS FUNCTION IS THE LONGEST LOCK CHAIN IN THE SLICE, AND IT IS WHAT FIXES THE
-- ORDER FOR EVERYTHING ELSE: ORGANISATION, then LICENCE, then STREAM_ENTITLEMENT.
-- The organisation row is locked before the count, for the write-skew reason
-- spelled out in set_organisation_role: the last-admin guard counts rows it does
-- not write, so two concurrent removals of DIFFERENT admins both pass and leave
-- zero active admins — a state no RPC can recover from, because
-- is_organisation_admin gates reinstatement, invitation and every seat write. The
-- sweep then locks the seats it is about to unassign, and the helper locks the
-- entitlement it is about to write. No function in this slice acquires those three
-- in any other order.
--
-- REMOVAL FREEING THE SEAT IS ONLY HALF THE INVARIANT. This sweep returns the
-- seats; founder decision D8 is what keeps them returned, by requiring an ACTIVE
-- organisation membership in sponsor_stream_seat and in the organisation arm of
-- assign_licence. Without that guard an admin could remove somebody and re-seat
-- the same removed account in the next call with no error, and D1 would be a
-- gesture rather than a rule.
--
-- IT NEVER REPORTS SUCCESS FOR A REMOVAL THAT DID NOT HAPPEN. The prior state is
-- resolved first: no membership row at all raises (a mistyped account id, or an
-- account belonging to a different organisation, must not come back as success
-- with a corroborating audit entry); an already-removed member returns silently,
-- which is what idempotent means here and is why it sweeps nothing and audits
-- nothing the second time.
--
-- REMOVAL IS TERMINAL, and it deliberately does NOT reset role. The removed row
-- keeps whatever role it held, because the row is a record of what this account
-- was, and rewriting it would lose that. Normalising the role is
-- reinstate_organisation_member's job — it brings the account back as 'member'
-- whatever it was, so a departed admin cannot recover governance by being let
-- back in. Reinstatement does NOT return the seats either: a readmitted member is
-- re-seated deliberately through assign_licence or sponsor_stream_seat, which is
-- the same two-sided discipline every other grant follows.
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
    v_seat        record;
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

    -- ADR-0057 §6 — THE RECORDED ADDRESS IS NOT ERASED HERE, and that was a
    -- deliberate reversal. Erasing it left a removed member reading exactly like
    -- one who never had an address: a raw UUID beside "No address on record",
    -- which is false, and this is the row an admin uses to work out who they just
    -- ejected. It was not a privacy control either -- reinstatement re-read the
    -- address straight back off the account, so the erasure was one click deep
    -- against the only party it constrained.
    --
    -- The address is a historical fact about a relationship, exactly like the
    -- membership row it sits on, and the two end together: close_account erases
    -- both this and every other Organisation's copy.
    update public.organisation_membership
       set state      = 'removed',
           removed_at = now()
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state <> 'removed';

    -- D1: the seat sweep. Every organisation seat this account held goes back to
    -- the pool, and the shared helper decides what that means for the entitlement
    -- riding on each one.
    --
    -- LOCK ORDER STEP 2 — LICENCE, after the organisation row above and before the
    -- helper's entitlement lock. The cursor query locks the rows it is about to
    -- unassign: without it the sweep enumerates an unlocked snapshot, and a
    -- concurrent assignment committing after that snapshot leaves the removed
    -- member holding a funded seat — exactly what D1 exists to prevent. The stable
    -- `created_at, id` order matters for the same reason it does in
    -- sync_organisation_subscription: two multi-row lock steps must never take
    -- their rows in opposite orders. (The organisation lock already serialises two
    -- sweeps of the same organisation; the ordering is what keeps that true if the
    -- organisation lock is ever narrowed.)
    for v_seat in
        select l.id
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.assignee_id = p_account_id
         order by l.created_at, l.id
           for update
    loop
        update public.licence set assignee_id = null where id = v_seat.id;
        perform public._release_sponsored_receive(v_seat.id, p_account_id);
    end loop;

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id)
    );
    perform public._organisation_audit_append(
        p_organisation_id,
        'organisation.member_removed',
        jsonb_build_object('account_id', p_account_id)
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'ADR-0055 — admin removes a member (state -> removed; terminal for every invitation token) AND returns every organisation seat they held, releasing any sponsorship riding on one through the shared helper. Role is deliberately NOT reset: reinstate_organisation_member normalises it to member on the way back in, and does not return the seats. Raises on an account with no membership row; an already-removed member is a silent no-op. Locks the organisation row so two concurrent removals cannot strand the organisation with zero admins, then locks the seats the sweep is about to unassign so a concurrent assignment cannot leave a removed member holding a funded one. Keeping them returned is founder decision D8''s active-membership guard in sponsor_stream_seat and assign_licence, not this function.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
