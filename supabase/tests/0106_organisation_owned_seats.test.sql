-- 0106_organisation_owned_seats.test.sql
--
-- Contract under test:
--   A. sync_organisation_subscription mints the right seat counts per product.
--   B. It is idempotent on (provider, external_ref) — a replay does not duplicate.
--   C. An organisation ADMIN passes is_licence_owner for an org-owned seat;
--      a plain member and a stranger do not.
--   D. An admin can assign an org seat, and the assignee can accept it.
--   E. Reducing the seat count to at least the ASSIGNED count reclaims only
--      UNASSIGNED seats.
--   E2. Reducing a PHOTOGRAPHER count BELOW the assigned count RAISES, names the
--      product, and changes nothing (founder decision D4).
--   E3. The same for STREAMING, so the two products cannot diverge.
--   F. A non-admin cannot sync the organisation's subscription.
--   G. REGRESSION on the capture-escalation fix: adding product='photographer' to
--      the paid arm of _licence_applies_to_click must not break the thing it is
--      supposed to allow. A staffer holding an org PHOTOGRAPHER seat can still
--      accept_capture in a school Click. (The negative half — a streaming seat
--      must NOT admit — is asserted in 0108, where a sponsored parent exists.)
--   H. STRUCTURAL: sync_organisation_subscription locks the organisation row and
--      then the seat rows, in that order, so D4's pre-flight and the surplus
--      DELETE cannot be raced by a concurrent seat assignment.
--   I. THE OCCUPIED SLOT WINS (founder decision, 2026-08-06). assign_licence
--      REFUSES to re-point a seat another account already holds, stays an
--      idempotent no-op when re-assigned to the SAME account, and the refusal is
--      the occupied-slot guard rather than D8's membership guard wearing its
--      clothes. transfer_licence is the named way to move it, and still can.
--   J. propose_capture carries the SAME refusal on its bundled offer, because
--      without it an admin could defeat case I by offering the seat through the
--      other RPC instead. Re-offering a seat its holder already has is still a
--      no-op.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.admit_org_member(p_org uuid, p_account uuid)
returns void
language plpgsql as $$
begin
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (p_org, p_account, 'member', 'active');
end;
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_org    uuid;
    v_token  text;
    v_sub    uuid;
    v_sub2   uuid;
    v_lic    uuid;
    v_lic2   uuid;
    -- Cases I and J: the one photographer seat still unassigned after case E.
    v_lic3   uuid;
    v_click  uuid;
    v_ctok   text;
    v_cap    boolean;
    v_n      int;
    v_raised boolean;
    -- Case G parks the staffer's signup-trial licence here while it runs. See there.
    v_freeat timestamptz;
begin
    insert into auth.users (id, email) values
        (v_admin, 's-admin@test.local'),
        (v_staff, 's-staff@test.local'),
        (v_other, 's-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('s-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('s-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('s-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform pg_temp.admit_org_member(v_org, v_staff);
    -- A. Mint seats.
    perform pg_temp.become(v_admin);
    v_sub := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 3, 'A: expected 3 photographer seats, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 5, 'A: expected 5 streaming seats, got ' || v_n;

    -- B. Idempotent replay.
    v_sub2 := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    assert v_sub2 = v_sub, 'B: replay minted a second subscription';
    select count(*) into v_n from public.licence l where l.organisation_id = v_org;
    assert v_n = 8, 'B: replay duplicated seats, total is ' || v_n;

    -- C. Ownership predicate.
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' limit 1;
    perform pg_temp.become(v_admin);
    assert public.is_licence_owner(v_lic), 'C: org admin does not own an org seat';
    perform pg_temp.become(v_staff);
    assert not public.is_licence_owner(v_lic), 'C: plain member owns an org seat';
    perform pg_temp.become(v_other);
    assert not public.is_licence_owner(v_lic), 'C: stranger owns an org seat';

    -- D. Assign and accept.
    perform pg_temp.become(v_admin);
    perform public.assign_licence(v_lic, v_staff);
    perform pg_temp.become(v_staff);
    perform public.accept_licence(v_lic);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'D: seat not assigned to the staffer';

    -- E. Shrink DOWN TO the assigned count: the assigned seat survives and an
    --    unassigned one is reclaimed. One photographer seat is assigned (v_lic,
    --    case D), so 3 -> 2 is legal and deletes exactly one unassigned seat.
    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 2, 'E: expected 2 photographer seats after shrink, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'E: shrink reclaimed the ASSIGNED seat';

    -- E2. Shrink BELOW the assigned count: raise, name the product, change
    --     nothing. Founder decision D4 — an in-use seat is not silently left
    --     behind while the subscription records a count it does not hold. One
    --     photographer seat is assigned, so 2 -> 0 must be refused.
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 0, 5, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E2: a downgrade below the assigned photographer count did not raise';
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 2, 'E2: the refused downgrade still deleted photographer seats, got ' || v_n;
    select s.paid_seat_count into v_n from public.subscription s where s.id = v_sub;
    assert v_n = 7, 'E2: the refused downgrade still rewrote paid_seat_count, got ' || v_n;

    -- E3. The same rule for STREAMING. Assign one streaming seat first, then try
    --     to cancel every streaming seat. Both products must behave identically;
    --     streaming is the one that funds a receive entitlement, so this is the
    --     half that would otherwise leave a parent receiving for nothing.
    --
    --     THE SEAT IS ASSIGNED BY A DIRECT COLUMN WRITE, AND IT HAS TO BE. There is
    --     no RPC that can assign an organisation streaming seat at this point in
    --     the slice, and there deliberately never will be a generic one: Task 5
    --     makes assign_licence and transfer_licence REFUSE an organisation
    --     streaming seat, because handing one out without the matching entitlement
    --     write bills the school for a seat that funds nothing. sponsor_stream_seat
    --     is the only path that may assign one, and it does not exist until Task 5.
    --     Stamping the column writes exactly what the D4 pre-flight reads, which is
    --     all this case is about. (revoke_licence still frees a streaming seat and
    --     is used below — freeing one is not handing one out.)
    select l.id into v_lic2 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    -- A21 / 0124: one paid Organisation seat per account across products. v_staff
    -- already holds the photographer seat from D, so the streaming assignee here
    -- must be somebody else — the case is about sync's assigned-count pre-flight,
    -- not about dual-hold.
    update public.licence set assignee_id = v_other where id = v_lic2;
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 0, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E3: a downgrade below the assigned streaming count did not raise';
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 5, 'E3: the refused downgrade still deleted streaming seats, got ' || v_n;
    --     And the legal shrink still works: 5 -> 1 leaves the one assigned seat.
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 1, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 1, 'E3: the legal streaming shrink did not reclaim, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.id = v_lic2 and l.assignee_id = v_other;
    assert v_n = 1, 'E3: the legal streaming shrink reclaimed the ASSIGNED seat';
    --     Put the streaming seat back so case F and case G start from a clean
    --     inventory: revoke it and restore the original counts.
    perform public.revoke_licence(v_lic2);
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 5, 'org', null);

    -- F. Non-admin cannot sync.
    perform pg_temp.become(v_staff);
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 9, 9, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: a plain member synced the organisation subscription';

    -- G. A real photographer seat still admits capture. The staffer accepted
    --    v_lic (an org photographer seat) in case D. If this passes, it must have
    --    passed on the paid+photographer arm and nothing else.
    --
    --    HOW THIS CASE WENT BLIND. It used to isolate itself with a SCHOOL Click,
    --    on the reasoning that free_personal applied to family-category Clicks
    --    only. ADR-0042 voided that: the signup trial applies to ANY Click while
    --    its window is open, and create_account minted v_staff a free_personal
    --    photographer licence at the top of this file. The Click category no
    --    longer isolates anything, so this case would go green even if the
    --    paid+photographer arm were deleted outright.
    --
    --    Age that licence out of its window for the duration of this case and the
    --    trial arm cannot answer, which is what makes the assertion mean what it
    --    says. DO NOT DELETE THIS UPDATE as noise. It is restored afterwards so
    --    the fixture is left as it was found.
    select l.created_at into v_freeat from public.licence l
      where l.kind = 'free_personal' and l.owner_id = v_staff;
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_staff;

    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_staff);
    perform public.join_click(v_ctok);
    --    THE ADMIN ADMITS THE STAFFER, and that step is not noise — do not remove it.
    --    join_click lands them 'pending'. accept_capture used to activate a pending member
    --    as a side effect of accepting the ROLE; migration 0101 closed that door, because
    --    the side entrance bypassed admit_member's admin gate, the group-key distribution
    --    (ADR-0011 / PROTOCOL.md §6.2) and the admitted_at join-window stamp. An active
    --    membership is what lets a photographer recognise those children, so accepting a
    --    ROLE must never be a way to gain MEMBERSHIP. Without the admit, this case dies on
    --    "caller is not an active member" and never reaches the licence predicate it exists
    --    to test.
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_staff);
    perform pg_temp.become(v_staff);
    select count(*) into v_n from public.membership m
      where m.click_id = v_click and m.account_id = v_staff and m.state = 'active';
    assert v_n = 1,
        'G PRECONDITION: the staffer is not an ACTIVE member, so accept_capture would refuse '
        'on membership and this case would prove nothing about the seat';
    perform public.accept_capture(v_click);
    select m.can_capture into v_cap from public.membership m
      where m.click_id = v_click and m.account_id = v_staff;
    assert v_cap, 'G: an org photographer seat no longer admits capture';

    update public.licence l set created_at = v_freeat
     where l.kind = 'free_personal' and l.owner_id = v_staff;

    -- H. STRUCTURAL: the reconcile takes its row locks, in the order the lock
    --    hierarchy names — the ORGANISATION row first, then the seat rows. A single
    --    transaction has one session, so the write skew this prevents (a concurrent
    --    sponsor_stream_seat assigning one of the seats the pre-flight counted as
    --    unassigned, making the surplus DELETE under-run after paid_seat_count has
    --    already been lowered) cannot be exhibited behaviourally here. Asserting the
    --    shipped text is the honest alternative, and it is the same device 0105 case
    --    P uses for the governance trio. The doubled pattern requires BOTH locks:
    --    the organisation lock alone would leave the seat rows unprotected.
    assert pg_get_functiondef(to_regprocedure(
             'public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)'))
             like '%for update%for update%',
        'H: sync_organisation_subscription does not lock the organisation row and then the seat rows';

    -- I. THE OCCUPIED SLOT WINS (founder decision, 2026-08-06).
    --
    --    The bug this closes is not a missing lock. The `for update` in
    --    assign_licence was already there and already correct, and two admins
    --    assigning the same seat already serialised. Admin B blocked on admin A,
    --    woke, correctly re-read that A's assignee now held the seat — and then
    --    overwrote them anyway, because nothing sat between the re-read and the
    --    UPDATE. Both admins got `void` back. Only one of them was telling the
    --    truth, and no read RPC anywhere reports who a seat was taken from.
    --
    --    v_lic is an organisation PHOTOGRAPHER seat held by v_staff since case D.
    --    v_other has to be admitted to the organisation first, or D8's membership
    --    guard would refuse the re-point before the occupied-slot guard is even
    --    reached and this case would pass for the wrong reason.
    perform pg_temp.become(v_admin);
    perform pg_temp.admit_org_member(v_org, v_other);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'I: precondition — v_lic should still be held by the staffer';

    --    I.1 IDEMPOTENT NO-OP. Re-assigning to the SAME account must not raise:
    --        accept_licence's two-sided flow and every retrying client depend on
    --        it, so a guard written as `v_previous is not null` alone — without the
    --        second half comparing the accounts — would break the ordinary path.
    --        Broken that way, this assertion fails first, before I.2 ever runs.
    perform public.assign_licence(v_lic, v_staff);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'I.1: re-assigning a seat to its existing holder stopped being an idempotent no-op';
    select count(*) into v_n from public.licence l where l.id = v_lic;
    assert v_n = 1, 'I.1: the idempotent re-assign duplicated the seat row, count = ' || v_n;

    --    I.2 THE REFUSAL. Re-pointing to a DIFFERENT account must raise and change
    --        nothing. DELETE the guard from assign_licence.sql and this is what
    --        breaks: v_raised stays false and the seat silently belongs to v_other,
    --        which is precisely the "both admins were told it worked" bug.
    v_raised := false;
    begin
        perform public.assign_licence(v_lic, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I.2: assign_licence re-pointed a seat another account already held';
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'I.2: the refused assignment still moved the seat away from its holder';

    --    I.3 THE REFUSAL IS THE OCCUPIED-SLOT GUARD, NOT D8 IN DISGUISE. Without
    --        this control I.2 would go green if v_other had simply failed the
    --        membership check, and the case would assert nothing about the new
    --        guard at all. So: v_other IS an active member, and the very same
    --        caller can hand v_other the one photographer seat that is UNASSIGNED.
    --        The only difference between the call that raised and the call that
    --        succeeds is whether the seat was occupied.
    assert exists (select 1 from public.organisation_membership m
                    where m.organisation_id = v_org and m.account_id = v_other
                      and m.state = 'active'),
        'I.3: control — v_other is not an active member, so I.2 proved D8, not the occupied-slot guard';
    select l.id into v_lic3 from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
      limit 1;
    assert v_lic3 is not null, 'I.3: control — no unassigned photographer seat left to prove the positive';
    perform public.assign_licence(v_lic3, v_other);
    select count(*) into v_n from public.licence l
      where l.id = v_lic3 and l.assignee_id = v_other;
    assert v_n = 1, 'I.3: the guard broke assigning an UNASSIGNED seat, which is what it must allow';

    --    I.4 THE DESTINATION GUARD, WHICH IS NOT THE OCCUPIED-SLOT GUARD. Since the
    --        2026-08-09 founder decision (docs/data-model.md §7.8) an account holds
    --        at most one PAID seat per product, and I.3 has just given v_other the
    --        second photographer seat. So transfer_licence refuses this move on the
    --        DESTINATION rather than on the source: v_lic is not held by somebody
    --        transfer_licence declines to displace — displacing is its whole job —
    --        it is being moved into an account that already holds that licence.
    v_raised := false;
    begin
        perform public.transfer_licence(v_lic, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised,
        'I.4: transfer_licence gave one account a second paid photographer seat';
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'I.4: the refused transfer still moved the seat away from its holder';

    --    I.5 THE NAMED ESCAPE HATCH STILL WORKS, once the destination is free. The
    --        refusal in I.2 is only defensible because moving an occupied seat
    --        deliberately remains possible, so this is asserted rather than assumed:
    --        give transfer_licence assign_licence's occupied-slot guard by accident
    --        and there would be no way to move a seat at all. The seat v_other holds
    --        is handed back first — which is exactly the revoke-then-assign shape
    --        §7.8 says a cross-Organisation handover now takes — and everything is
    --        put back afterwards so the fixture is left as case J expects it.
    perform public.revoke_licence(v_lic3);
    perform public.transfer_licence(v_lic, v_other);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_other;
    assert v_n = 1, 'I.5: transfer_licence could not move the seat that assign_licence refused to move';
    perform public.transfer_licence(v_lic, v_staff);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'I.5: the seat was not restored to the staffer';
    perform public.assign_licence(v_lic3, v_other);
    select count(*) into v_n from public.licence l
      where l.id = v_lic3 and l.assignee_id = v_other;
    assert v_n = 1, 'I.5: the fixture was not restored — v_other should hold the second seat again';

    -- J. propose_capture's BUNDLED OFFER carries the same refusal, and it has to.
    --    Its offer is the same write on the same column under the same lock, so
    --    leaving it open would make case I cosmetic: an admin wanting to clobber an
    --    occupied seat need only offer it through this RPC instead. A refusal that a
    --    second RPC defeats is not a refusal.
    --
    --    v_other joins the Click on case G's reusable invite. v_lic is held by
    --    v_staff and v_lic3 is held by v_other, both from case I.
    perform pg_temp.become(v_other);
    perform public.join_click(v_ctok);
    perform pg_temp.become(v_admin);

    --    J.1 Re-offering a seat to the member who ALREADY holds it stays a no-op,
    --        for the same reason as I.1.
    perform public.propose_capture(v_click, v_other, v_lic3);
    select count(*) into v_n from public.licence l
      where l.id = v_lic3 and l.assignee_id = v_other;
    assert v_n = 1, 'J.1: re-offering a seat to its existing holder stopped being an idempotent no-op';

    --    J.2 Offering a seat SOMEBODY ELSE holds must raise and change nothing.
    --        Delete the guard from propose_capture.sql and v_raised stays false and
    --        v_lic quietly leaves v_staff — with case I still green, which is the
    --        whole reason this half is asserted separately.
    v_raised := false;
    begin
        perform public.propose_capture(v_click, v_other, v_lic);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J.2: propose_capture offered a seat another account already held';
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'J.2: the refused offer still moved the seat away from its holder';

    raise notice '0106 organisation owned seats: all assertions passed';
end $$;

rollback;
