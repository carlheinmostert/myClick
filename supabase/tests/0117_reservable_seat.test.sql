-- 0117_reservable_seat.test.sql
--
-- A SEAT CAN BE HELD FOR SOMEBODY WHO HAS NOT ARRIVED YET.
--
-- Founder decision, 2026-08-09, reversing ADR-0058 §5 in his own words: "The
-- license should be assignable to a user in any state." An admin inviting forty
-- staff allocates every seat in one sitting and never comes back. The seat is
-- reserved against the INVITATION, because an invited person has no membership row
-- to point a seat at (0114 deliberately added no 'invited' value to
-- organisation_member_state — an invitation names an ADDRESS, not an account).
--
-- Contract under test:
--   A. A seat can be reserved for an INVITED person, and it shows as out of the
--      pool IMMEDIATELY — on the invited person's own row, in the dashboard's held
--      counts, in the seat inventory, and in the front-door count.
--   B. A RESERVATION CONSUMES FROM THE POOL. With one seat left, a second
--      reservation cannot succeed, and neither can handing that seat to an ACTIVE
--      member — the invitee's seat cannot be taken by the next person an admin
--      clicks on. This is the assertion the whole design rests on: without it an
--      admin can over-allocate and the "no seats left" rule is a lie.
--   C. CANCELLING THE INVITATION RETURNS THE SEAT TO THE POOL, with nothing
--      running.
--   D. REDEMPTION BINDS the reservation to the account that PROVED THE ADDRESS, and
--      to NO OTHER ACCOUNT. The wrong person presenting the same invitation is
--      refused and binds nothing.
--   E. A RESERVED PHOTOGRAPHER SEAT CONFERS NO BUNDLED GB UNTIL IT BINDS. ADR-0055
--      §2.3 as amended says the bundle follows the photographer, and a reserved
--      seat has no photographer yet.
--   F. A RESERVATION CANNOT DISPLACE A SELF-FUNDING SUBSCRIBER, exactly as an
--      ordinary assignment cannot. This is the case that proves the precedence rule
--      is REUSED rather than re-written: the redemption bind cannot call
--      sponsor_stream_seat (its caller is the invitee, not an admin), so the
--      entitlement half was extracted into _light_sponsored_receive and both paths
--      run the one copy.
--   G. EXPIRY RELEASES THE SEAT TOO, and this is the case that justifies deriving
--      the release rather than stamping it. NOTHING in this schema fires at an
--      invitation's expiry — no cron, no trigger, no sweep (ADR-0058 §4 records the
--      absence as owed debt). A reservation released by stamping the licence row
--      would strand every expired one until somebody built that sweep.
--   H. The gates: non-admins cannot reserve, a shareable COHORT LINK cannot hold a
--      seat (it names nobody), and a cancelled invitation cannot be given one.
--   I. A DOWNGRADE CANNOT DESTROY A HELD SEAT. sync_organisation_subscription's
--      surplus reclaim deletes SPARE seats; before 0117 that predicate was
--      `assignee_id is null`, which would have eaten a reservation without
--      tripping its own row-count guard, because the delete SUCCEEDS — it just eats
--      the wrong rows.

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
    v_mem    uuid := gen_random_uuid();   -- an ACTIVE member, for case B
    v_a      uuid := gen_random_uuid();   -- invited, reserved, cancelled  (A/B/C)
    v_b      uuid := gen_random_uuid();   -- invited, second in the queue  (B/C)
    v_d      uuid := gen_random_uuid();   -- invited, reserved, redeems    (D)
    v_other  uuid := gen_random_uuid();   -- the WRONG person for D
    v_e      uuid := gen_random_uuid();   -- invited, reserved, redeems    (E)
    v_payer  uuid := gen_random_uuid();   -- self-funding subscriber       (F)
    v_g      uuid := gen_random_uuid();   -- invited, reserved, expires    (G)
    v_j      uuid := gen_random_uuid();   -- invited, holds a STREAMING reservation (J4)
    v_org    uuid;
    v_inv_a  uuid;
    v_inv_b  uuid;
    v_inv_d  uuid;
    v_inv_e  uuid;
    v_inv_p  uuid;
    v_inv_g  uuid;
    v_inv_h  uuid;   -- a LIVE invitation, minted for the admin gate in case H
    v_inv_j  uuid;   -- a LIVE invitation holding a STREAMING seat, for case J4
    v_click  uuid;   -- case J3 needs a Click to offer the held seat through
    v_ctok   text;
    v_cohort text;
    v_seat   uuid;
    v_seat2  uuid;
    v_prod   public.licence_product;
    v_held   uuid;
    v_assign uuid;
    v_bundle numeric;
    v_source text;
    v_status text;
    v_state  text;
    v_msg      text;
    v_raised   boolean;
    v_n        int;
    v_owned    int;
    v_asgn     int;
    v_heldc    int;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'rs-admin@test.local', now()), (v_mem,   'rs-mem@test.local',   now()),
        (v_a,     'rs-a@test.local',     now()), (v_b,     'rs-b@test.local',     now()),
        (v_d,     'rs-d@test.local',     now()), (v_other, 'rs-other@test.local', now()),
        (v_e,     'rs-e@test.local',     now()), (v_payer, 'rs-payer@test.local', now()),
        (v_g,     'rs-g@test.local',     now());
    perform pg_temp.become(v_admin); perform public.create_account('rs-admin@test.local');
    perform pg_temp.become(v_mem);   perform public.create_account('rs-mem@test.local');
    perform pg_temp.become(v_a);     perform public.create_account('rs-a@test.local');
    perform pg_temp.become(v_b);     perform public.create_account('rs-b@test.local');
    perform pg_temp.become(v_d);     perform public.create_account('rs-d@test.local');
    perform pg_temp.become(v_other); perform public.create_account('rs-other@test.local');
    perform pg_temp.become(v_e);     perform public.create_account('rs-e@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('rs-payer@test.local');
    perform pg_temp.become(v_g);     perform public.create_account('rs-g@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Ravenswood School', 'billing@ravenswood.test');

    -- EXACTLY ONE photographer seat to begin with. Scarcity is the point of case B,
    -- and a pool with slack in it would let a broken reservation pass unnoticed.
    perform public.sync_organisation_subscription(v_org, 'rs-001', 1, 0, 'org', null);

    -- One ACTIVE member, admitted on a cohort link, so case B can try to hand the
    -- held seat to a real person through the members table's own control.
    perform pg_temp.admit_org_member(v_org, v_mem);
    -- ==================================================================
    -- A. A SEAT CAN BE HELD FOR SOMEBODY WHO HAS ONLY BEEN INVITED, and it leaves
    --    the pool immediately.
    -- ==================================================================
    select i.invitation_id into v_inv_a
      from public.invite_organisation_members_by_email(v_org, array['rs-a@test.local']) i;
    assert v_inv_a is not null, 'A: precondition — the invitation should have been minted';

    perform public.set_organisation_invitation_licence(v_org, v_inv_a, 'photographer');

    --    ON THEIR OWN ROW. This is the cell that used to read "None - set one once
    --    they join"; it now names the seat and its product.
    select r.member_status, r.licence_product, r.licence_id
      into v_state, v_prod, v_seat
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv_a;
    assert v_state = 'awaiting_email_verification',
        'A: the reserved person is no longer shown as awaiting email verification, got ' || coalesce(v_state, '<null>');
    assert v_prod = 'photographer',
        'A: the invited row does not carry the seat held for them, got ' || coalesce(v_prod::text, '<null>');
    assert v_seat is not null, 'A: the invited row names no seat although one was reserved';

    --    ON THE SEAT ITSELF.
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert v_assign is null, 'A: reserving a seat assigned it to an account';
    assert v_held = v_inv_a, 'A: the seat is not held for the invitation it was reserved against';
    assert not public._seat_is_spare(v_assign, v_held),
        'A: a seat held for a live invitation still counts as spare — the pool is a lie';

    --    IN THE DASHBOARD. HELD is its own number and ASSIGNED still means assigned
    --    to an ACCOUNT: two facts about two different people, one here and one not.
    select d.photographer_seats_owned, d.photographer_seats_assigned, d.photographer_seats_held
      into v_owned, v_asgn, v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_owned = 1 and v_asgn = 0 and v_heldc = 1,
        'A: dashboard should read owned 1 / assigned 0 / held 1, got ' ||
        v_owned || ' / ' || v_asgn || ' / ' || v_heldc;

    --    IN THE SEAT INVENTORY — the one screen whose job is saying where the seats
    --    went must not report this one as spare.
    select s.held_for_invitation_id into v_held
      from public.list_organisation_seats(v_org) s where s.licence_id = v_seat;
    assert v_held = v_inv_a, 'A: the admin seat inventory does not show the reservation';

    --    AND AT THE FRONT DOOR.
    select o.held_seat_count into v_n from public.list_my_organisations() o
     where o.organisation_id = v_org;
    assert v_n = 1, 'A: list_my_organisations does not count the held seat, got ' || v_n;

    -- ==================================================================
    -- B. THE RESERVATION CONSUMES FROM THE POOL. One seat, one reservation: nobody
    --    else can have it, by either door.
    -- ==================================================================
    select i.invitation_id into v_inv_b
      from public.invite_organisation_members_by_email(v_org, array['rs-b@test.local']) i;

    v_raised := false; v_msg := '';
    begin perform public.set_organisation_invitation_licence(v_org, v_inv_b, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised,
        'B: two reservations both succeeded against a single seat — the Organisation has over-allocated';
    assert v_msg like '%no spare photographer seat%',
        'B: the second reservation failed for the wrong reason: ' || v_msg;

    --    AND THE MEMBERS TABLE CANNOT STEAL IT EITHER. This is the door the spare
    --    pick opens: if set_organisation_member_licence still asked
    --    `assignee_id is null`, the invitee's seat would be handed to the next
    --    person an admin clicked on, silently.
    v_raised := false; v_msg := '';
    begin perform public.set_organisation_member_licence(v_org, v_mem, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised,
        'B: an active member was handed the seat that was being held for somebody who was invited';
    assert v_msg like '%no spare photographer seat%',
        'B: the members-table refusal is not the shared no-spare sentence: ' || v_msg;

    --    THE STEPPER FLOOR COUNTS IT TOO. Requesting fewer seats than there are
    --    reservations would be a request nobody could fulfil without cancelling
    --    somebody's invitation.
    v_raised := false; v_msg := '';
    begin perform public.request_organisation_seat_change(v_org, 0, 0, null);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'B: the seat-change floor ignored a held seat';
    assert v_msg like '%held for somebody who has been invited%',
        'B: the floor refusal does not mention the reservation: ' || v_msg;

    -- ==================================================================
    -- I. A DOWNGRADE CANNOT DESTROY A HELD SEAT. The surplus reclaim deletes SPARE
    --    seats; with `assignee_id is null` it would delete this one and its own
    --    row-count guard would NOT fire, because the delete succeeds — it just eats
    --    the wrong row. The invitee would arrive to a seat that no longer exists.
    -- ==================================================================
    --    THE SURVIVAL OF THE SEAT IS ASSERTED FIRST, BEFORE THE REFUSAL, and the
    --    order is deliberate. The D4 pre-flight and the surplus reclaim BACK EACH
    --    OTHER UP: revert only the reclaim and the pre-flight still refuses; revert
    --    only the pre-flight and the reclaim finds no spare row and raises 40001. So
    --    neither predicate is independently observable, and only the pair reverted
    --    together loses the seat. Checking survival first means that combined
    --    failure reports the HARM — a seat destroyed under a live invitation —
    --    rather than the milder "a downgrade was allowed".
    v_raised := false; v_msg := '';
    begin perform public.sync_organisation_subscription(v_org, 'rs-001', 0, 0, 'org', null);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert exists (select 1 from public.licence l where l.id = v_seat),
        'I: the downgrade DELETED the seat that was being held for an invited person';
    assert v_raised, 'I: a downgrade to zero seats was allowed while a seat was held';

    -- ==================================================================
    -- C. CANCELLING THE INVITATION RETURNS THE SEAT TO THE POOL, with nothing
    --    running: no sweep, no stamp, no job. The predicate simply goes false.
    -- ==================================================================
    perform public.revoke_organisation_invitation(v_inv_a::text);

    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert public._seat_is_spare(v_assign, v_held),
        'C: cancelling the invitation did not return the seat to the pool';

    select d.photographer_seats_held into v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_heldc = 0, 'C: the dashboard still counts a cancelled reservation as held, got ' || v_heldc;

    --    AND THE ROW OF THE CANCELLED PERSON NO LONGER PROMISES A SEAT. Printing a
    --    product beside "Cancelled" would promise one they no longer have.
    select r.member_status, r.licence_product into v_state, v_prod
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv_a;
    assert v_state = 'invitation_cancelled',
        'C: the cancelled invitation is not shown as cancelled, got ' || coalesce(v_state, '<null>');
    assert v_prod is null,
        'C: a cancelled invitation still shows a seat it no longer holds, got ' || coalesce(v_prod::text, '<null>');

    --    THE SEAT IS GENUINELY RE-USABLE, not merely reported as free. The dead
    --    pointer is still on the row, so this is also what proves the writers null
    --    it: without that, licence_assignee_or_reservation refuses the write.
    perform public.set_organisation_invitation_licence(v_org, v_inv_b, 'photographer');
    select l.held_for_invitation_id into v_held from public.licence l where l.id = v_seat;
    assert v_held = v_inv_b,
        'C: the released seat could not be re-reserved for the next person';

    --    THE STALE-POINTER TRAP, AND IT IS THE EASIEST THING IN THIS WHOLE CHANGE TO
    --    GET WRONG. Cancel that invitation and the seat is spare again by predicate
    --    -- but held_for_invitation_id is STILL SET on the row, because nothing
    --    swept it. licence_assignee_or_reservation forbids assignee_id and
    --    held_for_invitation_id being set together, so any writer that assigns this
    --    seat WITHOUT nulling the dead pointer in the same statement throws a
    --    constraint violation instead of working. Every re-use of a lapsed seat
    --    would fail, and it would fail as a raw 23514 naming a constraint rather
    --    than as anything an administrator could act on.
    perform public.revoke_organisation_invitation(v_inv_b::text);
    select l.held_for_invitation_id into v_held from public.licence l where l.id = v_seat;
    assert v_held = v_inv_b,
        'C: precondition — the dead pointer should still be on the row, that is the point of this case';

    --    Wrapped so the failure reports THIS sentence rather than a raw 23514
    --    naming a constraint, which is what an unwrapped call surfaces and is
    --    exactly the unactionable error the production path would show.
    v_raised := false; v_msg := '';
    begin perform public.set_organisation_member_licence(v_org, v_mem, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert not v_raised,
        'C: a seat whose reservation had lapsed could not be handed to a member: ' || v_msg;

    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert v_assign = v_mem,
        'C: a seat whose reservation had lapsed could not be handed to a member';
    assert v_held is null,
        'C: assigning a lapsed-reservation seat left the dead pointer on the row';

    --    Hand it back so the pool is clean for the cases below.
    perform public.set_organisation_member_licence(v_org, v_mem, null);
    select d.photographer_seats_held, d.photographer_seats_assigned into v_heldc, v_asgn
      from public.get_organisation_dashboard(v_org) d;
    assert v_heldc = 0 and v_asgn = 0,
        'C: the pool is not clean after the release, held ' || v_heldc || ' / assigned ' || v_asgn;

    -- ==================================================================
    -- D. REDEMPTION BINDS THE RESERVATION TO THE ACCOUNT THAT PROVED THE ADDRESS,
    --    AND TO NO OTHER.
    -- ==================================================================
    select i.invitation_id into v_inv_d
      from public.invite_organisation_members_by_email(v_org, array['rs-d@test.local']) i;
    perform public.set_organisation_invitation_licence(v_org, v_inv_d, 'photographer');

    --    THE WRONG PERSON FIRST. A forwarded invitation must bind nothing — and
    --    must not burn the seat the right person is still waiting for.
    perform pg_temp.become(v_other);
    v_raised := false;
    begin perform public.accept_organisation_invitation(v_inv_d::text);
    exception when others then v_raised := true; end;
    assert v_raised, 'D: an account that does not hold the invited address was admitted';
    perform pg_temp.become(v_admin);
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.held_for_invitation_id = v_inv_d;
    assert v_assign is null and v_held = v_inv_d,
        'D: the refused accept moved the seat; it must still be held for the right person';

    --    NOW THE RIGHT PERSON.
    perform pg_temp.become(v_d);
    perform public.accept_organisation_invitation(v_inv_d::text);
    perform pg_temp.become(v_admin);

    select l.id, l.assignee_id, l.held_for_invitation_id into v_seat2, v_assign, v_held
      from public.licence l where l.organisation_id = v_org and l.assignee_id = v_d;
    assert v_assign = v_d, 'D: redemption did not bind the seat to the account that proved the address';
    assert v_held is null,
        'D: the seat is still marked as held after binding; assigned and held must never both be set';

    select d.photographer_seats_assigned, d.photographer_seats_held into v_asgn, v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_asgn = 1 and v_heldc = 0,
        'D: after binding the dashboard should read assigned 1 / held 0, got ' || v_asgn || ' / ' || v_heldc;

    select r.licence_product into v_prod
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_d;
    assert v_prod = 'photographer',
        'D: the newly joined member does not hold the seat that was reserved for them';

    -- ==================================================================
    -- E. A RESERVED PHOTOGRAPHER SEAT CONFERS NO BUNDLED GB UNTIL IT BINDS.
    --
    --    THE SIGNUP TRIAL HAS TO BE OUT OF THE WAY FIRST, or this case cannot see
    --    what it is testing: create_account mints a free_personal photographer
    --    licence whose open trial window ALSO returns 200, so a reserved seat that
    --    wrongly conferred a bundle would be indistinguishable from the trial. With
    --    the trial expired the answer is 0 before binding and 200 after, and the two
    --    cannot be confused.
    -- ==================================================================
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_e;

    perform public.sync_organisation_subscription(v_org, 'rs-001', 2, 0, 'org', null);
    select i.invitation_id into v_inv_e
      from public.invite_organisation_members_by_email(v_org, array['rs-e@test.local']) i;
    perform public.set_organisation_invitation_licence(v_org, v_inv_e, 'photographer');

    assert public._flow_bundled_gb(v_e, date_trunc('month', now())::date) = 0,
        'E: a seat merely HELD for somebody already conferred a Flow bundle, got ' ||
        public._flow_bundled_gb(v_e, date_trunc('month', now())::date)::text;
    --    NOT _flow_admits_publish HERE, deliberately. That function answers "is this
    --    account PAUSED" — it reads flow_usage_period alone and returns true for
    --    anybody with no usage row at all, seat or no seat. Asserting it would look
    --    like a capture-rights check and would in fact pass with the whole
    --    reservation model deleted. The two below are the ones that actually move.
    assert public._flow_pool_for_publisher(v_e) is null,
        'E: a reserved seat already attached its holder to the Organisation Flow pool';
    --    Scoped to the ORGANISATION's seats: every account also holds the
    --    free_personal signup licence create_account mints, whose assignee is the
    --    account itself, so an unscoped version of this would be red for everybody.
    assert not exists (select 1 from public.licence l
                        where l.organisation_id = v_org and l.assignee_id = v_e),
        'E: a merely reserved seat already names its holder as the assignee';

    perform pg_temp.become(v_e);
    perform public.accept_organisation_invitation(v_inv_e::text);
    perform pg_temp.become(v_admin);

    --    The seat is FRESH -- nobody has drawn on it this month -- so its whole
    --    200 GB is still available to bind to. Since 2026-08-12 a licence funds
    --    200 GB per calendar month in total (ADR-0055 section 2.3), so this figure is
    --    the seat's REMAINDER and not a flat literal; on a seat already spent on a
    --    departed colleague the same assertion would read 0.
    assert public._flow_bundled_gb(v_e, date_trunc('month', now())::date) = 200,
        'E: the bundle did not arrive the moment the seat bound, got ' ||
        public._flow_bundled_gb(v_e, date_trunc('month', now())::date)::text;
    assert public._flow_pool_for_publisher(v_e) = v_org,
        'E: the bound photographer is not funded by the Organisation that seated them';

    -- ==================================================================
    -- F. A RESERVATION CANNOT DISPLACE A SELF-FUNDING SUBSCRIBER.
    --
    --    THIS IS THE CASE THAT PROVES THE PRECEDENCE RULE IS REUSED RATHER THAN
    --    RE-WRITTEN. The redemption bind cannot call sponsor_stream_seat — its
    --    caller is the INVITEE, who is not an admin — so the entitlement half was
    --    extracted into _light_sponsored_receive and BOTH paths run the one copy. A
    --    second copy is the single place a self-funding subscriber can be silently
    --    displaced, which is why this is asserted on the reservation path
    --    specifically and not left to 0108's case D.
    -- ==================================================================
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider, 'storekit-rs-payer', 'stream', null, null);
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_payer;
    assert v_source = 'own_subscription', 'F: precondition — the payer does not fund themselves';

    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'rs-001', 2, 1, 'org', null);
    select i.invitation_id into v_inv_p
      from public.invite_organisation_members_by_email(v_org, array['rs-payer@test.local']) i;
    perform public.set_organisation_invitation_licence(v_org, v_inv_p, 'streaming');

    select count(*) into v_n from public.audit_log a
     where a.target_id = v_org and a.action = 'organisation.sponsorship_skipped_self_paying';

    perform pg_temp.become(v_payer);
    perform public.accept_organisation_invitation(v_inv_p::text);
    perform pg_temp.become(v_admin);

    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F: redeeming a reserved streaming seat overwrote a self-funded entitlement, got ' ||
        v_status || '/' || coalesce(v_source, '<null>');

    --    THE SEAT IS STILL ASSIGNED, so the admin's inventory stays honest — the
    --    school is paying for it either way. Same outcome sponsor_stream_seat
    --    produces for an active self-paying member.
    select l.assignee_id into v_assign
      from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming';
    assert v_assign = v_payer,
        'F: the reserved streaming seat did not bind; the inventory now hides a seat the school pays for';

    --    AND THE SKIP WAS RECORDED rather than passing as a successful sponsorship.
    select count(*) into v_heldc from public.audit_log a
     where a.target_id = v_org and a.action = 'organisation.sponsorship_skipped_self_paying';
    assert v_heldc = v_n + 1,
        'F: the self-paying skip was not audited on the redemption path; the one copy of the rule was not reached';

    -- ==================================================================
    -- G. EXPIRY RELEASES THE SEAT, WITH NOTHING RUNNING. There is no cron, no
    --    trigger and no sweep anywhere in this schema that fires at an invitation's
    --    expiry, so a reservation released by STAMPING the licence row would strand
    --    every expired one until somebody built that sweep. The expiry is moved
    --    directly here because there is no RPC that can move it — which is precisely
    --    the point being made.
    -- ==================================================================
    perform public.sync_organisation_subscription(v_org, 'rs-001', 3, 1, 'org', null);
    select i.invitation_id into v_inv_g
      from public.invite_organisation_members_by_email(v_org, array['rs-g@test.local']) i;
    perform public.set_organisation_invitation_licence(v_org, v_inv_g, 'photographer');

    select d.photographer_seats_held into v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_heldc = 1, 'G: precondition — the seat should be held, got ' || v_heldc;

    update public.organisation_invitation
       set expiry = now() - interval '1 day'
     where id = v_inv_g;

    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.held_for_invitation_id = v_inv_g;
    assert public._seat_is_spare(v_assign, v_held),
        'G: an EXPIRED invitation still holds its seat — nothing in this schema will ever free it';

    select d.photographer_seats_held into v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_heldc = 0,
        'G: the dashboard still counts an expired reservation as held, got ' || v_heldc;

    -- ==================================================================
    -- H. THE GATES.
    -- ==================================================================
    --    A COHORT LINK CANNOT HOLD A SEAT. It names nobody and is reusable, so the
    --    seat would have no particular arrival to wait for and would bind to
    --    whichever link-holder redeemed first.
    --    A22 retired the mint RPC; insert an unaddressed row directly so the
    --    set_organisation_invitation_licence refusal still has something to refuse.
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', null, null)
    returning id::text into v_cohort;
    assert v_cohort is not null, 'H: precondition — cohort row missing';

    v_raised := false; v_msg := '';
    begin perform public.set_organisation_invitation_licence(v_org, v_cohort::uuid, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'H: a seat was held against a shareable cohort link';
    assert v_msg like '%shareable link%',
        'H: the cohort-link refusal is not the one written for it: ' || v_msg;

    --    A CANCELLED INVITATION CANNOT BE GIVEN ONE — that would consume a seat for
    --    somebody who can no longer arrive.
    v_raised := false; v_msg := '';
    begin perform public.set_organisation_invitation_licence(v_org, v_inv_a, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'H: a seat was held for a cancelled invitation';
    assert v_msg like '%cancelled%',
        'H: the dead-invitation refusal is not the one written for it: ' || v_msg;

    --    AND AN ORDINARY MEMBER CANNOT RESERVE ANYTHING.
    --
    --    THIS NEEDS A LIVE INVITATION AND A SPARE SEAT, and it used to have neither.
    --    It reused v_inv_b, which case C revoked at the top of this block, so the
    --    call fell through to the liveness guard and raised whether the admin gate
    --    existed or not: deleting the gate outright left this file green. It also
    --    never inspected sqlerrm, unlike the two gates directly above, so even a
    --    refusal for a completely different reason would have satisfied it.
    --
    --    A fresh invitation to the same address mints cleanly:
    --    invite_organisation_members_by_email short-circuits only on a LIVE
    --    unredeemed invitation, and rs-b@test.local's was cancelled. The pool has a
    --    spare photographer seat at this point (3 owned, v_d and v_e assigned,
    --    v_inv_g's reservation released by expiry in case G), so a caller who got
    --    past the gate really would succeed -- which is what makes this an assertion
    --    about the gate rather than about the seat supply.
    select i.invitation_id into v_inv_h
      from public.invite_organisation_members_by_email(v_org, array['rs-b@test.local']) i;
    assert v_inv_h is not null,
        'H: precondition — no fresh invitation was minted, so the gate is untested again';

    perform pg_temp.become(v_mem);
    v_raised := false; v_msg := '';
    begin perform public.set_organisation_invitation_licence(v_org, v_inv_h, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'H: an ordinary member reserved a seat';
    assert v_msg like '%is not an admin of%',
        'H: the refusal is not the admin gate''s own sentence, so this is testing '
        'something else: ' || v_msg;
    perform pg_temp.become(v_admin);

    --    AND THE SEAT IS STILL SPARE, so the refusal really did refuse. Without
    --    this, a gate that raised AFTER taking the seat would pass the assertions
    --    above while having already spent it.
    select d.photographer_seats_held into v_heldc
      from public.get_organisation_dashboard(v_org) d;
    assert v_heldc = 0,
        'H: the refused reservation still took a seat out of the pool, got ' || v_heldc;

    --    EXECUTE POSTURE. Same shape as every other organisation write.
    assert not has_function_privilege('anon',
             'public.set_organisation_invitation_licence(uuid, uuid, public.licence_product)', 'EXECUTE'),
        'H: anon can call set_organisation_invitation_licence';
    assert has_function_privilege('authenticated',
             'public.set_organisation_invitation_licence(uuid, uuid, public.licence_product)', 'EXECUTE'),
        'H: authenticated cannot call set_organisation_invitation_licence';
    assert not has_function_privilege('authenticated',
             'public._take_spare_seat(uuid, public.licence_product)', 'EXECUTE'),
        'H: authenticated can call the internal _take_spare_seat';
    assert not has_function_privilege('authenticated',
             'public._light_sponsored_receive(uuid, uuid, uuid)', 'EXECUTE'),
        'H: authenticated can call the internal _light_sponsored_receive';
    assert not has_function_privilege('authenticated',
             'public._seat_is_spare(uuid, uuid)', 'EXECUTE'),
        'H: authenticated can call the internal _seat_is_spare';
    assert not has_function_privilege('authenticated',
             'public._organisation_invitation_is_live(uuid)', 'EXECUTE'),
        'H: authenticated can call the internal _organisation_invitation_is_live';

    --    STRUCTURAL: a seat can never be assigned AND held at once. The whole design
    --    rests on this being unreachable rather than merely unwritten.
    assert exists (select 1 from pg_constraint
                    where conname = 'licence_assignee_or_reservation'
                      and conrelid = 'public.licence'::regclass),
        'H: licence_assignee_or_reservation is missing; assigned-and-held is reachable';
    assert exists (select 1 from pg_constraint
                    where conname = 'licence_reservation_is_organisation_seat'
                      and conrelid = 'public.licence'::regclass),
        'H: licence_reservation_is_organisation_seat is missing; a personal seat could be reserved and _flow_bundled_gb would count it as a live bundle';

    -- ==================================================================
    -- J. THE FOUR FUNCTIONS THAT CAN NAME A HELD SEAT BY ID.
    --
    --    Every seat control in the console goes through _take_spare_seat, which
    --    never returns a held seat. These four do not: each takes a licence id
    --    from its CALLER, so nothing between the caller and the reservation exists
    --    except the guard being tested here. assign_licence's own header states the
    --    harm exactly -- naming that seat by id hands it to somebody else, the
    --    UPDATE silently drops the reservation, and the invitee joins to nothing
    --    with no read RPC able to say why.
    --
    --    NONE OF THE FOUR WAS ASSERTED ANYWHERE before this case: the refusal
    --    sentence appeared in no test in the repository, and all four guards could
    --    be deleted with every suite staying green. Verified by deleting them.
    --
    --    EACH CASE ASSERTS THE SEAT WAS NOT TAKEN, not merely that a call was
    --    refused. A guard that raised after writing would satisfy the weaker
    --    assertion while having already committed the theft.
    -- ==================================================================
    perform pg_temp.become(v_admin);

    --    J1. assign_licence. A photographer seat, reserved for the live invitation
    --        minted in case H, then named by id and offered to an active member.
    perform public.set_organisation_invitation_licence(v_org, v_inv_h, 'photographer');
    select l.id into v_seat from public.licence l where l.held_for_invitation_id = v_inv_h;
    assert v_seat is not null, 'J: precondition — no seat is held, so nothing below is a test';

    v_raised := false; v_msg := '';
    begin perform public.assign_licence(v_seat, v_mem);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'J1: assign_licence handed out a seat held for somebody who has not arrived';
    assert v_msg like '%has not joined yet%',
        'J1: the refusal is not the held-seat guard''s own sentence: ' || v_msg;
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert v_assign is null and v_held = v_inv_h,
        'J1: THE SEAT WAS STOLEN — the reservation was dropped and the invitee will join to nothing';

    --    J2. transfer_licence. Same seat, same reservation, the other write that
    --        re-points an existing seat.
    v_raised := false; v_msg := '';
    begin perform public.transfer_licence(v_seat, v_mem);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'J2: transfer_licence moved a seat held for somebody who has not arrived';
    assert v_msg like '%has not joined yet%',
        'J2: the refusal is not the held-seat guard''s own sentence: ' || v_msg;
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert v_assign is null and v_held = v_inv_h,
        'J2: THE SEAT WAS STOLEN by transfer_licence';

    --    J3. propose_capture, which offers a seat as part of the capture grant. Break
    --        the guard here and assign_licence's becomes cosmetic: an admin need only
    --        offer the held seat through this RPC instead. Needs a Click the caller
    --        admins and a target who is a member of it.
    v_click := public.create_click(encode('rs-sports-day'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '7 days', null);
    perform pg_temp.become(v_mem); perform public.join_click(v_ctok);
    perform pg_temp.become(v_admin); perform public.admit_member(v_click, v_mem);

    v_raised := false; v_msg := '';
    begin perform public.propose_capture(v_click, v_mem, v_seat);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'J3: propose_capture offered a seat held for somebody who has not arrived';
    assert v_msg like '%has not joined yet%',
        'J3: the refusal is not the held-seat guard''s own sentence: ' || v_msg;
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat;
    assert v_assign is null and v_held = v_inv_h,
        'J3: THE SEAT WAS STOLEN by propose_capture';

    --    J4. sponsor_stream_seat. It checks the PRODUCT before the reservation, so
    --        reaching its held-seat guard needs a STREAMING seat held for a live
    --        invitation -- a photographer seat is refused earlier and would test
    --        nothing. A second live invitation carries it, addressed to an account
    --        minted here: invite_organisation_members_by_email returns a null
    --        invitation id for an address nobody holds, which would make the
    --        precondition below the only thing this case ever proved.
    insert into auth.users (id, email, email_confirmed_at)
    values (v_j, 'rs-j@test.local', now());
    perform pg_temp.become(v_j); perform public.create_account('rs-j@test.local');

    perform pg_temp.become(v_admin);
    --        The one streaming seat this Organisation owned is spoken for by case F,
    --        and scarcity is not what J4 is about -- a reservation that could not be
    --        made would leave the guard untested for a second reason.
    perform public.sync_organisation_subscription(v_org, 'rs-001', 3, 3, 'org', null);
    select i.invitation_id into v_inv_j
      from public.invite_organisation_members_by_email(v_org, array['rs-j@test.local']) i;
    assert v_inv_j is not null, 'J4: precondition — no invitation was minted';
    perform public.set_organisation_invitation_licence(v_org, v_inv_j, 'streaming');
    select l.id into v_seat2 from public.licence l where l.held_for_invitation_id = v_inv_j;
    assert v_seat2 is not null, 'J4: precondition — no streaming seat is held';

    v_raised := false; v_msg := '';
    begin perform public.sponsor_stream_seat(v_seat2, v_mem);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'J4: sponsor_stream_seat handed out a seat held for somebody who has not arrived';
    assert v_msg like '%has not joined yet%',
        'J4: the refusal is not the held-seat guard''s own sentence: ' || v_msg;
    select l.assignee_id, l.held_for_invitation_id into v_assign, v_held
      from public.licence l where l.id = v_seat2;
    assert v_assign is null and v_held = v_inv_j,
        'J4: THE SEAT WAS STOLEN by sponsor_stream_seat';

    --    AND A LAPSED RESERVATION IS DELIBERATELY NOT DEFENDED. Release by predicate
    --    is the whole design: once the invitation is dead the seat is spare, and a
    --    guard that still refused would strand it exactly as case G describes.
    perform public.revoke_organisation_invitation(v_inv_h::text);
    perform public.assign_licence(v_seat, v_mem);
    select l.assignee_id into v_assign from public.licence l where l.id = v_seat;
    assert v_assign = v_mem,
        'J: a seat whose reservation has LAPSED was still refused — released-by-predicate is broken';
end $$;

rollback;
