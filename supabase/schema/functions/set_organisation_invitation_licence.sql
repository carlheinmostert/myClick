-- public.set_organisation_invitation_licence
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_invitation_licence(organisation, invitation, product)
--
-- THE INVITED ROW'S LICENCE CONTROL. The same three-state select the members table
-- carries — None, Streaming, Photographer, where NULL means None — for somebody who
-- has been invited and has not arrived yet. Founder decision, 2026-08-09: "The
-- license should be assignable to a user in any state." An admin inviting forty
-- staff allocates every seat in one sitting and never comes back.
--
-- IT RESERVES AGAINST THE INVITATION, NOT AN ACCOUNT, and that is the whole of why
-- this could not simply be set_organisation_member_licence with a looser guard.
-- licence.assignee_id is a foreign key to an ACCOUNT; an invited person has no
-- organisation_membership row at all, because 0114 deliberately added no 'invited'
-- value to organisation_member_state (an invitation names an ADDRESS, not an
-- account). There was nothing to point the seat at. 0117 adds the column that gives
-- it something.
--
-- A NEW FUNCTION RATHER THAN A WIDENED set_organisation_member_licence. That
-- function takes an ACCOUNT and its whole body is about a member's active state; the
-- product argument is the only thing the two share. Widening it would mean a
-- nullable account plus a nullable invitation and a guard saying exactly one is
-- given — the signature change forcing a drop-and-create, which
-- list_organisation_member_rows' header warns about in its own words: "0018's grant
-- loss left create_account anon-executable for fourteen migrations... A NEW function
-- has no ACL to lose."
--
-- WHAT IT SHARES INSTEAD IS THE PART THAT MATTERS: _take_spare_seat. One pick, one
-- `skip locked`, one definition of spare, one no-spare sentence, used by both
-- controls. Two hand-written picks is how the pool comes to be counted one way for a
-- member and another way for an invitation, which is the over-allocation the
-- reservable seat exists to prevent.
--
-- A RESERVED SEAT CONSUMES FROM THE POOL IMMEDIATELY. It must, or an admin can
-- over-allocate and the "no seats left" rule this console is built on becomes a lie.
-- Everything that counts seats — the dashboard, the per-type availability, the
-- stepper floor, the D4 downgrade pre-flight, the surplus reclaim and the members
-- table's own spare pick — reads _seat_is_spare, so the reservation is out of the
-- pool everywhere the moment this function commits.
--
-- ADDRESSED INVITATIONS ONLY. Reserving against an unaddressed COHORT LINK is
-- meaningless and is refused: that link names nobody and is reusable, so the seat
-- would have no particular arrival to wait for and would bind to whichever
-- link-holder redeemed first. An addressed invitation is forced to max_uses = 1
-- (0114) and names exactly one person.
--
-- LIVE INVITATIONS ONLY. Holding a seat against a cancelled or expired invitation
-- would consume a seat for somebody who can no longer arrive — the pool leak this
-- design is built to avoid, arriving by the front door instead of the back.
--
-- AND NOT FOR SOMEBODY WHO ALREADY HOLDS THAT LICENCE, which is the third case of
-- the same rule (founder decision 2026-08-09; docs/data-model.md §7.8). At most one
-- PAID licence per (account, product), so such a reservation could never bind —
-- accept_organisation_invitation hands it back and the person joins seatless — and
-- until then it sits out of the pool for an arrival that cannot take it.
--
-- SO THE HELD SEAT IS OUTSIDE 0119'S INDEX AND INSIDE THE RULE, deliberately. The
-- index keys on assignee_id, and a reservation names an INVITATION, not an account;
-- reaching the account behind it needs a join to auth.users, which no partial unique
-- index can express, and liveness is now()-dependent, which 0117's own header rules
-- out of an index predicate. A stale pointer would also keep blocking a seat that
-- _seat_is_spare has already returned to the pool. So the rule is enforced for
-- reservations at the two moments a reservation can meet an account instead: here,
-- where one is created, and at redemption, where one is bound.
--
-- NO PRODUCT IS "RELEASE", AND IT IS A PLAIN UPDATE, NOT revoke_licence.
-- revoke_licence nulls assignee_id, which is already null on a reserved seat, so it
-- would be a no-op that looked like a release. Nothing rides on a reservation either
-- — a reserved streaming seat has lit NO entitlement, because the entitlement is
-- written at redemption — so _release_sponsored_receive correctly has nothing to do
-- here and is deliberately not called. That is the one asymmetry with the members
-- table's control worth knowing about.
--
-- SETTING THE PRODUCT ALREADY HELD WRITES NOTHING AND RAISES NOTHING, exactly as
-- re-selecting a member's current product does. The control is a three-state select
-- and re-choosing the current value must be a no-op.
--
-- IT IS AUDITED WITH THE ADMIN AS ACTOR, and that is why the redemption bind does
-- not need to be. _audit_append records auth.uid(), so the entitlement rows written
-- at redemption name the INVITEE — correct, they performed that act — and this pair
-- of events is what records the ADMIN's decision to allocate the seat in the first
-- place. Without it, "who gave this person a seat" would be unanswerable for every
-- seat allocated before arrival. revoke_organisation_invitation's header records
-- what it cost to be the one admin act that did not append.
--
-- LOCK ORDER: ORGANISATION, then LICENCE (inside _take_spare_seat, and on the
-- release path here). The organisation row is taken first so this is serialised
-- against a concurrent admin doing the same thing, against a member removal, and
-- against invite_organisation_members_by_email, which takes the same row.
--
-- ===========================================================================
-- A28 (2026-08-14) — THIS IS ALSO WHERE A HELD-BACK INVITATION EMAIL IS RELEASED
-- ===========================================================================
-- invite_organisation_members_by_email now reserves at mint, and an address it could
-- not seat is MINTED AND UNSENT: email_state = 'awaiting_seat', the promised product
-- on the row, the reason beside it. The founder's rule for those rows is that "they
-- go the moment a seat is reserved for them", and this function is the only thing
-- that reserves one — so releasing the email is part of reserving, not a separate
-- act somebody has to remember.
--
-- TWO PRESSES RELEASE IT, AND THE SECOND ONE IS THE ESCAPE HATCH:
--
--   a product   the seat is reserved, the promise is kept, and the email is queued
--               naming that licence.
--   None        the administrator has decided this person gets no licence after all.
--               The invitation is still a real invitation, so it is queued and goes
--               with copy that names no licence. Without this branch a held row would
--               be a dead row: waiting forever for a seat nobody intends to give it.
--
-- IT NEVER QUEUES A MAIL PROMISING A SEAT IT DID NOT TAKE, which is the invariant the
-- whole of A28 turns on. The release below sits AFTER the reservation is written, on
-- the same transaction, so a no-spare raise from _take_spare_seat takes the release
-- with it.
--
-- THE REFUSAL RULES MOVED TO _organisation_seat_reservation_refusal, because the mint
-- now needs the same two answers and a rule enforced at one door and not the other is
-- a seat taken out of the pool for an arrival that cannot take it. This function
-- RAISES what that helper returns — an administrator pressed a control that cannot do
-- what it says — while the mint records it on the row and holds that one email.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_invitation_licence(
    p_organisation_id uuid,
    p_invitation_id   uuid,
    p_product         public.licence_product
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_invitation public.organisation_invitation%rowtype;
    v_current    record;
    v_spare      uuid;
    v_refusal    text;
    v_held_email boolean := false;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'set_organisation_invitation_licence: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select * into v_invitation
      from public.organisation_invitation i
     where i.id = p_invitation_id
       and i.organisation_id = p_organisation_id;

    if not found then
        raise exception 'set_organisation_invitation_licence: invitation % does not belong to organisation %',
            p_invitation_id, p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- See the header: a cohort link names nobody, so a seat held against it has no
    -- arrival to wait for and would bind to whichever link-holder redeemed first.
    --
    -- A30 QUALIFIES THIS ON addressee_email_forgotten_at, and the qualification is
    -- about the SENTENCE rather than about the outcome. Since the retention sweep
    -- landed, a null addressee_email has two meanings: a cohort link that never had
    -- one, and a dead invitation whose address we let go thirty days after it died.
    -- Both are refused either way — the second falls through to the liveness guard
    -- immediately below and is refused there. But refused with the RIGHT WORDS: telling
    -- an administrator that the invitation they addressed to one parent last month "is
    -- a shareable link rather than an invitation to one person" is a sentence they
    -- cannot act on and cannot even recognise. A swept row hears "that invitation has
    -- been cancelled, has expired, or has already been accepted", which is true.
    if v_invitation.addressee_email is null
       and v_invitation.addressee_email_forgotten_at is null then
        raise exception 'set_organisation_invitation_licence: invitation % is a shareable link rather than an invitation to one person, so a seat cannot be held for it. Invite them by address first.',
            p_invitation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- Cancelled, expired, or already redeemed. Holding a seat for somebody who can
    -- no longer arrive is the pool leak this design exists to avoid.
    if not public._organisation_invitation_is_live(p_invitation_id) then
        raise exception 'set_organisation_invitation_licence: that invitation has been cancelled, has expired, or has already been accepted, so a seat cannot be held for it'
            using errcode = 'insufficient_privilege';
    end if;

    -- LOCK ORDER STEP 2 — LICENCE. The seat currently held for this invitation, if
    -- any, locked before it is read, so a concurrent release and a concurrent
    -- product change cannot both believe they won.
    select l.id, l.product into v_current
      from public.licence l
     where l.held_for_invitation_id = p_invitation_id
       for update;

    -- Re-selecting the product already held: no write, no audit row, no churn.
    if v_current.id is not null and p_product is not null and v_current.product = p_product then
        return;
    end if;

    -- A SEAT IS NOT HELD FOR SOMEBODY WHO ALREADY HOLDS ONE (founder decision
    -- 2026-08-09; docs/data-model.md §7.8), AND A STREAMING SEAT IS NOT HELD FOR A
    -- PHOTOGRAPHER (A21). Both rules, and the sentences an administrator reads, live
    -- in _organisation_seat_reservation_refusal — A28 moved them there because the
    -- MINT now reserves too, and a rule enforced at one door and not the other takes a
    -- seat out of the pool for an arrival that cannot take it. That helper's header
    -- carries the full reasoning, including why neither sentence names the other
    -- Organisation (ADR-0055 §2.1).
    --
    -- HERE IT RAISES. An administrator pressed a control that cannot do what it says,
    -- and refusing at the moment they act is the only point at which they can do
    -- anything about it. The mint takes the same sentence and HOLDS that one
    -- invitation's email instead, because one such address in a pasted class list must
    -- not take the rest down with it.
    v_refusal := public._organisation_seat_reservation_refusal(
                     v_invitation.addressee_email, p_product);
    if v_refusal is not null then
        raise exception 'set_organisation_invitation_licence: %', v_refusal
            using errcode = 'insufficient_privilege';
    end if;

    -- Hand back whatever is held, whether this is a release (no product) or a change
    -- of product. A plain UPDATE: see the header on why revoke_licence is wrong here
    -- and why no entitlement release is owed.
    if v_current.id is not null then
        update public.licence
           set held_for_invitation_id = null
         where id = v_current.id;

        perform public._audit_append(
            null, 'organisation.seat_reservation_released', 'organisation', p_organisation_id,
            jsonb_build_object('invitation_id', p_invitation_id,
                               'licence_id', v_current.id,
                               'product', v_current.product)
        );
        perform public._organisation_audit_append(
            p_organisation_id,
            'organisation.seat_reservation_released',
            jsonb_build_object('invitation_id', p_invitation_id,
                               'licence_id', v_current.id,
                               'product', v_current.product)
        );
    end if;

    -- A28. Whether this invitation's email is being HELD for want of a seat, read
    -- BEFORE anything changes it, so both exits below know whether they owe a release.
    -- coalesce, not a bare equality: email_state is NULL on every invitation minted
    -- before A20, and `null = 'awaiting_seat'` is NULL, which would leave this flag
    -- three-valued for no reason.
    v_held_email := coalesce(v_invitation.email_state, '') = 'awaiting_seat';

    if p_product is null then
        -- None on a held row is the escape hatch, not a no-op: see the header. The
        -- administrator has decided this person gets no licence, so the invitation
        -- stops waiting and goes out with copy that names none.
        if v_held_email then
            perform public._release_organisation_invitation_email_hold(p_invitation_id);
        end if;
        return;
    end if;

    -- The shared pick. Raises the shared no-spare sentence when the Organisation has
    -- none of that product left, which is a plain raise and never a 40001: the loser
    -- of a race must not retry.
    v_spare := public._take_spare_seat(p_organisation_id, p_product);

    -- Setting the reservation also CLEARS any dead one the picked seat still carried
    -- — _take_spare_seat may legitimately return a seat whose own invitation was
    -- cancelled or expired, and the pointer is simply overwritten here.
    update public.licence
       set held_for_invitation_id = p_invitation_id
     where id = v_spare;

    perform public._audit_append(
        null, 'organisation.seat_reserved', 'organisation', p_organisation_id,
        jsonb_build_object('invitation_id', p_invitation_id,
                           'licence_id', v_spare,
                           'product', p_product)
    );
    perform public._organisation_audit_append(
        p_organisation_id,
        'organisation.seat_reserved',
        jsonb_build_object('invitation_id', p_invitation_id,
                           'licence_id', v_spare,
                           'product', p_product)
    );

    -- A28. LAST, and on purpose: the reservation above is written first, so a no-spare
    -- raise takes this with it and no mail can ever promise a seat that was not taken.
    if v_held_email then
        perform public._release_organisation_invitation_email_hold(p_invitation_id);
    end if;
end;
$$;

comment on function public.set_organisation_invitation_licence(uuid, uuid, public.licence_product) is
    'Founder decision 2026-08-09 - the invited row''s three-state licence control (None / Streaming / Photographer), so an admin inviting forty staff allocates every seat in one sitting instead of coming back once each person joins. Reserves the seat against the INVITATION rather than an account, because an invited person has no membership row to point a seat at; 0117 adds licence.held_for_invitation_id for exactly this. The reservation CONSUMES FROM THE POOL IMMEDIATELY - every seat count in the console reads _seat_is_spare, so a held seat is out of the pool everywhere the moment this commits, and an admin cannot over-allocate. Admin-gated; refuses an unaddressed cohort link (it names nobody, so the seat would bind to whichever link-holder redeemed first), refuses a cancelled, expired or already-accepted invitation, and refuses to hold a seat for somebody who already holds a PAID licence of that product (docs/data-model.md §7.8) — that reservation could never bind, so it would sit out of the pool for an arrival that cannot take it. That last refusal never names the other Organisation. Shares _take_spare_seat with the members table''s control so the pool cannot be counted one way for a member and another for an invitation. No product RELEASES the seat with a plain update, not revoke_licence: a reservation has no assignee to null and has lit no entitlement, so nothing is owed to _release_sponsored_receive. Re-selecting the product already held writes nothing. Audited with the ADMIN as actor, which is what makes "who gave this person a seat" answerable, since the redemption that binds it records the invitee.';

revoke execute on function public.set_organisation_invitation_licence(uuid, uuid, public.licence_product) from public, anon;
grant  execute on function public.set_organisation_invitation_licence(uuid, uuid, public.licence_product)  to authenticated;
