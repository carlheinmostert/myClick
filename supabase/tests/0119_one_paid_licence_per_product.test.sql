-- 0119_one_paid_licence_per_product.test.sql
--
-- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT). Founder decision 2026-08-09;
-- docs/data-model.md §7.8 records the rule, its three carve-outs and its reasoning.
--
-- An account can never be ASSIGNED two photographer seats, nor two streaming seats,
-- from any combination of Organisations.
--
-- Contract under test:
--   A. assign_licence REFUSES a second paid photographer seat, leaves the first
--      seat where it was, and NAMES NEITHER ORGANISATION in the refusal — an
--      Organisation learns commercial facts about its own relationship only
--      (ADR-0055 §2.1), and somebody's other affiliation is not one.
--   B. Re-assigning the SAME seat to the SAME account stays an idempotent no-op.
--      The guard must not be reachable by a replay.
--   C. propose_capture carries the same refusal. Without it the guard in
--      assign_licence is defeated by offering the seat through that RPC instead —
--      the argument that file already makes twice for its other two guards.
--   D. transfer_licence refuses a move INTO an account that already holds that
--      product. It is deliberately unguarded on the occupied SOURCE slot; this is
--      about the destination, and it is what makes a cross-Organisation handover
--      revoke-then-assign.
--   E. free_personal IS UNAFFECTED, and this is the carve-out the index would break
--      if its `kind = 'paid'` leg were dropped: create_account mints every account a
--      free_personal photographer licence with assignee_id set to that same account,
--      so without the kind leg every organisation photographer collides with their
--      own signup trial and the index cannot even be created.
--   F. TWO PAID LICENCES ON ONE ACCOUNT ARE STILL ALLOWED when they are different
--      products — a streaming seat alongside a photographer seat — and a SELF-FUNDED
--      streaming subscription survives being handed an Organisation photographer
--      seat, keeping source 'own_subscription'. That pair is exactly what ADR-0055
--      §2.4 protects: a parent who already pays is not downgraded and the school is
--      not billed for an existing customer.
--   G. THE INDEX IS THE ENFORCEMENT, not the guards. A direct UPDATE that reaches
--      past every function is refused by
--      licence_one_paid_seat_per_assignee_product. §7.8 asks for both because a rule
--      living in a function body is one a second write path walks around.
--   H. A HELD SEAT IS OUTSIDE THE INDEX AND INSIDE THE RULE. A reservation names an
--      INVITATION, not an account, so no partial unique index can express it. So it
--      is enforced at the two moments a reservation meets an account:
--      set_organisation_invitation_licence refuses to create one for somebody who
--      already holds that licence, and if the state changes in between,
--      accept_organisation_invitation hands the seat back and the person joins
--      SEATLESS rather than the whole join aborting on a raw 23505.
--   I. THE 0119 REPAIR, replayed against a database that violates the invariant:
--      the EARLIEST paid seat per (account, product) is kept and the rest are
--      released, ties break on id, a sponsored entitlement riding on a released seat
--      is re-pointed rather than left naming an organisation that no longer funds it
--      — which is what "the revoke path, not a raw UPDATE" buys — and a second run
--      is a no-op.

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

-- Case I runs the real migration file twice, at top level, so its fixture ids have
-- to survive between blocks.
create table pg_temp.opl_fixture (k text primary key, v uuid);

-- ======================================================================
-- PART 1 — the guards and the index, through the functions.
-- ======================================================================
do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_admin2 uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();   -- A, B, C, D, E, G
    v_other  uuid := gen_random_uuid();   -- D's destination
    v_payer  uuid := gen_random_uuid();   -- F, self-funding
    v_both   uuid := gen_random_uuid();   -- F, one photographer + one streaming seat
    v_held   uuid := gen_random_uuid();   -- H, invited and reserved for
    v_race   uuid := gen_random_uuid();   -- H, reserved for, then seated elsewhere
    v_org    uuid;
    v_org2   uuid;
    v_click  uuid;
    v_ctok   text;
    v_tok    text;
    v_lic    uuid;
    v_lic2   uuid;
    v_lic3   uuid;
    v_seat   uuid;
    v_inv    uuid;
    v_assg   uuid;
    v_status text;
    v_source text;
    v_msg    text;
    v_raised boolean;
    v_n      int;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,  'opl-admin@test.local',  now()),
        (v_admin2, 'opl-admin2@test.local', now()),
        (v_staff,  'opl-staff@test.local',  now()),
        (v_other,  'opl-other@test.local',  now()),
        (v_payer,  'opl-payer@test.local',  now()),
        (v_both,   'opl-both@test.local',   now()),
        (v_held,   'opl-held@test.local',   now()),
        (v_race,   'opl-race@test.local',   now());
    perform pg_temp.become(v_admin);  perform public.create_account('opl-admin@test.local');
    perform pg_temp.become(v_admin2); perform public.create_account('opl-admin2@test.local');
    perform pg_temp.become(v_staff);  perform public.create_account('opl-staff@test.local');
    perform pg_temp.become(v_other);  perform public.create_account('opl-other@test.local');
    perform pg_temp.become(v_payer);  perform public.create_account('opl-payer@test.local');
    perform pg_temp.become(v_both);   perform public.create_account('opl-both@test.local');
    perform pg_temp.become(v_held);   perform public.create_account('opl-held@test.local');
    perform pg_temp.become(v_race);   perform public.create_account('opl-race@test.local');

    -- TWO Organisations, because the invariant is about "any combination of
    -- Organisations" and a single-organisation fixture cannot show that.
    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Alderley Preparatory', 'billing@alderley.test');
    perform public.sync_organisation_subscription(v_org, 'opl-001', 5, 2, 'org', null);

    perform pg_temp.become(v_admin2);
    v_org2 := public.create_organisation('Bellevue College', 'billing@bellevue.test');
    perform public.sync_organisation_subscription(v_org2, 'opl-002', 3, 1, 'org', null);

    -- Everybody who needs seats joins both Organisations. D8 scopes the membership
    -- requirement to the organisation whose seat is being handed over.
    perform pg_temp.become(v_admin);
    -- A22: cohort mint retired — admit members directly for licence-setup.
    perform pg_temp.admit_org_member(v_org, v_staff);
    perform pg_temp.admit_org_member(v_org, v_other);
    perform pg_temp.admit_org_member(v_org, v_payer);
    perform pg_temp.admit_org_member(v_org, v_both);
    perform pg_temp.admit_org_member(v_org, v_race);

    perform pg_temp.become(v_admin2);
    perform pg_temp.admit_org_member(v_org2, v_staff);
    perform pg_temp.admit_org_member(v_org2, v_race);

    -- ==================================================================
    -- A. A SECOND PAID PHOTOGRAPHER SEAT IS REFUSED, FROM A SECOND ORGANISATION,
    --    AND THE REFUSAL NAMES NEITHER OF THEM.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    perform public.assign_licence(v_lic, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic;
    assert v_assg = v_staff, 'A: precondition — the first photographer seat was not assigned';

    perform pg_temp.become(v_admin2);
    select l.id into v_lic2 from public.licence l
     where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    v_raised := false;
    v_msg    := null;
    begin
        perform public.assign_licence(v_lic2, v_staff);
    exception when others then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised,
        'A: a second Organisation was allowed to assign a second photographer seat to one account';

    --    The message may say the person already holds that licence. It may NOT say
    --    where. Checked against both ids AND both names, because a message that
    --    leaked the name would sail past an id-only check.
    assert position(v_org::text  in v_msg) = 0
       and position(v_org2::text in v_msg) = 0,
        'A: the refusal named an Organisation by id: ' || v_msg;
    assert v_msg !~* 'alderley' and v_msg !~* 'bellevue',
        'A: the refusal named an Organisation by name: ' || v_msg;
    assert v_msg ~* 'already holds',
        'A: the refusal did not say the person already holds that licence: ' || v_msg;

    --    And it changed nothing on either side.
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic;
    assert v_assg = v_staff, 'A: the refused assignment disturbed the seat they already held';
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic2;
    assert v_assg is null, 'A: the refused assignment still took the second Organisation''s seat';

    -- ==================================================================
    -- B. RE-ASSIGNING THE SAME SEAT TO THE SAME ACCOUNT IS STILL A NO-OP.
    --    accept_licence's two-sided flow and every retrying client depend on it, so
    --    a guard that fired on a replay would be a regression, not a stricter rule.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    perform public.assign_licence(v_lic, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic;
    assert v_assg = v_staff, 'B: re-assigning the same seat to the same account stopped being idempotent';

    -- ==================================================================
    -- C. propose_capture CARRIES THE SAME REFUSAL. Break it there and the guard in
    --    assign_licence becomes cosmetic: an admin need only offer the seat through
    --    this RPC instead.
    -- ==================================================================
    v_click := public.create_click(encode('alderley-sports-day'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '7 days', null);
    perform pg_temp.become(v_staff); perform public.join_click(v_ctok);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_staff);

    select l.id into v_lic3 from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    assert v_lic3 is not null, 'C: precondition — Alderley should still hold a spare photographer seat';
    v_raised := false;
    v_msg    := null;
    begin
        perform public.propose_capture(v_click, v_staff, v_lic3);
    exception when others then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised,
        'C: propose_capture offered a second photographer seat to somebody who already holds one';
    assert position(v_org::text in v_msg) = 0 and v_msg !~* 'alderley',
        'C: the refusal named an Organisation: ' || v_msg;
    --    And it is propose_capture's OWN refusal, not the index surfacing as a raw
    --    23505 behind it. Delete the guard from propose_capture.sql and this is the
    --    line that fails: the storage layer still refuses, but with a constraint
    --    name an administrator can do nothing with.
    assert v_msg ~* 'already holds',
        'C: the refusal was the raw constraint violation, not propose_capture''s sentence: ' || v_msg;
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic3;
    assert v_assg is null, 'C: the refused offer still assigned the seat';

    -- ==================================================================
    -- D. transfer_licence REFUSES ON THE DESTINATION. It is deliberately unguarded
    --    on the occupied SOURCE slot — moving a seat somebody holds is its whole
    --    job — so this case has to show that the refusal is about where the seat is
    --    going, not where it is.
    -- ==================================================================
    perform public.assign_licence(v_lic3, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic3;
    assert v_assg = v_other, 'D: precondition — the second staffer was not seated';

    v_raised := false;
    v_msg    := null;
    begin
        perform public.transfer_licence(v_lic, v_other);
    exception when others then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised, 'D: transfer_licence moved a seat into an account that already held one';
    assert position(v_org::text in v_msg) = 0 and v_msg !~* 'alderley',
        'D: the refusal named an Organisation: ' || v_msg;
    assert v_msg ~* 'already holds',
        'D: the refusal was the raw constraint violation, not transfer_licence''s sentence: ' || v_msg;
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic;
    assert v_assg = v_staff, 'D: the refused transfer still moved the seat away from its holder';

    --    THE CONTROL, so this case cannot pass by transfer_licence simply being
    --    broken: hand the destination's seat back, and the very same transfer works.
    --    That is the revoke-then-assign shape §7.8 says a handover now takes.
    perform public.revoke_licence(v_lic3);
    perform public.transfer_licence(v_lic, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic;
    assert v_assg = v_other, 'D: control — transfer_licence could not move the seat once the destination was free';
    perform public.transfer_licence(v_lic, v_staff);

    -- ==================================================================
    -- E. free_personal IS UNTOUCHED. Every account above already holds one, minted
    --    by create_account and ASSIGNED TO ITSELF, and every one of them has just
    --    taken or been offered a paid photographer seat without colliding.
    -- ==================================================================
    select count(*) into v_n from public.licence l
     where l.kind = 'free_personal' and l.product = 'photographer'
       and l.assignee_id = l.owner_id
       and l.owner_id in (v_admin, v_admin2, v_staff, v_other, v_payer, v_both, v_held, v_race);
    assert v_n = 8,
        'E: precondition — every account should hold a self-assigned free_personal photographer licence, found ' || v_n;
    assert exists (select 1 from public.licence l
                    where l.assignee_id = v_staff and l.kind = 'free_personal' and l.product = 'photographer')
       and exists (select 1 from public.licence l
                    where l.assignee_id = v_staff and l.kind = 'paid' and l.product = 'photographer'),
        'E: an account cannot hold its signup trial and a paid photographer seat at the same time, which is '
        'what dropping the index''s kind leg would enforce';

    -- ==================================================================
    -- F. CROSS-PRODUCT ON ONE ACCOUNT.
    --    F1 was REVERSED by A21 (2026-08-13): two paid Organisation seats of
    --    different products on one account are FORBIDDEN — photographer includes
    --    streaming. F2 (self-funded Streaming + Organisation photographer) is
    --    still ADR-0055 §2.4's protected case and must survive.
    -- ==================================================================
    --    F1 — Organisation photographer then Organisation streaming is refused.
    select l.id into v_lic3 from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    perform public.assign_licence(v_lic3, v_both);
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null
     limit 1;
    v_raised := false;
    v_msg := null;
    begin
        perform public.sponsor_stream_seat(v_seat, v_both);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised,
        'F1: an Organisation streaming seat was assigned to somebody who already holds an Organisation photographer seat';
    assert v_msg ~* 'sending and receiving rights',
        'F1: the refusal did not name sending and receiving rights: ' || coalesce(v_msg, '<null>');
    assert v_msg !~* 'organisation',
        'F1: the refusal named an Organisation: ' || v_msg;

    --    F2 — the self-funded subscriber. They pay for Streaming themselves; the
    --    school then seats them as a photographer. The invariant must not touch
    --    their own subscription, and the entitlement must still read as theirs.
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'web'::public.subscription_provider, 'opl-payer-sub', 'pro', now() + interval '30 days', null);
    perform pg_temp.become(v_admin);
    select l.id into v_lic3 from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    assert v_lic3 is not null, 'F2: precondition — Alderley should still hold a spare photographer seat';
    perform public.assign_licence(v_lic3, v_payer);
    select l.assignee_id into v_assg from public.licence l where l.id = v_lic3;
    assert v_assg = v_payer,
        'F2: a self-funding Streaming subscriber was refused an Organisation photographer seat';
    select e.status::text, e.source::text into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F2: seating a self-funding subscriber as a photographer disturbed their own subscription, got '
        || v_status || '/' || v_source;

    -- ==================================================================
    -- G. THE INDEX, NOT THE GUARD. Every refusal above is a plpgsql raise, and a
    --    plpgsql raise is exactly what a second write path walks around. This
    --    reaches PAST every function and writes the column directly, as postgres,
    --    which is the strongest bypass available inside this file.
    -- ==================================================================
    assert exists (select 1 from pg_indexes
                    where schemaname = 'public'
                      and indexname  = 'licence_one_paid_seat_per_assignee_product'),
        'G: the invariant''s index does not exist, so nothing below is enforcement';
    v_raised := false;
    v_msg    := null;
    begin
        update public.licence set assignee_id = v_staff where id = v_lic2;
    exception when unique_violation then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised,
        'G: a direct write handed one account a second paid photographer seat, so the rule lives only in '
        'the function bodies';
    assert v_msg ~ 'licence_one_paid_seat_per_assignee_product',
        'G: the storage layer refused, but not on the invariant''s index: ' || v_msg;

    -- ==================================================================
    -- H. THE HELD SEAT. A reservation names an INVITATION, not an account, so it
    --    cannot be inside the index; the rule is enforced at the two moments a
    --    reservation meets an account instead.
    -- ==================================================================
    --    H1 — RESERVING for somebody who already holds that licence is refused at
    --    the moment the admin acts, rather than taking a seat out of the pool for an
    --    arrival that could never take it.
    perform pg_temp.become(v_admin2);
    select i.invitation_id into v_inv
      from public.invite_organisation_members_by_email(v_org2, array['opl-other@test.local']) i;
    assert v_inv is not null, 'H1: precondition — the invitation should have been minted';
    --    v_other holds Alderley's photographer seat, moved there by case D's control.
    select count(*) into v_n from public.licence l
     where l.assignee_id = v_other and l.kind = 'paid' and l.product = 'photographer';
    assert v_n = 0, 'H1: precondition — case D was expected to leave v_other seatless, found ' || v_n;
    perform pg_temp.become(v_admin);
    select l.id into v_lic3 from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    assert v_lic3 is not null, 'H1: precondition — Alderley should still hold a spare photographer seat';
    perform public.assign_licence(v_lic3, v_other);

    perform pg_temp.become(v_admin2);
    v_raised := false;
    v_msg    := null;
    begin
        perform public.set_organisation_invitation_licence(v_org2, v_inv, 'photographer');
    exception when others then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised,
        'H1: a seat was held for somebody who already holds that licence, so it left the pool for an '
        'arrival that could never take it';
    assert position(v_org::text in v_msg) = 0 and v_msg !~* 'alderley',
        'H1: the refusal named the other Organisation: ' || v_msg;
    assert v_msg ~* 'already holds',
        'H1: the refusal did not say the person already holds that licence: ' || v_msg;
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org2 and l.held_for_invitation_id is not null;
    assert v_n = 0, 'H1: the refused reservation still took a seat out of the pool, found ' || v_n;

    --    H2 — AND IF THE STATE CHANGES IN BETWEEN, THE JOIN STILL HAPPENS. Reserve
    --    for somebody who holds nothing, THEN seat them elsewhere, then let them
    --    redeem. Without the degrade in accept_organisation_invitation the bind is a
    --    raw 23505 and the whole join aborts — refusing a legitimate join over a
    --    seat, which that function's own header already decided against.
    perform pg_temp.become(v_admin2);
    select i.invitation_id into v_inv
      from public.invite_organisation_members_by_email(v_org2, array['opl-held@test.local']) i;
    assert v_inv is not null, 'H2: precondition — the invitation should have been minted';
    perform public.set_organisation_invitation_licence(v_org2, v_inv, 'photographer');
    select l.id into v_seat from public.licence l where l.held_for_invitation_id = v_inv;
    assert v_seat is not null, 'H2: precondition — no seat was reserved';

    --    The state changes: Alderley seats them while the invitation sits unredeemed.
    perform pg_temp.become(v_admin);
    perform pg_temp.admit_org_member(v_org, v_held);
    select l.id into v_lic3 from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    assert v_lic3 is not null, 'H2: precondition — Alderley should still hold a spare photographer seat';
    perform public.assign_licence(v_lic3, v_held);

    --    Now they redeem Bellevue's invitation. The token IS the invitation id, as
    --    0117's own cases redeem it.
    perform pg_temp.become(v_held);
    perform public.accept_organisation_invitation(v_inv::text);

    assert exists (select 1 from public.organisation_membership m
                    where m.organisation_id = v_org2 and m.account_id = v_held and m.state = 'active'),
        'H2: the join was refused over a seat — the whole point of handing the reservation back';
    select l.assignee_id, l.held_for_invitation_id into v_assg, v_lic2
      from public.licence l where l.id = v_seat;
    assert v_assg is null,
        'H2: the reserved seat bound anyway, which the index should have refused';
    assert v_lic2 is null,
        'H2: the reservation was left standing, so the seat is still out of Bellevue''s pool';
    select count(*) into v_n from public.licence l
     where l.assignee_id = v_held and l.kind = 'paid' and l.product = 'photographer';
    assert v_n = 1,
        'H2: the invitee should hold exactly the one seat they already had, found ' || v_n;

    -- ------------------------------------------------------------------
    -- Case I's fixture, built here and repaired by the migration below.
    -- ------------------------------------------------------------------
    insert into pg_temp.opl_fixture (k, v) values
        ('org',   v_org),
        ('org2',  v_org2),
        ('race',  v_race);

    raise notice 'one-paid-licence-per-product, parts A-H: all assertions passed';
end $$;

-- ======================================================================
-- PART 2 — case I. THE REPAIR, replayed against a database that violates the
-- invariant, exactly as staging did on 2026-08-09 and again on 2026-08-12.
--
-- The violating state cannot be produced through any RPC once the guards and the
-- index are in place — that is the whole point of them — so it is written directly,
-- with the index dropped for the duration. Direct writes are how 0107 and 0113 model
-- states the functions no longer produce, and the transaction rolls back.
-- ======================================================================
do $$
declare
    v_org   uuid := (select v from pg_temp.opl_fixture where k = 'org');
    v_org2  uuid := (select v from pg_temp.opl_fixture where k = 'org2');
    v_race  uuid := (select v from pg_temp.opl_fixture where k = 'race');
    v_dupe  uuid := gen_random_uuid();     -- three photographer seats, distinct times
    v_tie   uuid := gen_random_uuid();     -- two photographer seats, IDENTICAL created_at
    v_sub   uuid;
    v_ids   uuid[];
    v_n     int;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_dupe, 'opl-dupe@test.local', now()),
        (v_tie,  'opl-tie@test.local',  now());
    perform pg_temp.become(v_dupe); perform public.create_account('opl-dupe@test.local');
    perform pg_temp.become(v_tie);  perform public.create_account('opl-tie@test.local');

    -- The indexes have to go before the violating rows can exist. 0119 recreates
    -- the per-product index; A21's 0124 one-Organisation-seat index is recreated
    -- after the 0119 passes below. Case I is about 0119's repair, not 0124's.
    drop index public.licence_one_paid_seat_per_assignee_product;
    drop index if exists public.licence_one_paid_organisation_seat_per_assignee;

    select l.subscription_id into v_sub from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' limit 1;

    -- THREE photographer seats for one account, minted a day apart, so "earliest"
    -- is unambiguous and the assertion is about created_at rather than about
    -- whatever order the table happens to return.
    insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product, created_at)
    values ('paid', null, v_org, v_dupe, v_sub, 'photographer', now() - interval '3 days'),
           ('paid', null, v_org, v_dupe, v_sub, 'photographer', now() - interval '2 days'),
           ('paid', null, v_org, v_dupe, v_sub, 'photographer', now() - interval '1 day');

    -- TWO with the SAME created_at, so the id half of the (created_at, id) order is
    -- what decides. Without it a tie would be resolved by the plan.
    insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product, created_at)
    values ('paid', null, v_org, v_tie, v_sub, 'photographer', now() - interval '10 days'),
           ('paid', null, v_org, v_tie, v_sub, 'photographer', now() - interval '10 days');

    -- TWO STREAMING seats for one parent, from two different Organisations, with a
    -- live sponsored entitlement pointing at the LATER one. This is the shape D3 was
    -- written for and the shape the repair has to unwind without lying: releasing
    -- the later seat must RE-POINT the entitlement at the school that still funds
    -- it. A raw UPDATE leaves it naming Bellevue, which by then funds nothing.
    insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product, created_at)
    values ('paid', null, v_org,  v_race, v_sub, 'streaming', now() - interval '5 days');
    insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product, created_at)
    select 'paid', null, v_org2, v_race, l.subscription_id, 'streaming', now() - interval '4 days'
      from public.licence l where l.organisation_id = v_org2 and l.product = 'streaming' limit 1;

    insert into public.stream_entitlement
        (account_id, status, source, sponsoring_organisation_id,
         pre_sponsorship_status, pre_sponsorship_source, updated_at)
    values (v_race, 'active', 'school_sponsored', v_org2, 'none', null, now())
    on conflict (account_id) do update
        set status                     = 'active',
            source                     = 'school_sponsored',
            sponsoring_organisation_id = v_org2,
            pre_sponsorship_status     = 'none',
            pre_sponsorship_source     = null,
            updated_at                 = now();

    -- The two tied seats, in the order the repair is supposed to use.
    select array_agg(l.id order by l.created_at, l.id) into v_ids
      from public.licence l
     where l.assignee_id = v_tie and l.kind = 'paid' and l.product = 'photographer';
    insert into pg_temp.opl_fixture (k, v) values
        ('dupe',      v_dupe),
        ('tie',       v_tie),
        ('tie_keep',  v_ids[1]),
        ('tie_drop',  v_ids[2]);

    select array_agg(l.id order by l.created_at, l.id) into v_ids
      from public.licence l
     where l.assignee_id = v_dupe and l.kind = 'paid' and l.product = 'photographer';
    insert into pg_temp.opl_fixture (k, v) values
        ('dupe_keep', v_ids[1]),
        ('dupe_2',    v_ids[2]),
        ('dupe_3',    v_ids[3]);

    select array_agg(l.id order by l.created_at, l.id) into v_ids
      from public.licence l
     where l.assignee_id = v_race and l.kind = 'paid' and l.product = 'streaming';
    insert into pg_temp.opl_fixture (k, v) values
        ('race_keep', v_ids[1]),
        ('race_drop', v_ids[2]);

    select count(*) into v_n
      from (select 1 from public.licence
             where kind = 'paid' and assignee_id is not null
             group by assignee_id, product having count(*) > 1) t;
    assert v_n = 3,
        'I: precondition — three violating (account, product) groups were seeded, the query found ' || v_n;

    raise notice 'one-paid-licence-per-product, case I fixture: seeded and index dropped';
end $$;

-- ---- PASS 1: the shipped migration, applied for real. ----
\i supabase/migrations/0119_one_paid_licence_per_account_per_product.sql

-- The idempotence baseline: every licence assignment as pass 1 left it, plus the
-- audit rows and notices it wrote.
create table pg_temp.opl_after_pass1 as
select l.id, l.assignee_id, l.held_for_invitation_id from public.licence l;
create table pg_temp.opl_audit_pass1 as
select a.id from public.audit_log a where a.action = 'organisation.seat_released_duplicate';
create table pg_temp.opl_entitlement_pass1 as
select e.account_id, e.status, e.source, e.sponsoring_organisation_id from public.stream_entitlement e;

-- ---- PASS 2: the same file again, unmodified. A second run must release nothing. ----
\i supabase/migrations/0119_one_paid_licence_per_account_per_product.sql

-- Restore A21's Organisation-wide index (dropped above so the 0119 fixture could
-- seed multi-seat violations). Idempotent; the repaired rows already satisfy it.
create unique index if not exists licence_one_paid_organisation_seat_per_assignee
    on public.licence (assignee_id)
    where kind = 'paid'
      and organisation_id is not null
      and assignee_id is not null;

do $$
declare
    v_org       uuid := (select v from pg_temp.opl_fixture where k = 'org');
    v_org2      uuid := (select v from pg_temp.opl_fixture where k = 'org2');
    v_dupe      uuid := (select v from pg_temp.opl_fixture where k = 'dupe');
    v_tie       uuid := (select v from pg_temp.opl_fixture where k = 'tie');
    v_race      uuid := (select v from pg_temp.opl_fixture where k = 'race');
    v_dupe_keep uuid := (select v from pg_temp.opl_fixture where k = 'dupe_keep');
    v_dupe_2    uuid := (select v from pg_temp.opl_fixture where k = 'dupe_2');
    v_dupe_3    uuid := (select v from pg_temp.opl_fixture where k = 'dupe_3');
    v_tie_keep  uuid := (select v from pg_temp.opl_fixture where k = 'tie_keep');
    v_tie_drop  uuid := (select v from pg_temp.opl_fixture where k = 'tie_drop');
    v_race_keep uuid := (select v from pg_temp.opl_fixture where k = 'race_keep');
    v_race_drop uuid := (select v from pg_temp.opl_fixture where k = 'race_drop');
    v_assg      uuid;
    v_sporg     uuid;
    v_status    text;
    v_source    text;
    v_n         int;
begin
    -- ==================================================================
    -- I.1 THE EARLIEST SEAT IS KEPT AND THE REST ARE RELEASED.
    -- ==================================================================
    select l.assignee_id into v_assg from public.licence l where l.id = v_dupe_keep;
    assert v_assg = v_dupe,
        'I.1: the repair released the EARLIEST paid seat rather than keeping it';
    select l.assignee_id into v_assg from public.licence l where l.id = v_dupe_2;
    assert v_assg is null, 'I.1: the second-oldest duplicate seat was not released';
    select l.assignee_id into v_assg from public.licence l where l.id = v_dupe_3;
    assert v_assg is null, 'I.1: the newest duplicate seat was not released';

    -- ==================================================================
    -- I.2 A created_at TIE STILL HAS EXACTLY ONE WINNER, decided by id. Without
    --     the id half of the order this is whichever row the plan returned first,
    --     which is not a repair rule, it is a coin toss.
    -- ==================================================================
    select l.assignee_id into v_assg from public.licence l where l.id = v_tie_keep;
    assert v_assg = v_tie, 'I.2: the tie was not broken towards the lower id';
    select l.assignee_id into v_assg from public.licence l where l.id = v_tie_drop;
    assert v_assg is null, 'I.2: the losing half of the tie was not released';

    -- ==================================================================
    -- I.3 THE INVARIANT HOLDS AND THE INDEX IS BACK. The migration asserts both of
    --     these itself and would have raised; asserted here too so this file fails
    --     on its own terms rather than on somebody else's.
    -- ==================================================================
    select count(*) into v_n
      from (select 1 from public.licence
             where kind = 'paid' and assignee_id is not null
             group by assignee_id, product having count(*) > 1) t;
    assert v_n = 0, 'I.3: a (account, product) group still holds more than one paid seat, count ' || v_n;
    assert exists (select 1 from pg_indexes
                    where schemaname = 'public'
                      and indexname  = 'licence_one_paid_seat_per_assignee_product'),
        'I.3: the migration did not recreate the invariant''s index';

    -- ==================================================================
    -- I.4 IT WENT THROUGH THE REVOKE PATH, NOT A RAW UPDATE, and this is the
    --     assertion that tells those two apart. The parent was sponsored by
    --     Bellevue's seat, which is the LATER one and therefore the one released.
    --     _release_sponsored_receive's survivor probe finds Alderley's seat still
    --     assigned and RE-POINTS the entitlement at it. A raw UPDATE would leave
    --     the pointer naming Bellevue, an Organisation that by then funds nothing —
    --     the stale-pointer failure that helper exists to prevent.
    -- ==================================================================
    select l.assignee_id into v_assg from public.licence l where l.id = v_race_keep;
    assert v_assg = v_race, 'I.4: the earlier streaming seat was released instead of kept';
    select l.assignee_id into v_assg from public.licence l where l.id = v_race_drop;
    assert v_assg is null, 'I.4: the later streaming seat was not released';

    select e.status::text, e.source::text, e.sponsoring_organisation_id
      into v_status, v_source, v_sporg
      from public.stream_entitlement e where e.account_id = v_race;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'I.4: the repair lapsed a parent whose remaining seat still funds them, got '
        || v_status || '/' || v_source;
    assert v_sporg = v_org,
        'I.4: the entitlement still names the Organisation whose seat was released, so the repair '
        'nulled a column instead of taking the revoke path';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_race;
    assert v_n = 0,
        'I.4: a parent whose access never changed was told their sponsorship ended, count ' || v_n;

    -- ==================================================================
    -- I.5 IT IS AUDITED. Four seats were released, so four rows carrying the
    --     migration ordinal, and each one names the licence and the account.
    -- ==================================================================
    select count(*) into v_n from public.audit_log a
     where a.action = 'organisation.seat_released_duplicate'
       and a.detail ->> 'migration' = '0119';
    assert v_n = 4, 'I.5: expected four released-seat audit rows, found ' || v_n;
    assert exists (select 1 from public.audit_log a
                    where a.action = 'organisation.seat_released_duplicate'
                      and (a.detail ->> 'licence_id')::uuid = v_dupe_3
                      and (a.detail ->> 'account_id')::uuid = v_dupe),
        'I.5: the audit row does not name the licence and the account it released';

    -- ==================================================================
    -- I.6 THE SECOND RUN IS A NO-OP. The migration was applied twice above; if the
    --     second pass had released anything, or written a second set of audit rows,
    --     or disturbed the entitlement, these three comparisons would differ. This
    --     is the property 0111 and 0112 were built for, and it matters here because
    --     this repo hand-relays SQL to staging.
    -- ==================================================================
    select count(*) into v_n
      from (select id, assignee_id, held_for_invitation_id from public.licence
            except
            select id, assignee_id, held_for_invitation_id from pg_temp.opl_after_pass1) t;
    assert v_n = 0, 'I.6: the second run of 0119 changed ' || v_n || ' licence row(s)';
    select count(*) into v_n
      from (select id from pg_temp.opl_after_pass1
            except
            select id from public.licence) t;
    assert v_n = 0, 'I.6: the second run of 0119 removed ' || v_n || ' licence row(s)';

    select count(*) into v_n from public.audit_log a
     where a.action = 'organisation.seat_released_duplicate'
       and a.id not in (select id from pg_temp.opl_audit_pass1);
    assert v_n = 0, 'I.6: the second run of 0119 wrote ' || v_n || ' further audit row(s)';

    select count(*) into v_n
      from (select account_id, status, source, sponsoring_organisation_id from public.stream_entitlement
            except
            select account_id, status, source, sponsoring_organisation_id from pg_temp.opl_entitlement_pass1) t;
    assert v_n = 0, 'I.6: the second run of 0119 changed ' || v_n || ' entitlement row(s)';

    raise notice 'one-paid-licence-per-product, case I: all assertions passed';
end $$;

rollback;
