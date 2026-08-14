-- 0108_organisation_sponsored_receive.test.sql
--
-- Contract under test:
--   A. An org admin holding an unassigned STREAMING seat can sponsor a parent:
--      the parent's entitlement becomes active/school_sponsored, and the seat
--      is assigned to them.
--   B. A NON-ADMIN cannot sponsor. This is the cross-account write, so it is
--      the assertion that matters most.
--   C. An admin cannot sponsor using a PHOTOGRAPHER seat.
--   D. Precedence: sponsorship does NOT overwrite an existing own_subscription.
--   E. Withdrawal RESTORES the pre-sponsorship state, frees the seat, and leaves
--      exactly ONE owed notice naming the organisation and the actor. The parent
--      here never started a streaming trial, so they go back to ('none', null) —
--      and because their signup trial has closed, the delivery gate correctly
--      REFUSES them: nobody is paying and the free window is over. Hard-coding
--      'lapsed' here would still be wrong — it would leave the parent worse off
--      than if the school had never touched them — which is founder decision D2,
--      and D2 is pinned by the five state assertions, not by the gate.
--   E3. The other two restore paths: a trial still in window comes back as
--      'trial', and a trial that has genuinely expired comes back as 'lapsed'.
--   F. Withdrawal does NOT lapse a parent who has their own subscription, and
--      owes them NO notice.
--   F2. TWO ORGANISATIONS, ONE PARENT (founder decision D3). Siblings at
--      different schools. Each school withdraws in turn: the first withdrawal
--      leaves the parent active and re-points the entitlement at the surviving
--      sponsor, and only the second one releases anything.
--   G. ESCALATION: a sponsored parent holds a paid STREAMING seat. Admitted to a
--      Click, they must still be REFUSED capture. Without the product predicate
--      in _licence_applies_to_click this passes silently and R49 buys R99.
--   H. SEAT-RETURN via revoke_licence lapses the previous assignee.
--   I. transfer_licence REFUSES an organisation streaming seat, leaves the seat
--      and the sponsorship untouched, still moves a PHOTOGRAPHER seat, and does
--      not lapse an entitlement a DIFFERENT seat funds — plus the structural check
--      that the release call is in the shipped definition.
--   J. The same three halves for assign_licence.
--   K. propose_capture REFUSES a streaming seat as the offered licence, and
--      leaves the seat unassigned. Today it assigns it silently.
--   L. propose_capture still assigns an UNASSIGNED photographer seat and does NOT
--      lapse a sponsored receive entitlement that a DIFFERENT seat funds; it now
--      REFUSES to re-point that seat to a second member (founder decision,
--      2026-08-06 — the occupied slot wins), leaving the first holder in place —
--      plus a structural check that the release call is actually in the shipped
--      definition. See the note above case L for why that half is structural.
--   M. The owed-notice outbox is deny-all and its enqueue helper is ungranted.
--   N. SEAT RETURN via remove_organisation_member (founder decision D1). Removing
--      a member unassigns EVERY organisation seat they hold and releases the
--      sponsorship riding on a streaming one: the streaming seat comes back
--      unassigned AND the entitlement is restored per D2, and a photographer seat
--      comes back unassigned too. This is the case the design document and the
--      plan used to disagree about.
--   O. AN ACTIVE ORGANISATION MEMBERSHIP IS A PRECONDITION FOR A SEAT (founder
--      decision D8). The member removed in case N cannot be re-sponsored and
--      cannot be handed an organisation seat until an admin admits them again by
--      name — which is what turns D1 from a one-shot sweep into an invariant. A29
--      changed what "removed" is (the row is DELETED, not flagged) and D8 holds
--      either way, because both states fail the same ACTIVE-membership test.
--      The personal (non-organisation) arm of assign_licence still works.
--   P. STRUCTURAL: every function that reads licence.assignee_id and then writes
--      it holds the row lock across both, and the release helper locks the
--      entitlement row it is about to write. Write skew needs two sessions and
--      this file has one, so the shipped text is what is asserted.
--   Q. A SUSPENDED ORGANISATION IS REFUSED BY EVERY GATED FUNCTION (founder
--      decision D7). Case E of 0104 asserts the predicate itself; this is the
--      other half of D7's claim — that ONE predicate removes the whole write
--      surface — and it can only be asserted where the whole surface exists.
--      Sponsoring, assigning, withdrawing, inviting and the subscription reconcile
--      all raise; a token minted while the organisation was still active is
--      refused at accept time by that function's own state guard; and all four
--      admin reads go quiet rather than raising. It runs in the body between O and
--      M for that reason, and restores 'active' before either of them.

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
    v_par    uuid := gen_random_uuid();
    v_payer  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_trial  uuid := gen_random_uuid();
    v_stale  uuid := gen_random_uuid();
    v_sib    uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    -- Never a member of any organisation in this file. Case Q needs an account
    -- that an accept could otherwise legitimately admit.
    v_out    uuid := gen_random_uuid();
    v_org    uuid;
    v_org2   uuid;
    -- The seat inventory, materialised ONCE and then indexed. See the comment at
    -- the point of use: every seat below must be a DISTINCT licence row.
    v_seats  uuid[];
    v_photos uuid[];
    v_seat   uuid;
    v_seat2  uuid;
    v_seat3  uuid;
    v_seat4  uuid;
    v_seat5  uuid;
    v_seat6  uuid;
    v_seat7  uuid;
    v_seat8  uuid;
    v_seat9  uuid;
    v_seat_a  uuid;
    v_seat_b  uuid;
    v_photo  uuid;
    v_photo2 uuid;
    v_photo3 uuid;
    v_photo4 uuid;
    v_pers   uuid;
    v_click  uuid;
    v_ctok   text;
    v_tok    text;
    v_status public.stream_entitlement_status;
    v_source public.stream_entitlement_source;
    v_prestat public.stream_entitlement_status;
    v_started timestamptz;
    -- Case G parks the parent's signup-trial licence here while it runs. See there.
    v_freeat timestamptz;
    v_sporg  uuid;
    v_assg   uuid;
    v_actor  uuid;
    v_licref uuid;
    v_n      int;
    v_raised boolean;
    v_msg    text;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'sp-admin@test.local', now()), (v_par, 'sp-parent@test.local', now()),
        (v_payer, 'sp-payer@test.local', now()), (v_other, 'sp-other@test.local', now()),
        (v_trial, 'sp-trial@test.local', now()), (v_stale, 'sp-stale@test.local', now()),
        (v_sib,   'sp-sibling@test.local', now()), (v_staff, 'sp-staff@test.local', now()),
        (v_out,   'sp-outsider@test.local', now());
    perform pg_temp.become(v_admin); perform public.create_account('sp-admin@test.local');
    perform pg_temp.become(v_par);   perform public.create_account('sp-parent@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('sp-payer@test.local');
    perform pg_temp.become(v_other); perform public.create_account('sp-other@test.local');
    perform pg_temp.become(v_trial); perform public.create_account('sp-trial@test.local');
    perform pg_temp.become(v_stale); perform public.create_account('sp-stale@test.local');
    perform pg_temp.become(v_sib);   perform public.create_account('sp-sibling@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('sp-staff@test.local');
    perform pg_temp.become(v_out);   perform public.create_account('sp-outsider@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.sync_organisation_subscription(v_org, 'web-sponsor-001', 4, 12, 'org', null);

    -- EVERY ACCOUNT THIS SCHOOL SEATS IS FIRST A MEMBER OF IT (founder decision
    -- D8). sponsor_stream_seat and the organisation arm of assign_licence both
    -- require an ACTIVE organisation_membership row. A22 retired cohort mint, so
    -- admission here is direct; redemption paths that still need a live token mint
    -- an addressed invitation at the point of use.
    perform pg_temp.admit_org_member(v_org, v_par);
    perform pg_temp.admit_org_member(v_org, v_payer);
    perform pg_temp.admit_org_member(v_org, v_trial);
    perform pg_temp.admit_org_member(v_org, v_stale);
    perform pg_temp.admit_org_member(v_org, v_sib);
    perform pg_temp.admit_org_member(v_org, v_other);
    perform pg_temp.become(v_admin);

    -- AGE THE ENTITLEMENT SUBJECTS OUT OF THEIR SIGNUP TRIAL, ONCE, UP FRONT.
    -- DO NOT DELETE THIS AS NOISE.
    --
    -- ADR-0042 made the free_personal licence create_account mints at signup a
    -- time-limited PHOTOGRAPHER licence, and a photographer licence carries
    -- streaming -- so _stream_entitlement_admits returns TRUE for any account
    -- minted less than _signup_trial_window() ago, whatever its entitlement says.
    -- Every account in this file was minted seconds ago at the top of it. Without
    -- this update every positive gate assertion below passes on the signup arm and
    -- CANNOT FAIL: cases A, E and E3 stay green with sponsor_stream_seat writing
    -- no entitlement at all, and case E3's negative assertion fails outright while
    -- the rule it names works perfectly.
    --
    -- These three are the accounts whose ENTITLEMENT is under test. Aging them out
    -- leaves the entitlement as the only thing the gate can answer from, which is
    -- the whole point of the file. The other accounts are untouched: their signup
    -- trials are not in anyone's way.
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id in (v_par, v_trial, v_stale);

    -- BIND EVERY SEAT VARIABLE TO A DISTINCT LICENCE ROW, ONCE, UP FRONT.
    --
    -- This is not tidiness. All sixteen of this organisation's seats are minted by
    -- a SINGLE bulk `insert ... from generate_series(...)` inside
    -- sync_organisation_subscription, so licence.created_at is the transaction
    -- timestamp for every one of them and an ordering of `created_at, id` collapses
    -- to `id` alone. Re-querying "the first unassigned seat" after an earlier seat
    -- has been freed therefore hands back the SAME minimum-id row every time, and
    -- six of the variables below would silently alias onto one licence — after
    -- which a case asserting that seat X is unassigned reads a row some other case
    -- has since assigned, and the file fails for a reason that has nothing to do
    -- with the behaviour under test. Materialising the inventory in a stable order
    -- and indexing it is what makes each case below independent of every other.
    select array_agg(l.id order by l.id) into v_seats
      from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming';
    assert coalesce(array_length(v_seats, 1), 0) = 12,
        'setup: expected 12 streaming seats, got ' || coalesce(array_length(v_seats, 1), 0);
    select array_agg(l.id order by l.id) into v_photos
      from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer';
    assert coalesce(array_length(v_photos, 1), 0) = 4,
        'setup: expected 4 photographer seats, got ' || coalesce(array_length(v_photos, 1), 0);

    v_seat   := v_seats[1];    -- A, then re-sponsored in L
    v_seat2  := v_seats[2];    -- D, the self-paying parent
    v_seat3  := v_seats[3];    -- H, revoke_licence
    v_seat4  := v_seats[4];    -- I, transfer_licence
    v_seat5  := v_seats[5];    -- J, assign_licence
    v_seat6  := v_seats[6];    -- E3, the mid-trial parent
    v_seat7  := v_seats[7];    -- E3, the expired-trial parent
    v_seat_a := v_seats[8];    -- F2, Greenfield's half of the two-school case
    v_seat8  := v_seats[9];    -- N and O, the staffer
    v_seat9  := v_seats[10];   -- Q, never assigned, so only the D7 gate can refuse it
    v_photo  := v_photos[1];   -- C and L
    v_photo2 := v_photos[2];   -- N and O
    v_photo3 := v_photos[3];   -- I
    v_photo4 := v_photos[4];   -- J

    -- Guard against a VACUOUS case B. An exception handler cannot tell "denied"
    -- from "function does not exist", so B would pass in the red phase for the
    -- wrong reason. Assert the function is actually there first.
    assert to_regprocedure('public.sponsor_stream_seat(uuid, uuid)') is not null,
        'B: sponsor_stream_seat is missing; case B would pass vacuously';

    -- B: a non-admin must not be able to do this.
    perform pg_temp.become(v_par);
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'B: a non-admin sponsored a seat';
    assert not exists (select 1 from public.stream_entitlement e
                        where e.account_id = v_par and e.status = 'active'),
        'B: a non-admin call still granted an entitlement';

    -- A. The admin sponsors.
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat, v_par);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'A: sponsored parent is not active';
    assert v_source = 'school_sponsored', 'A: source is not school_sponsored';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg = v_par, 'A: seat not assigned to the parent';
    assert public._stream_entitlement_admits(v_par), 'A: gate does not admit the sponsored parent';

    -- C. A photographer seat cannot sponsor.
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_photo, v_payer);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'C: a photographer seat was used to sponsor receive';

    -- D. Precedence: an own subscription is not overwritten.
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider, 'storekit-sp-payer', 'stream', null, null);
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat2, v_payer);
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_payer;
    assert v_source = 'own_subscription', 'D: sponsorship overwrote an own subscription';

    -- G. ESCALATION. The parent holds a paid STREAMING seat (case A). Admitted to a
    --    Click, they must still be REFUSED capture. Before the product predicate
    --    landed in _licence_applies_to_click this succeeded: kind='paid' was the
    --    whole test.
    --
    --    HOW THIS CASE WENT BLIND, AND WHY THE BACKDATE BELOW IS LOAD-BEARING.
    --    It used to isolate itself with a SCHOOL Click, on the reasoning that
    --    free_personal only ever applied to a family-category Click. ADR-0042
    --    voided that reasoning: the signup trial applies to ANY Click while its
    --    window is open, and create_account minted v_par a free_personal
    --    photographer licence seconds ago at the top of this file. So
    --    accept_capture would now succeed on the TRIAL arm, and the assertion
    --    below would fail while the protection it names is perfectly intact.
    --
    --    Age that licence out of its window and the trial arm cannot answer, which
    --    leaves the sponsored STREAMING seat as the only licence in play — exactly
    --    the thing under test. DO NOT DELETE THIS UPDATE as noise: without it this
    --    case passes whether or not the product predicate exists.
    --
    --    v_par is ALREADY outside their signup window: the block at the top of
    --    this file ages all three entitlement subjects out once, up front, for the
    --    same reason. So this park-and-restore is belt and braces rather than the
    --    thing doing the work — it is kept because a future edit narrowing that
    --    account list would otherwise re-blind this case silently, and because
    --    restoring the row leaves the licence exactly as this case found it.
    --    Nothing downstream now depends on v_par being back INSIDE the window;
    --    case E asserts the gate REFUSES them precisely because it is closed.
    select l.created_at into v_freeat from public.licence l
      where l.kind = 'free_personal' and l.owner_id = v_par;
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_par;

    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_par);
    perform public.join_click(v_ctok);
    --    THE ADMIN ADMITS THE PARENT, and that step is load-bearing — do not remove it.
    --    join_click lands them 'pending', and since migration 0101 accept_capture refuses a
    --    pending member outright (accepting a ROLE is no longer a way to gain MEMBERSHIP: the
    --    old side entrance bypassed admit_member's admin gate, the group-key distribution and
    --    the admitted_at stamp). Left pending, this case still went green — on the WRONG
    --    refusal. It would have stayed green with the product predicate ripped back out of
    --    _licence_applies_to_click, which is the entire escalation it exists to catch. Hence
    --    the admit, and hence the assertion on the refusal TEXT below.
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_par);
    perform pg_temp.become(v_par);
    select count(*) into v_n from public.membership m
      where m.click_id = v_click and m.account_id = v_par and m.state = 'active';
    assert v_n = 1,
        'G PRECONDITION: the parent is not an ACTIVE member, so accept_capture refuses on '
        'membership and the streaming-seat escalation is never actually tested';
    v_raised := false;
    begin
        perform public.accept_capture(v_click);
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'G: a sponsored parent self-granted capture from a streaming seat';
    --    TWO HALVES GUARD THIS CASE AND BOTH ARE LOAD-BEARING. DO NOT TIDY EITHER AWAY.
    --
    --    This case was once GREEN FOR THE WRONG REASON, and that was proven rather than
    --    suspected: it was run with the streaming-seat capture escalation deliberately
    --    reintroduced (the `product` predicate dropped from _licence_applies_to_click's paid
    --    arm) and it still reported a pass. It was refusing on MEMBERSHIP the whole time, so
    --    the escalation it exists to catch walked straight through it.
    --
    --      (a) THE BACKDATE ABOVE makes the subject genuinely lapsed. Every account in this
    --          file is minted seconds earlier and holds an in-window signup licence, which
    --          post-ADR-0042 applies to ANY Click. Without it the trial arm answers the gate,
    --          accept_capture SUCCEEDS, and this case can never go green at all — it fails
    --          while the protection it names is perfectly intact. The backdate is what lets
    --          the case reach the licence arm; it is not what makes the case honest.
    --      (b) THE ASSERTION BELOW is what makes it honest. It proves the refusal came from
    --          the LICENCE and not from the membership or principal checks. Without it the
    --          case passes on whichever refusal fires first, which is exactly how it went
    --          blind: left PENDING, accept_capture refuses on MEMBERSHIP, and a bare
    --          `assert v_raised` reports a pass with the escalation wide open.
    --
    --    THIS IS MEASURED, NOT ASSERTED. Running case G against a deliberately reintroduced
    --    escalation (the `product` predicate dropped from _licence_applies_to_click's paid
    --    arm) gives, on this exact construction:
    --
    --      escalation live, member ADMITTED   -> accept_capture SUCCEEDS, no raise
    --                                            -> `assert v_raised` fails, case RED. Caught.
    --      escalation live, member PENDING    -> refuses on MEMBERSHIP
    --                                            -> a bare `assert v_raised` PASSES. FALSE GREEN.
    --                                            -> this text assertion fails. Caught.
    --      gate correct,   member PENDING     -> refuses on MEMBERSHIP
    --                                            -> bare assert passes, text assertion fails.
    --                                               Right answer, wrong reason. Caught.
    --      no backdate (either gate)          -> accept_capture SUCCEEDS, case RED regardless.
    --
    --    So (a) and (b) guard DIFFERENT failures and neither substitutes for the other: (a)
    --    stops a permanent false RED that would get the case deleted as flaky, (b) stops the
    --    false GREEN that actually happened. Remove either and a proven hole re-opens. An
    --    assertion that cannot pass, or one that passes on a different refusal than the one it
    --    names, is worse than one that fails: it reports safety that was never measured.
    --
    --    ON THE SUBSTRING. It tracks accept_capture's current sentence, which was rewritten
    --    when the old copy ("no applicable licence ... free_personal is family-only") went
    --    wrong twice over under ADR-0042. Its discriminating power was VERIFIED, not assumed:
    --    checked against all three of accept_capture's raises, '%no licence grants capture%'
    --    matches the LICENCE refusal and matches NEITHER the membership refusal ('caller is
    --    not an active member of %') NOR the principal one ('no authenticated principal').
    --    If the copy is rewritten again, re-point this and re-check it the same way.
    assert v_msg like '%no licence grants capture%',
        'G: accept_capture refused, but not on the LICENCE — got: ' || coalesce(v_msg, '<null>')
        || '. A refusal for any other reason (membership, principal) leaves the streaming-seat '
        'escalation untested.';
    assert not exists (select 1 from public.membership m
                        where m.click_id = v_click and m.account_id = v_par and m.can_capture),
        'G: can_capture was set despite the raise';

    update public.licence l set created_at = v_freeat
     where l.kind = 'free_personal' and l.owner_id = v_par;

    -- E. Withdrawal RESTORES the pre-sponsorship state, frees the seat, owes ONE
    --    notice. v_par had NO entitlement row before case A sponsored them, so the
    --    state being restored is ('none', trial_started_at null) — what used to be
    --    called the latent-trial arm. Withdrawal must put that back and must not
    --    hard-code 'lapsed', which would leave the parent WORSE OFF than if the
    --    school had never touched them, with no way back except paying. That is
    --    founder decision D2 and these assertions pin it.
    --
    --    WHAT THE LAST ASSERTION NOW MEANS. ADR-0042 removed the latent arms from
    --    _stream_entitlement_admits, so ('none', null) no longer admits by itself.
    --    v_par's signup trial was aged out at the top of this file, so nothing is
    --    funding them and the gate REFUSES — which is the correct answer, not a
    --    regression: their free window is over and neither they nor a school is
    --    paying. D2 is not weakened by that. D2 says withdrawal must return the
    --    parent to exactly where they stood and never to somewhere worse, and the
    --    five state assertions above are what pin it: status back to 'none',
    --    source, trial start, sponsoring organisation and snapshot all cleared.
    --    Had the gate been asserted positive here it would have been asserting the
    --    signup arm, which has nothing to do with withdrawal.
    perform pg_temp.become(v_admin);
    perform public.withdraw_stream_sponsorship(v_seat);
    select e.status, e.source, e.trial_started_at, e.sponsoring_organisation_id,
           e.pre_sponsorship_status
      into v_status, v_source, v_started, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'none',
        'E: withdrawal did not restore the latent state, got ' || v_status;
    assert v_source is null, 'E: withdrawal left a stale source behind';
    assert v_started is null, 'E: withdrawal invented a trial start';
    assert v_sporg is null, 'E: withdrawal left the sponsoring organisation set';
    assert v_prestat is null, 'E: withdrawal did not clear the pre-sponsorship snapshot';
    assert not public._stream_entitlement_admits(v_par),
        'E: withdrawal left a parent admitted whose signup trial has closed';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg is null, 'E: seat not returned to the pool';

    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E: expected exactly one owed notice, got ' || v_n;
    select d.actor_account_id, d.licence_id into v_actor, v_licref
      from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_actor = v_admin, 'E: the owed notice does not name who did it';
    assert v_licref = v_seat, 'E: the owed notice does not name the seat';
    assert exists (select 1 from public.account_notice_delivery d
                    where d.target_account_id = v_par
                      and d.kind = 'sponsorship-withdrawn'
                      and d.channel = 'email'
                      and d.organisation_id = v_org),
        'E: the owed notice is not routed to email for this organisation';

    -- E2. A second withdrawal on the same, now-unassigned seat is a no-op and
    --     owes nothing further.
    perform public.withdraw_stream_sponsorship(v_seat);
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E2: an idempotent re-withdrawal owed a second notice, count = ' || v_n;

    -- E3. The other two restore paths, so all three of D2's outcomes are covered
    --     rather than only the latent one.
    --
    --     v_trial is mid-trial when the school sponsors them. Their trial clock is
    --     untouched by sponsorship — sponsor_stream_seat never writes
    --     trial_started_at or trial_expires_at — so withdrawal must hand them back
    --     the trial they still had, not lapse them out of it.
    perform pg_temp.become(v_admin);
    insert into public.stream_entitlement
        (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
    values
        (v_trial, 'trial', 'trial', now() - interval '2 days', now() + interval '28 days', now());
    perform public.sponsor_stream_seat(v_seat6, v_trial);
    select e.status, e.pre_sponsorship_status into v_status, v_prestat
      from public.stream_entitlement e where e.account_id = v_trial;
    assert v_status = 'active', 'E3: sponsorship did not activate the mid-trial parent';
    assert v_prestat = 'trial', 'E3: the snapshot did not record the trial, got ' || v_prestat;
    perform public.withdraw_stream_sponsorship(v_seat6);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_trial;
    assert v_status = 'trial',
        'E3: an in-window trial was not restored, got ' || v_status;
    assert v_source = 'trial', 'E3: the restored trial has the wrong source, got ' || v_source;
    assert public._stream_entitlement_admits(v_trial),
        'E3: the delivery gate does not admit a restored in-window trial';

    --     v_stale started a trial that has since expired. The snapshot says
    --     'trial' but the clock says otherwise, so the honest restore is 'lapsed'
    --     — the sponsorship is undone, not improved on. Deriving from the snapshot
    --     alone would hand them a dead trial; deriving from the clock alone would
    --     be right here and WRONG for a row that was already lapsed with no trial
    --     ever started, which is why both are read.
    insert into public.stream_entitlement
        (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
    values
        (v_stale, 'trial', 'trial', now() - interval '40 days', now() - interval '10 days', now());
    perform public.sponsor_stream_seat(v_seat7, v_stale);
    assert public._stream_entitlement_admits(v_stale),
        'E3: sponsorship did not admit the expired-trial parent';
    perform public.withdraw_stream_sponsorship(v_seat7);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_stale;
    assert v_status = 'lapsed',
        'E3: an expired trial was not restored to lapsed, got ' || v_status;
    assert not public._stream_entitlement_admits(v_stale),
        'E3: the gate admits a parent whose trial genuinely expired';

    -- F. Withdrawal leaves a self-paying account alone, and owes it NOTHING.
    perform public.withdraw_stream_sponsorship(v_seat2);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F: withdrawal lapsed an account that pays for itself';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_payer;
    assert v_n = 0, 'F: a self-paying account was told its sponsorship lapsed';

    -- F2. TWO ORGANISATIONS, ONE PARENT — NOW A HAND-OFF, NOT AN OVERLAP. A family
    --     with children at two schools. Founder decision D3 (2026-07-28) let both
    --     schools hold their own assigned seat for the same parent at the same time;
    --     the later rule of docs/data-model.md §7.8 (2026-08-09) does not — "nor two
    --     streaming seats, from any combination of Organisations" — so the second
    --     school is refused its seat, and the parent moves between schools by
    --     withdraw-then-sponsor with a gap in between. That is the same consequence
    --     §7.8 states for a photographer moving between schools.
    --
    --     WHAT THIS CASE STOPPED BEING ABLE TO PROVE, said plainly rather than left
    --     as a hole: the D3 survivor probe in _release_sponsored_receive and the
    --     re-point it performs, and _light_sponsored_receive's
    --     'organisation.sponsorship_displaced_prior' audit branch, are no longer
    --     reachable through a second Organisation, and there is no other way for
    --     THIS file to reach them. The survivor probe does still have one live
    --     caller — migration 0119's repair, where duplicates exist for the length of
    --     one statement — and 0119's own test asserts it there. The audit branch has
    --     none, and is kept only because narrowing §7.8 back to photographers would
    --     make both live again; their headers say exactly that. If that narrowing
    --     ever happens, this case is the one to restore, and the shape it had is in
    --     git.
    --
    --     WHAT IT PROVES INSTEAD, and all of it is new ground: the refusal itself,
    --     that the refusal names NEITHER Organisation, that it costs the first
    --     school nothing and consumes nothing of the second's pool, and that the
    --     restore-and-notify tail still fires exactly once when the funder does
    --     finally withdraw.
    perform pg_temp.become(v_other);
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    perform public.sync_organisation_subscription(v_org2, 'web-sponsor-002', 0, 2, 'org', null);
    --     The sibling joins Riverside too: D8 scopes the membership requirement to
    --     the organisation whose seat is being handed over, so being a Greenfield
    --     parent does not admit them to a Riverside seat.
    perform pg_temp.admit_org_member(v_org2, v_sib);
    perform pg_temp.become(v_other);
    --     Only ONE Riverside seat is ever taken, so a single ordered pick is
    --     unambiguous here in a way that repeated picks from Greenfield were not.
    select l.id into v_seat_b from public.licence l
      where l.organisation_id = v_org2 and l.product = 'streaming' and l.assignee_id is null
      order by l.id limit 1;

    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat_a, v_sib);
    select e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_sporg = v_org, 'F2: the first sponsorship did not name Greenfield';
    assert v_prestat = 'none', 'F2: the first sponsorship snapshot is wrong, got ' || v_prestat;

    --     Riverside tries second, and is REFUSED. §7.8 / 0119's partial unique index.
    perform pg_temp.become(v_other);
    v_raised := false;
    v_msg    := null;
    begin
        perform public.sponsor_stream_seat(v_seat_b, v_sib);
    exception when others then
        v_raised := true;
        v_msg    := sqlerrm;
    end;
    assert v_raised,
        'F2: a second Organisation was allowed to hold a streaming seat for a parent who already has one';

    --     THE REFUSAL NAMES NEITHER ORGANISATION. An Organisation learns commercial
    --     facts about its OWN relationship (ADR-0055 §2.1); somebody's other
    --     affiliation is not one of them, and the admin reading this message is
    --     Riverside's. Checked against both ids and both names, because a message
    --     that leaked the name would pass an id-only check.
    assert position(v_org::text  in v_msg) = 0
       and position(v_org2::text in v_msg) = 0,
        'F2: the refusal named an Organisation by id: ' || v_msg;
    assert v_msg !~* 'greenfield' and v_msg !~* 'riverside',
        'F2: the refusal named an Organisation by name: ' || v_msg;
    --     And it is sponsor_stream_seat's OWN sentence, not 0119's index surfacing
    --     as a raw 23505 behind it. Delete the guard and this is the line that
    --     fails: the write is still refused, but by a constraint name.
    assert v_msg ~* 'already holds',
        'F2: the refusal was the raw constraint violation, not a sentence: ' || v_msg;

    --     AND IT COST NOBODY ANYTHING. Greenfield keeps its seat and the parent's
    --     entitlement is exactly as it was; Riverside's seat is still spare, so a
    --     refused sponsorship does not quietly consume from its pool.
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat_a;
    assert v_assg = v_sib, 'F2: the refused sponsorship disturbed the first school''s seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat_b;
    assert v_assg is null, 'F2: the refused sponsorship still took the second school''s seat';
    select e.status, e.source, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_source, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'F2: the refused sponsorship disturbed the entitlement, got ' || v_status || '/' || v_source;
    assert v_sporg = v_org, 'F2: the refused sponsorship moved the pointer';
    assert v_prestat = 'none', 'F2: the refused sponsorship overwrote the snapshot, got ' || v_prestat;
    assert not exists (select 1 from public.audit_log a
                        where a.action = 'organisation.sponsorship_displaced_prior'
                          and a.target_id = v_org2),
        'F2: a refused sponsorship was recorded as having displaced a prior sponsor';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_sib;
    assert v_n = 0, 'F2: a parent whose access never changed was sent a notice';

    --     Greenfield withdraws. Nothing funds them now, so the restore fires and the
    --     notice is owed — the same tail this case always had, reached by one
    --     withdrawal instead of two.
    perform pg_temp.become(v_admin);
    perform public.withdraw_stream_sponsorship(v_seat_a);
    select e.status, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'none',
        'F2: the withdrawal did not restore the pre-sponsorship state, got ' || v_status;
    assert v_sporg is null, 'F2: the withdrawal left a sponsoring organisation';
    assert v_prestat is null, 'F2: the withdrawal did not clear the snapshot';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_sib and d.state = 'pending';
    assert v_n = 1, 'F2: expected exactly one owed notice after the withdrawal, got ' || v_n;

    --     AND NOW THE HAND-OFF LANDS. With Greenfield's seat handed back, Riverside
    --     can seat the same parent — so the refusal above was about the invariant
    --     and not about Riverside, and the sibling case still works, sequentially.
    --     This is the gap §7.8 accepts, made visible: the parent was unsponsored in
    --     between, and their access came back only when the second school acted.
    perform pg_temp.become(v_other);
    perform public.sponsor_stream_seat(v_seat_b, v_sib);
    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_sporg
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'F2: the second school could not pick the parent up after the first let go, got '
        || v_status || '/' || v_source;
    assert v_sporg = v_org2, 'F2: the hand-off did not move the pointer to the school now paying';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_sib and d.state = 'pending';
    assert v_n = 1, 'F2: the hand-off manufactured a second notice, got ' || v_n;

    --     Caller restored to Greenfield's admin, because the cases below run as the
    --     admin this file has used throughout and the hand-off above is the only
    --     step that ends on a different one.
    perform pg_temp.become(v_admin);

    -- H. SEAT RETURN via revoke_licence. Re-sponsor onto a fresh seat, then
    --    revoke it as a plain seat operation. The entitlement must follow.
    --    revoke_licence is deliberately NOT given the streaming refusal that
    --    assign_licence and transfer_licence get in cases I and J: FREEING a seat
    --    is not HANDING ONE OUT, and freeing one is exactly what has to keep
    --    working for the entitlement to be able to follow it.
    perform public.sponsor_stream_seat(v_seat3, v_par);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'H: re-sponsorship did not reactivate the parent';

    perform public.revoke_licence(v_seat3);
    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_sporg
      from public.stream_entitlement e where e.account_id = v_par;
    --    The seat-return assertion is that the SPONSORSHIP ended, not that the
    --    parent landed on any particular tier — which tier is D2's business and
    --    is asserted in E and E3. v_par never started a trial, so the restore puts
    --    them back on the latent arm.
    assert v_source is distinct from 'school_sponsored',
        'H: revoke_licence left the previous assignee sponsored';
    assert v_sporg is null, 'H: revoke_licence left the sponsoring organisation set';
    assert v_status = 'none',
        'H: revoke_licence did not restore the pre-sponsorship state, got ' || v_status;
    -- One live notice per (account, organisation): the re-arm updates, never duplicates.
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'H: the owed notice duplicated instead of re-arming, count = ' || v_n;
    select d.licence_id into v_licref from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_licref = v_seat3, 'H: the re-armed notice still names the old seat';

    -- I. transfer_licence. A GENERIC seat path must not be able to hand out an
    --    organisation STREAMING seat, because it writes licence.assignee_id and
    --    nothing else: no entitlement is created, so the school pays for a seat
    --    that funds nothing, the seat counts towards D4's assigned-seat pre-flight
    --    so the school can no longer cancel it, and _release_sponsored_receive's
    --    survivor probe counts it as a live funder. Nothing anywhere reconciles
    --    "assigned streaming seat with no entitlement" — _stream_entitlement_admits
    --    reads status alone and no read RPC joins the two. sponsor_stream_seat is
    --    the only path that may assign one, and it writes both halves together.
    perform public.sponsor_stream_seat(v_seat4, v_par);
    v_raised := false;
    begin
        perform public.transfer_licence(v_seat4, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: transfer_licence handed out an organisation streaming seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat4;
    assert v_assg = v_par, 'I: the refused transfer still moved the streaming seat';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'I: the refused transfer disturbed the sponsorship, got ' || v_status;

    --    A PHOTOGRAPHER seat still transfers — the guard must not break what it is
    --    meant to allow — and doing so does NOT lapse the receive entitlement that
    --    v_seat4 is funding, because the helper reads the moved seat's own product.
    --    A21: do not park the photographer seat on v_par first — assigning
    --    Organisation photographer would drop their Organisation streaming seat.
    perform public.assign_licence(v_photo3, v_other);
    perform public.transfer_licence(v_photo3, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo3;
    assert v_assg = v_staff, 'I: transfer_licence did not re-point a photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active',
        'I: transferring a photographer seat lapsed an entitlement a streaming seat funds';

    --    STRUCTURAL, for the same reason as case L: with the refusal in place no
    --    reachable input lets transfer_licence re-point a seat the helper acts on,
    --    so the release call is defence in depth and is asserted against the
    --    shipped definition rather than by weakening the guard to test it.
    assert pg_get_functiondef(to_regprocedure('public.transfer_licence(uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'I: transfer_licence does not route through the shared release helper';

    --    Put v_seat4 back so the inventory is clean for the cases below, and hand
    --    v_photo3 back too. Since the 2026-08-09 founder decision
    --    (docs/data-model.md §7.8) one account holds at most one paid photographer
    --    seat, so leaving this one on v_staff would make case J's own positive
    --    control -- assigning v_photo4 to the same account -- fail on the invariant
    --    rather than prove what it is there to prove.
    perform public.withdraw_stream_sponsorship(v_seat4);
    perform public.revoke_licence(v_photo3);

    -- J. assign_licence, the same three halves. It has the same shape as
    --    transfer_licence and therefore the same hole, and it is additionally the
    --    path an admin would most naturally reach for when seating a parent.
    perform public.sponsor_stream_seat(v_seat5, v_par);
    v_raised := false;
    begin
        perform public.assign_licence(v_seat5, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: assign_licence handed out an organisation streaming seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat5;
    assert v_assg = v_par, 'J: the refused assignment still moved the streaming seat';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'J: the refused assignment disturbed the sponsorship, got ' || v_status;

    perform public.assign_licence(v_photo4, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo4;
    assert v_assg = v_other, 'J: assign_licence did not assign a photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active',
        'J: assigning a photographer seat lapsed an entitlement a streaming seat funds';

    assert pg_get_functiondef(to_regprocedure('public.assign_licence(uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'J: assign_licence does not route through the shared release helper';

    --    Free v_seat5 and v_par's entitlement again, so case K and case L start from
    --    the same place the original file left them -- and v_photo4 with them, for
    --    the reason case I hands v_photo3 back: case L moves v_photo onto this same
    --    account, and §7.8 allows it only one paid photographer seat at a time.
    perform public.withdraw_stream_sponsorship(v_seat5);
    perform public.revoke_licence(v_photo4);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'none' and v_source is null,
        'J: withdrawing the last seat did not restore the parent, got ' || v_status;

    -- K. propose_capture is the seat re-point path that looks least like one, and
    --    its first fix is a hard refusal, the same one cases I and J assert for
    --    transfer_licence and assign_licence. v_par is a member of v_click from
    --    case G, and v_admin owns every org seat through is_licence_owner's
    --    organisation arm, so today this call silently hands a receive-only R49
    --    seat over as the licence half of a photographer offer. It must raise, and
    --    leave the seat alone. v_seat3 is unassigned: case H revoked it and
    --    nothing since has touched it.
    perform pg_temp.become(v_admin);
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat3;
    assert v_assg is null, 'K: precondition — v_seat3 should be unassigned after case H';
    v_raised := false;
    begin
        perform public.propose_capture(v_click, v_par, v_seat3);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'K: propose_capture offered a streaming seat as a capture licence';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat3;
    assert v_assg is null, 'K: the refused offer still assigned the streaming seat';

    -- L. The second fix. Two halves, and the note matters.
    --
    --    BEHAVIOURAL half: a PHOTOGRAPHER seat is still offerable (the guard must
    --    not break what it is meant to allow), re-pointing it works, and doing so
    --    does NOT lapse a sponsored receive entitlement that a DIFFERENT seat is
    --    funding. That last assertion is the live consequence of routing through
    --    the helper, which reads the seat's own product before it touches
    --    anything.
    --
    --    STRUCTURAL half: with fix 1 in place a streaming seat can never reach
    --    the update inside propose_capture, so there is no reachable input for
    --    which the release call changes an entitlement. It is defence in depth —
    --    against a third product, against a loosened guard, and against the
    --    ADR-0050 accident of a later rebuild dropping the line. A behavioural
    --    assertion would require deliberately weakening fix 1, which is testing a
    --    bug. So the call is asserted against the SHIPPED definition instead.
    --    That is honest, and it still fails in the red phase.
    --
    --    v_seat is unassigned: case E withdrew it. Re-sponsor v_par on it, so the
    --    parent's live entitlement is funded by a STREAMING seat while the
    --    PHOTOGRAPHER seat moves underneath them.
    perform public.sponsor_stream_seat(v_seat, v_par);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'L: re-sponsorship did not reactivate the parent';

    -- v_photo is still unassigned: case C only tried to SPONSOR from it, and that
    -- raised. (v_photo3 and v_photo4 were handed back at the end of cases I and J,
    -- so v_other holds no photographer seat here and the transfer at the foot of
    -- this case is not refused by §7.8; v_photo2 is held back for cases N and O.)
    perform public.propose_capture(v_click, v_par, v_photo);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_par, 'L: propose_capture did not assign the photographer seat';
    -- A21: assigning Organisation photographer DROPS the Organisation streaming
    -- seat immediately (photographer includes streaming). Receive still admits via
    -- the photographer seat; the school_sponsored entitlement row is restored.
    assert not exists (select 1 from public.licence l
                        where l.id = v_seat and l.assignee_id = v_par),
        'L: assigning a photographer seat left the Organisation streaming seat assigned';
    assert public._stream_entitlement_admits(v_par),
        'L: after photographer assign, receive no longer admits (photographer should include streaming)';

    -- Offering the SAME seat again to the SAME member stays an idempotent no-op.
    -- accept_capture's two-sided flow and every retrying client depend on that, so
    -- the refusal below must not be reached by a replay.
    perform public.propose_capture(v_click, v_par, v_photo);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_par, 'L: re-offering the same seat to the same member stopped being idempotent';

    -- THE OCCUPIED SLOT WINS (founder decision, 2026-08-06). This used to re-point
    -- the seat silently, which is the bug: two admins offering the same seat to two
    -- different members both got `void` back and only one was telling the truth.
    -- The offer must now RAISE and leave the first holder in place. v_other joins
    -- the same Click on the reusable invite from case G so that membership, not the
    -- Click gate, is what this case is exercising.
    --
    -- WHY THIS IS ASSERTED HERE AND NOT ONLY ON assign_licence: leaving
    -- propose_capture unguarded would make the assign_licence guard cosmetic, since
    -- an admin wanting to clobber an occupied seat could simply offer it through
    -- this RPC instead. Break the guard in propose_capture.sql and this assertion
    -- fails on the FIRST line — v_raised stays false — rather than on the seat.
    perform pg_temp.become(v_other);
    perform public.join_click(v_ctok);
    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.propose_capture(v_click, v_other, v_photo);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'L: propose_capture re-pointed a seat another account already held';
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_par, 'L: the refused offer still moved the photographer seat away from its holder';
    -- A21: streaming was dropped at assign; receive continues via photographer
    -- (status may be none — admits is the real gate).
    assert public._stream_entitlement_admits(v_par),
        'L: the refused offer stopped receive that the photographer seat still funds';

    -- Moving the seat deliberately is still possible, through the function whose
    -- job that is. This is the escape hatch the refusal points at, so it is asserted
    -- rather than assumed: if transfer_licence ever gained the same guard there
    -- would be no way to move an occupied seat at all.
    perform public.transfer_licence(v_photo, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_other, 'L: transfer_licence could not move the seat the offer refused to move';
    -- A21: streaming was already dropped, so moving the photographer seat away
    -- ends receive. That is correct — there is no second Organisation seat left.
    assert not public._stream_entitlement_admits(v_par),
        'L: after the photographer seat moved away, receive still admitted with no Organisation seat';

    assert pg_get_functiondef(to_regprocedure('public.propose_capture(uuid, uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'L: propose_capture does not route through the shared release helper';

    -- N. SEAT RETURN via remove_organisation_member (founder decision D1). This is
    --    the case the design document asserted as a fact and the plan used to
    --    decline to implement. A21: one Organisation seat per account — seat them
    --    with streaming (the notice-bearing half), then remove. The seat must come
    --    back and the sponsorship must be released — otherwise the school keeps
    --    paying for somebody it removed while that person keeps receiving.
    perform pg_temp.become(v_admin);
    perform pg_temp.admit_org_member(v_org, v_staff);
    -- Age the signup trial out so admits after removal cannot ride on free_personal.
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_staff;
    perform public.sponsor_stream_seat(v_seat8, v_staff);
    select e.status, e.sponsoring_organisation_id into v_status, v_sporg
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_status = 'active' and v_sporg = v_org,
        'N: precondition — the staffer should be sponsored before removal';

    perform public.remove_organisation_member(v_org, v_staff);

    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg is null, 'N: removal did not return the STREAMING seat to the pool';
    assert not public._stream_entitlement_admits(v_staff),
        'N: removal left the removed staffer still able to receive';

    select e.status, e.source, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_source, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_source is distinct from 'school_sponsored',
        'N: removal freed the seat but left the sponsorship riding on it';
    assert v_sporg is null, 'N: removal left the sponsoring organisation set';
    assert v_status = 'none',
        'N: removal did not restore the pre-sponsorship state, got ' || v_status;
    assert v_prestat is null, 'N: removal did not clear the pre-sponsorship snapshot';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_staff and d.state = 'pending';
    assert v_n = 1, 'N: removal owed ' || v_n || ' notices, expected exactly one';

    assert public._flow_pool_for_publisher(v_staff) is null,
        'N: a removed staffer''s overflow would still be funded by the school''s Flow pack';

    -- O. AN ACTIVE ORGANISATION MEMBERSHIP IS A PRECONDITION FOR A SEAT (founder
    --    decision D8). Case N freed both of the staffer's seats. D8 is what turns
    --    that one-shot sweep into an invariant the schema holds: until an
    --    administrator admits them again BY NAME, the removed account cannot be
    --    sponsored and cannot be handed an organisation seat at all. Without this
    --    guard the very next call could put the same seat straight back onto the
    --    same removed person, with no error, and the school would be paying for
    --    somebody it had removed again by the end of the afternoon.
    --
    --    A29 DID NOT WEAKEN THIS. Removal now DELETES the membership row rather than
    --    flagging it 'removed', and D8's guard reads `state = 'active'` on a row that
    --    must EXIST -- so a deleted row fails it exactly as a flagged one did. The
    --    assertion below is the same assertion; only the state on the other side of
    --    it changed.
    select count(*) into v_n from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_n = 0, 'O: precondition -- case N''s removal should have DELETED the membership row (A29)';

    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat8, v_staff);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'O: a removed member was re-sponsored without being admitted again';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg is null, 'O: the refused sponsorship still assigned the seat';
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_staff;
    assert v_source is distinct from 'school_sponsored',
        'O: the refused sponsorship still wrote the entitlement';

    v_raised := false;
    begin
        perform public.assign_licence(v_photo2, v_staff);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'O: a removed member was handed an organisation photographer seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo2;
    assert v_assg is null, 'O: the refused assignment still moved the photographer seat';

    --    ADMITTING THEM AGAIN is the named admin act, and only then do Organisation
    --    seats become grantable. A29 retired reinstate_organisation_member, so in
    --    production that act is an ordinary invitation
    --    (invite_organisation_members_by_email, then the invitee accepts). This file
    --    admits directly for the same reason it does everywhere else: the invitation
    --    journey is 0105's subject, and what case O is testing is the SEAT guard, not
    --    the route in. A21: photographer includes streaming — one seat is enough.
    perform pg_temp.admit_org_member(v_org, v_staff);
    perform public.sponsor_stream_seat(v_seat8, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg = v_staff, 'O: a re-admitted member could not be re-seated';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'O: re-sponsoring a re-admitted member did not light the entitlement, got ' || v_status;
    -- Photographer assign supersedes the streaming seat (A21).
    perform public.assign_licence(v_photo2, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo2;
    assert v_assg = v_staff, 'O: a re-admitted member could not be handed a photographer seat';

    --    AND THE PERSONAL ARM OF assign_licence IS UNTOUCHED. A personally-owned
    --    seat has organisation_id null, so the membership guard cannot fire and the
    --    behaviour is exactly what it is today. create_account mints one
    --    free_personal seat per account, which is the seat used here.
    --
    --    THE SEAT IS FREED FIRST, AND THAT IS NOT PADDING. create_account mints the
    --    signup seat ALREADY ASSIGNED to its owner, so since the 2026-08-06
    --    occupied-slot decision handing it straight to somebody else is refused —
    --    correctly, and by the new guard rather than by D8. Freeing it first is what
    --    keeps this case testing the thing it names: that a PERSONAL seat's
    --    assignment is not subject to the ORGANISATION membership guard. revoke is
    --    the owner's own call and needs no organisation at all.
    select l.id into v_pers from public.licence l
      where l.owner_id = v_other and l.organisation_id is null
      order by l.created_at, l.id limit 1;
    assert v_pers is not null, 'O: precondition — v_other has no personal seat to assign';
    perform pg_temp.become(v_other);
    perform public.revoke_licence(v_pers);
    select l.assignee_id into v_assg from public.licence l where l.id = v_pers;
    assert v_assg is null, 'O: precondition — the personal seat was not freed';
    perform public.assign_licence(v_pers, v_par);
    select l.assignee_id into v_assg from public.licence l where l.id = v_pers;
    assert v_assg = v_par,
        'O: the membership guard broke the personal (non-organisation) arm of assign_licence';
    perform pg_temp.become(v_admin);

    -- Q. A SUSPENDED ORGANISATION IS REFUSED BY EVERY GATED FUNCTION (founder
    --    decision D7). Case E of 0104 asserts the predicate itself. This is the
    --    other half of the claim the deferral rests on — that ONE line in
    --    is_organisation_admin removes the whole write surface, so slice 1 needs no
    --    suspend_organisation RPC and no sweep — and it can only be asserted here,
    --    where every gated function exists. There is no RPC that suspends an
    --    organisation, so the column is stamped directly; that is the same device
    --    case E uses, and it writes exactly the column the predicate reads.
    --
    --    The token is minted BEFORE the suspension on purpose. The accept path does
    --    not go through is_organisation_admin — an invitee is not an admin — so it
    --    carries its OWN state guard, and a live token in an outsider's hands is the
    --    one way new membership could still reach a suspended school. v_out is a
    --    member of nothing, so nothing but that guard can refuse them.
    select i.invitation_id into v_tok
      from public.invite_organisation_members_by_email(
          v_org, array['sp-outsider@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_tok is not null, 'Q: precondition — addressed invitation for v_out was not minted';

    update public.organisation set state = 'suspended' where id = v_org;

    --    Every write refuses. Each call is one that would otherwise SUCCEED: the
    --    seat is unassigned and v_par is an active member, v_photo2 is a
    --    photographer seat held by a re-admitted member and is re-assigned TO THAT
    --    SAME MEMBER, v_seat8 is genuinely sponsored, and the reconcile asks for
    --    exactly the counts it already has. So the only thing refusing any of them
    --    is the organisation's state.
    --
    --    THE ASSIGN PROBE TARGETS v_staff, NOT v_par, AND THAT IS DELIBERATE — the
    --    same care that gives case Q its own never-assigned v_seat9. Since the
    --    2026-08-06 occupied-slot decision, assigning v_photo2 to a DIFFERENT
    --    account raises on its own, so a probe written that way would go green with
    --    D7 deleted and this case would silently stop testing anything. Assigning it
    --    to the member who already holds it is an idempotent no-op that succeeds on
    --    an active organisation, so a refusal here can only be the suspension.
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat9, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still sponsored a parent';

    v_raised := false;
    begin
        perform public.assign_licence(v_photo2, v_staff);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still handed out a seat';

    v_raised := false;
    begin
        perform public.withdraw_stream_sponsorship(v_seat8);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still withdrew a sponsorship';

    v_raised := false;
    begin
        perform public.invite_organisation_members_by_email(
            v_org, array['sp-outsider@test.local'], 'member'::public.organisation_role,
            now() + interval '1 day');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still invited by address';

    v_raised := false;
    begin
        perform public.sync_organisation_subscription(
            v_org, 'web-sponsor-001', 4, 12, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still reconciled its subscription';

    --    And no new member can walk in on a token minted while it was still active.
    perform pg_temp.become(v_out);
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_tok);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a token minted before suspension still admitted a new member';
    assert not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org and m.account_id = v_out),
        'Q: the refused accept still wrote a membership row';

    --    The admin READS go quiet rather than raising — they are gated inside their
    --    own queries, which is what design section 4.5 claims for all four.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_seats(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its seat inventory, got ' || v_n;
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its roster, got ' || v_n;
    -- A22: list_organisation_invitations is retired and raises for every caller.
    v_raised := false;
    begin
        perform 1 from public.list_organisation_invitations(v_org);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: list_organisation_invitations should raise (cohort list retired)';
    --    The two reads that replaced the Flow gauge in the 2026-08-09 wave carry
    --    the same posture, and they are the console's WHOLE read surface now, so a
    --    suspended organisation going quiet depends entirely on them.
    select count(*) into v_n from public.get_organisation_dashboard(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its dashboard, got ' || v_n;
    select count(*) into v_n from public.list_organisation_member_rows(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its members table, got ' || v_n;

    --    Restore, and check the surface came back with it — nothing above was a
    --    one-way door, and the later cases need an active organisation.
    update public.organisation set state = 'active' where id = v_org;
    assert public.is_organisation_admin(v_org),
        'Q: reactivating the organisation did not restore its admin';
    select count(*) into v_n from public.list_organisation_seats(v_org);
    assert v_n = 16, 'Q: reactivating did not restore the seat inventory, got ' || v_n;

    -- M. The outbox is deny-all and its enqueue helper is granted to nobody.
    assert not has_table_privilege('authenticated', 'public.account_notice_delivery', 'SELECT'),
        'M: authenticated can select account_notice_delivery directly';
    assert not has_function_privilege('authenticated',
             'public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid)', 'EXECUTE'),
        'M: authenticated can call _enqueue_account_notice';
    assert not has_function_privilege('authenticated',
             'public._release_sponsored_receive(uuid, uuid)', 'EXECUTE'),
        'M: authenticated can call _release_sponsored_receive';

    -- P. STRUCTURAL: the row locks are in the shipped definitions, in the order the
    --    plan's lock hierarchy names — ORGANISATION, then LICENCE, then
    --    STREAM_ENTITLEMENT. A single transaction has one session, so write skew is
    --    not expressible behaviourally here; asserting the shipped text is the
    --    honest alternative and it is red until the locks are written. This is the
    --    same device 0105 case P uses for the governance trio.
    --
    --    Every function below reads a column and then writes it, and each one is a
    --    concrete failure without its lock: two admins sponsoring different parents
    --    from the same free seat both clearing the "already assigned" guard, and
    --    two concurrent withdrawals each seeing the other's seat and both
    --    re-pointing, leaving an active school_sponsored entitlement funded by
    --    nothing.
    --
    --    EACH PATTERN IS DERIVED FROM THE PLAN'S LOCK-HIERARCHY TABLE: one
    --    'for update' for every level the function takes IN ITS OWN BODY, and the
    --    message names those levels. A single-'for update' pattern on a two-lock
    --    function is not a weaker check, it is a WRONG one — it passes with either
    --    lock deleted. That is precisely how sponsor_stream_seat, the only
    --    cross-account entitlement write in the slice, came to hold two locks under
    --    an assertion that required one.
    assert pg_get_functiondef(to_regprocedure('public._release_sponsored_receive(uuid, uuid)'))
             like '%for update%',
        'P: _release_sponsored_receive does not lock the STREAM_ENTITLEMENT row before its survivor probe';
    --    sponsor_stream_seat takes the first TWO levels in its own body: the
    --    ORGANISATION row (D8 reads organisation_membership and then writes a seat
    --    and an entitlement, and the removal sweep that changes that answer
    --    serialises on the organisation) and the LICENCE row (the "already assigned
    --    to another account" refusal, and since 0117 the held-seat refusal too).
    --
    --    IT USED TO TAKE THREE, AND THE THIRD DID NOT DISAPPEAR — IT MOVED. 0117's
    --    reservable seat gave the entitlement half a SECOND caller: a reserved
    --    streaming seat binds inside accept_organisation_invitation, whose caller is
    --    the INVITEE and therefore cannot pass sponsor_stream_seat's admin gate. The
    --    precedence rule, the snapshot and the STREAM_ENTITLEMENT lock moved verbatim
    --    into _light_sponsored_receive rather than being written a second time, which
    --    is the one duplication this codebase refuses — it is the single place a
    --    self-funding subscriber can be silently displaced. So the level is asserted
    --    on the function that now takes it, immediately below. Loosening this pattern
    --    to two without adding that assertion would be exactly the WRONG check this
    --    block's own header warns about: it would pass with the entitlement lock
    --    deleted outright.
    assert pg_get_functiondef(to_regprocedure('public.sponsor_stream_seat(uuid, uuid)'))
             like '%for update%for update%',
        'P: sponsor_stream_seat does not lock ORGANISATION and then LICENCE';
    assert pg_get_functiondef(to_regprocedure('public._light_sponsored_receive(uuid, uuid, uuid)'))
             like '%for update%',
        'P: _light_sponsored_receive does not lock the STREAM_ENTITLEMENT row before the precedence read';
    --    accept_organisation_invitation takes the INVITATION row (so single-use is a
    --    real claim rather than a check and a hope) and, since 0117, the LICENCE row
    --    of the seat being bound. Chain: ORGANISATION -> INVITATION -> LICENCE ->
    --    STREAM_ENTITLEMENT, extended without inverting.
    assert pg_get_functiondef(to_regprocedure('public.accept_organisation_invitation(text)'))
             like '%for update%for update%',
        'P: accept_organisation_invitation does not lock INVITATION and then the LICENCE row it binds';
    assert pg_get_functiondef(to_regprocedure('public.withdraw_stream_sponsorship(uuid)'))
             like '%for update%',
        'P: withdraw_stream_sponsorship reads licence.assignee_id without locking the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.revoke_licence(uuid)'))
             like '%for update%',
        'P: revoke_licence reads licence.assignee_id without locking the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.transfer_licence(uuid, uuid)'))
             like '%for update%',
        'P: transfer_licence reads licence.assignee_id without locking the LICENCE row';
    --    assign_licence takes two: the ORGANISATION row for its D8 membership guard
    --    — the organisation arm only, which is why the doubled pattern and not the
    --    triple — and then the LICENCE row. Its entitlement lock is the helper's.
    assert pg_get_functiondef(to_regprocedure('public.assign_licence(uuid, uuid)'))
             like '%for update%for update%',
        'P: assign_licence does not lock ORGANISATION for its D8 guard and then the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.propose_capture(uuid, uuid, uuid)'))
             like '%for update%',
        'P: propose_capture reads the offered licence without locking the LICENCE row';
    --    remove_organisation_member needs BOTH — the ORGANISATION row for the
    --    last-admin count it inherited from Task 2, and then the LICENCE rows its D1
    --    sweep is about to unassign. The doubled pattern is what distinguishes
    --    "still has the Task 2 lock" from "has the sweep lock too".
    assert pg_get_functiondef(to_regprocedure('public.remove_organisation_member(uuid, uuid)'))
             like '%for update%for update%',
        'P: remove_organisation_member does not lock the ORGANISATION row and then the LICENCE rows its sweep unassigns';

    raise notice '0108 organisation sponsored receive: all assertions passed';
end $$;

rollback;
