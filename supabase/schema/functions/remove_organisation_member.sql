-- public.remove_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. DELETES THE MEMBERSHIP ROW, RETURNS EVERY SEAT THE ACCOUNT HELD
-- FROM THIS ORGANISATION, releases any sponsorship riding on one, and CANCELS ANY
-- LIVE INVITATION addressed to the address this Organisation had on record for
-- them. Refuses to remove the last active admin. NOT idempotent, deliberately —
-- the second press raises.
--
-- REMOVAL DELETES THE RECORD (founder decision A29, 2026-08-14), SUPERSEDING THE
-- SOFT 'removed' FLAG. It used to stamp state = 'removed' and leave the row
-- standing forever, with reinstate_organisation_member as the way back. That made
-- every Organisation accumulate a permanent list of people who are not in it, on
-- the one screen an administrator uses to see who is: "It's a UI menace. I want the
-- record removed. It's easy enough to re-invite them." Re-admission is now an
-- ordinary invitation through invite_organisation_members_by_email — the same act
-- as admitting anybody else, with the same two-sided proof of the address —
-- rather than a second, narrower admin verb.
--
-- WHAT THAT COSTS, STATED PLAINLY. The membership row was also the record of the
-- relationship: when they joined, what role they held, and the address this
-- Organisation had for them (ADR-0057). Deleting it destroys all three. What
-- survives is the AUDIT ROW, which is why this function now writes the subject's
-- recorded address INTO the Organisation audit detail rather than leaving the
-- console to resolve it by joining to a table this statement is about to empty.
-- See the audit note at the foot of this function.
--
-- 'removed' AND removed_at ARE NOW VESTIGIAL. Both stay in the schema: dropping an
-- enum value means recreating a type used in a dozen predicates, which is real risk
-- for a tidy-up. Nothing writes either any more. Migration 0128 deletes the rows
-- that carried them.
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
-- REMOVAL ALSO CANCELS THEIR LIVE INVITATION, AND THAT IS WHAT KEEPS REMOVAL
-- MEANINGFUL (founder decision A29). Under the old soft flag,
-- accept_organisation_invitation refused a 'removed' account on any token, however
-- fresh — that refusal is the 2026-07-27 terminal-removal decision, and it is what
-- stopped a departed member letting themselves back in with a link they still had.
-- Deleting the row deletes that refusal too: with no membership row, an unredeemed
-- invitation to their own address is simply a valid invitation, and they readmit
-- themselves with no admin act at all. So removal cancels those invitations here,
-- in the same transaction, through revoke_organisation_invitation — the one writer,
-- so the cancellation is audited and any seat held for it goes back to the pool by
-- the same predicate as every other cancellation.
--
-- IT IS NOT A TOTAL GUARANTEE, AND THE COPY MUST NOT SAY IT IS. The match is on
-- the address THIS ORGANISATION HAS ON RECORD for them. A member who joined with no
-- confirmed address has none recorded, so there is nothing to match on and any
-- invitation they hold survives this call. A member invited at a second address
-- they also control is likewise unmatched. Those are real gaps; the console says so
-- rather than promising a completeness this cannot deliver.
--
-- THIS FUNCTION IS THE LONGEST LOCK CHAIN IN THE SLICE, AND IT IS WHAT FIXES THE
-- ORDER FOR EVERYTHING ELSE: ORGANISATION, then INVITATION, then LICENCE, then
-- STREAM_ENTITLEMENT. The organisation row is locked before the count, for the
-- write-skew reason spelled out in set_organisation_role: the last-admin guard
-- counts rows it does not write, so two concurrent removals of DIFFERENT admins
-- both pass and leave zero active admins — a state no RPC can recover from, because
-- is_organisation_admin gates invitation and every seat write. The invitation
-- cancellation sits at the level invite_organisation_members_by_email established,
-- BELOW the organisation row and ABOVE the seats. The sweep then locks the seats it
-- is about to unassign, and the helper locks the entitlement it is about to write.
-- No function in this slice acquires those four in any other order.
--
-- REMOVAL FREEING THE SEAT IS ONLY HALF THE INVARIANT. This sweep returns the
-- seats; founder decision D8 is what keeps them returned, by requiring an ACTIVE
-- organisation membership in sponsor_stream_seat and in the organisation arm of
-- assign_licence. Without that guard an admin could remove somebody and re-seat
-- the same removed account in the next call with no error, and D1 would be a
-- gesture rather than a rule. A deleted row satisfies that guard the same way a
-- 'removed' one did: it is not an ACTIVE membership.
--
-- IT NEVER REPORTS SUCCESS FOR A REMOVAL THAT DID NOT HAPPEN, AND THE SECOND PRESS
-- NOW RAISES. Under the soft flag there were two prior states and they were treated
-- differently: no membership row raised, an already-removed member returned
-- silently. The delete collapses them into one, and the raise is the arm that
-- survives (founder decision A29). A mistyped account id, an account belonging to a
-- different Organisation, and a member somebody already removed are now
-- indistinguishable from here — and the honest answer to all three is that this
-- call changed nothing. Returning success would let a mistyped id report a removal
-- that never happened, with a corroborating audit entry, which is a bug that hides
-- itself. Callers wanting idempotence must read the roster first.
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
    v_role        public.organisation_role;
    v_contact     text;
    v_seat        record;
    v_invite      record;
    v_detail      jsonb;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'remove_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    -- READ BEFORE DELETE, and read everything the audit row and the invitation
    -- cancellation need. After the DELETE below there is nothing left to resolve
    -- these from: the role and the recorded address live on this row and nowhere
    -- else.
    select m.role, m.contact_email
      into v_role, v_contact
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = p_account_id;
    -- FOUND rather than a null test on either variable: contact_email is legitimately
    -- null for a member with no address on record, so a null test would raise on a
    -- member who is really there.
    if not found then
        raise exception 'remove_organisation_member: % has no membership row in % — either the id is wrong, or they have already been removed and the record is gone',
            p_account_id, p_organisation_id;
    end if;

    select count(*) into v_admins
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.role = 'admin' and m.state = 'active'
       and m.account_id <> p_account_id;
    if v_admins = 0 then
        raise exception 'remove_organisation_member: refusing to remove the last active admin';
    end if;

    -- LOCK ORDER STEP 2 — INVITATION. A29: cancel every live invitation addressed to
    -- the address on record for this member, so deleting the membership row does not
    -- hand them a self-service way back in (see the header). Delegated to
    -- revoke_organisation_invitation rather than written out here: it is the ONE
    -- writer of revoked_at, it audits the cancellation, and a seat held for that
    -- invitation goes back to the pool through _organisation_invitation_is_live
    -- going false, exactly as it does when an admin presses Cancel.
    --
    -- Only ADDRESSED invitations can match, because addressee_email is null on a
    -- cohort link — which is correct as well as incidental: a cohort link names
    -- nobody, so it is not "their" invitation to cancel. A22 retired minting them
    -- and 0123 revoked the live ones, so there are none left anyway.
    if v_contact is not null then
        for v_invite in
            select i.id
              from public.organisation_invitation i
             where i.organisation_id = p_organisation_id
               and i.addressee_email = v_contact
               and public._organisation_invitation_is_live(i.id)
             order by i.created_at, i.id
        loop
            perform public.revoke_organisation_invitation(v_invite.id::text);
        end loop;
    end if;

    -- D1: the seat sweep. Every organisation seat this account held goes back to
    -- the pool, and the shared helper decides what that means for the entitlement
    -- riding on each one.
    --
    -- LOCK ORDER STEP 3 — LICENCE, after the organisation row and the invitations
    -- above and before the helper's entitlement lock. The cursor query locks the rows
    -- it is about to unassign: without it the sweep enumerates an unlocked snapshot,
    -- and a concurrent assignment committing after that snapshot leaves the removed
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

    -- THE DELETE, AFTER THE SWEEP. The sweep and the helper both read the account,
    -- never the membership row, so the order is not a correctness requirement — but
    -- it keeps the row alive for every read that precedes it, and a future guard
    -- added to either that DOES consult the membership will behave the way its
    -- author expects.
    delete from public.organisation_membership
     where organisation_id = p_organisation_id
       and account_id = p_account_id;

    -- THE AUDIT ROW CARRIES THE SUBJECT'S ADDRESS, AND THAT IS A REVERSAL (founder
    -- decision A29, 2026-08-14; ADR-0059). Carl: "We definitely need the name.
    -- Nobody will accept an audit trail where things are just going up and down, but
    -- not for which person."
    --
    -- The console resolved a subject by joining the audit row's account_id to the
    -- LIVE members table (accountLabel in web/console/views.js). That was always the
    -- defect — an audit row is a record of what was true at the time, and resolving
    -- it against current state means it changes its mind — and the delete above only
    -- makes it visible: with the membership row gone the join finds nothing and the
    -- row renders a bare UUID.
    --
    -- CAPTURED AT WRITE TIME, AND ONLY HERE. A29 wrote it to organisation_audit_log and
    -- deliberately not to public.audit_log, on the reasoning that audit_log "is not
    -- erasable through any RPC, so an address written there outlives every erasure
    -- ADR-0057 promises."
    --
    -- A41 (2026-08-15) MERGED THE TWO LOGS, WHICH MEANS THAT CARVE-OUT CANNOT STAND AS
    -- WRITTEN, AND THE HONEST THING IS TO SAY WHAT REPLACED IT RATHER THAN LET THE
    -- SENTENCE QUIETLY GO FALSE. Carl: "there's only one audit log. I never approved a
    -- separate audit log for an organization." There is one table now, it is retained, and
    -- this address goes into it.
    --
    -- WHAT MAKES THAT DEFENSIBLE IS NOT THE OLD SENTENCE BUT THE CARVE-OUT CARL SETTLED:
    -- erasure clears the TRANSACTIONAL environment, and the AUDIT environment is retained
    -- for child-safety traceability, never used to populate a list and never used to
    -- contact anybody (ADR-0057 §8, as amended 2026-08-17). A29's argument was that the
    -- address was safe because it sat in an erasable log. It never was erasable — nothing
    -- has ever deleted an audit row in this schema, in either table — so the merge did not
    -- take away a protection that existed; it removed a distinction that was already only
    -- on paper, and forced the real justification into the open.
    --
    -- THREE THINGS THAT DID NOT CHANGE, AND ONE THAT DID:
    --   unchanged  ONE writer, and it is this one. A29's reasoning is untouched and is the
    --              reason the set stays this narrow: the narrower it is, the more
    --              defensible the retention, and widening it to every action would make
    --              this log a second address book. An invitee's address still never lands
    --              here; nor does an administrator's message text.
    --   unchanged  Why it is here at all. Removal DELETES the membership row (ADR-0059), so
    --              the console can no longer resolve who a row was about by joining to the
    --              live members table — it renders a bare UUID. Carl: "We definitely need
    --              the name. Nobody will accept an audit trail where things are just going
    --              up and down, but not for which person."
    --   unchanged  Captured at write time and never updated.
    --   CHANGED    Retention. It is now held under audit retention, which is INDEFINITE
    --              until a policy lands. ADR-0059 §5 recorded that period as owed and did
    --              not invent one; it is backlogged as A42, with a retention column of its
    --              own. The console copy says so plainly rather than promising an erasure
    --              that does not happen — see the removal dialog in web/console/actions.js.
    --
    -- NULL WHEN THERE WAS NOTHING ON RECORD. jsonb_build_object writes a JSON null,
    -- which renderAuditDetail skips, so the row reads exactly as it did before rather
    -- than printing an empty label. A member with no address on record is a member
    -- this audit row cannot name, and it says nothing rather than something false.
    v_detail := jsonb_build_object('account_id', p_account_id, 'role', v_role);

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        v_detail || jsonb_build_object('subject_address', v_contact),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'A29 — admin removes a member: the membership row is DELETED, not flagged. Returns every organisation seat they held, releasing any sponsorship riding on one through the shared helper, and CANCELS every live invitation addressed to the address this Organisation had on record for them — without which a departed member readmits themselves on a link they already hold, since a deleted row cannot refuse an accept the way a ''removed'' one did. That cancellation cannot cover a member with no address on record, and the console says so. Bringing somebody back is an ordinary invitation, not a second admin verb: reinstate_organisation_member is retired. NOT idempotent — a second press raises, because a mistyped account id and an already-removed member are now the same state and reporting success for either would be a removal that never happened. Locks the organisation row so two concurrent removals cannot strand the organisation with zero admins, then the invitations, then the seats the sweep is about to unassign so a concurrent assignment cannot leave a removed member holding a funded one. Keeping them returned is founder decision D8''s active-membership guard in sponsor_stream_seat and assign_licence, not this function. The audit row carries the subject''s recorded address, captured at write time, because the membership row it used to be resolved from no longer exists (ADR-0059). Since A41 (0133) there is ONE audit log and that address is held under audit retention, which is indefinite until A42 lands a retention column: what makes it defensible is the founder''s settled carve-out — erasure clears the TRANSACTIONAL environment, the AUDIT environment is retained for child-safety traceability and is never used to contact anybody — and not A29''s original claim that it sat in an erasable log, which was never true of either table. This is still the ONLY writer permitted to store a person''s address in the audit log.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
