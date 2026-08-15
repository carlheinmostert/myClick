-- 0127_invitation_carries_its_licence.test.sql
--
-- A28 — AN INVITATION CARRIES THE LICENCE IT PROMISES.
--
-- The defect: invite_organisation_members_by_email took no product, so it minted,
-- queued the email and kicked the drain in one transaction, while the only thing that
-- could reserve a seat — set_organisation_invitation_licence — was reachable ONLY from
-- the Members row afterwards. The mail was licence-less BY CONSTRUCTION, every time.
--
-- Contract under test:
--   A. MINT AND RESERVE ARE ONE TRANSACTION. A seat is held for the invitation and
--      the email is queued, and the seat is out of the pool immediately.
--   B. SHORTFALL IS MINT-AND-WAIT, NEVER A FAILED BATCH. More addresses than seats:
--      everybody is minted, the ones with a seat are queued, and the rest sit at
--      email_state = 'awaiting_seat' carrying the product they were promised.
--   C. THE DRAIN SKIPS A HELD ROW, with no special case of its own — it claims only
--      'pending' — and the claim now returns the product for the ones it does take.
--   D. A HELD ROW GOES THE MOMENT A SEAT IS RESERVED FOR IT.
--   E. None ON A HELD ROW IS THE ESCAPE HATCH: the promise is withdrawn and the
--      invitation is sent naming no licence, rather than waiting forever.
--   F. RE-SEND REFUSES A ROW THAT WAS NEVER SENT.
--   G. THE GRANTS SURVIVED THE DROP-AND-RECREATE. 0018's grant loss left create_account
--      ANON-EXECUTABLE FOR FOURTEEN MIGRATIONS, and both functions here had to be
--      dropped. Asserted from pg_proc rather than trusted.
--   H. A NULL PRODUCT IS THE PRE-A28 MINT, unchanged: no reservation, email queued.
--   I. AN ADDRESS THAT CANNOT TAKE A SEAT IS HELD, NOT RAISED, and does not take the
--      rest of the batch down with it.
--   J. THE PAIRING IS UNREPRESENTABLE: a row cannot carry a promised product outside
--      the hold, and cannot sit in the hold without one.
--   K. HELD ROWS SORT FIRST on the Members table, because nobody has been told
--      anything about them at all.
--
-- NOTE ON THE RIG: supabase-sql-tests.yml stubs the invitation-email drain dispatcher
-- (its deviation D) because CI holds no Vault secret, so every mint and every release
-- below reaches a stub that returns 0. That is why this file asserts email STATE on
-- the row and never asserts that anything was dispatched.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_payer   uuid := gen_random_uuid();   -- already holds a paid photographer licence (I)
    v_org     uuid;
    v_inv_a   uuid;
    v_inv_b1  uuid;
    v_inv_b2  uuid;
    v_inv_e   uuid;
    v_inv_h   uuid;
    v_inv_i   uuid;
    v_sub     uuid := gen_random_uuid();
    v_seat    uuid;
    v_prod    public.licence_product;
    v_await   public.licence_product;
    v_state   text;
    v_status  text;
    v_outcome text;
    v_detail  text;
    v_n       int;
    v_owned   int;
    v_asgn    int;
    v_heldc   int;
    v_first   text;
    v_msg     text;
    v_raised  boolean;
    v_claim_prod public.licence_product;
    v_oid     oid;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'a28-admin@test.local', now()),
        (v_payer, 'a28-payer@test.local', now());
    perform pg_temp.become(v_admin); perform public.create_account('a28-admin@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('a28-payer@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Ravenswood School', 'billing@a28.test');

    -- TWO photographer seats for the whole file. Scarcity is the point of case B: a
    -- pool with slack in it would let a broken shortfall path pass unnoticed.
    perform public.sync_organisation_subscription(v_org, 'a28-001', 2, 0, 'org', null);

    -- ==================================================================
    -- A. MINT AND RESERVE ARE ONE TRANSACTION.
    -- ==================================================================
    select i.invitation_id, i.outcome, i.detail into v_inv_a, v_outcome, v_detail
      from public.invite_organisation_members_by_email(
               v_org, array['a28-a@test.local'], 'member',
               now() + interval '14 days', 'photographer') i;
    assert v_outcome = 'invited',
        'A: outcome should be invited, got ' || coalesce(v_outcome, '<null>');
    assert v_detail like '%photographer seat is held%',
        'A: the detail does not tell the admin a seat was held, got ' || coalesce(v_detail, '<null>');

    -- The seat is held against THIS invitation, and the email is queued behind it.
    select l.id into v_seat from public.licence l where l.held_for_invitation_id = v_inv_a;
    assert v_seat is not null, 'A: no seat was reserved by the mint';

    select i.email_state, i.awaiting_licence_product into v_state, v_await
      from public.organisation_invitation i where i.id = v_inv_a;
    assert v_state = 'pending',
        'A: a seated invitation should queue its email, got ' || coalesce(v_state, '<null>');
    assert v_await is null, 'A: a seated invitation should promise nothing outstanding';

    -- Out of the pool IMMEDIATELY, on every surface that counts seats.
    select r.member_status, r.licence_product into v_status, v_prod
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv_a;
    assert v_status = 'awaiting_email_verification',
        'A: standing should be awaiting_email_verification, got ' || coalesce(v_status, '<null>');
    assert v_prod = 'photographer',
        'A: the invited row does not name the seat held for them, got ' || coalesce(v_prod::text, '<null>');

    select d.photographer_seats_owned, d.photographer_seats_assigned, d.photographer_seats_held
      into v_owned, v_asgn, v_heldc from public.get_organisation_dashboard(v_org) d;
    assert v_owned = 2 and v_asgn = 0 and v_heldc = 1,
        'A: dashboard should read owned 2 / assigned 0 / held 1, got ' ||
        v_owned || ' / ' || v_asgn || ' / ' || v_heldc;

    -- ==================================================================
    -- B. SHORTFALL IS MINT-AND-WAIT. One seat left, THREE addresses pasted. The whole
    --    batch must land: one seated, two minted and deliberately unsent.
    -- ==================================================================
    select count(*) into v_n
      from public.invite_organisation_members_by_email(
               v_org,
               array['a28-b1@test.local', 'a28-b2@test.local', 'a28-b3@test.local'],
               'member', now() + interval '14 days', 'photographer') i;
    assert v_n = 3, 'B: a shortfall must not shorten the batch, got ' || v_n || ' rows';

    select count(*) into v_n
      from public.organisation_invitation i
     where i.organisation_id = v_org
       and i.addressee_email in ('a28-b1@test.local', 'a28-b2@test.local', 'a28-b3@test.local');
    assert v_n = 3, 'B: a shortfall must still mint every invitation, got ' || v_n;

    -- Exactly one of the three got the remaining seat; the other two are holding.
    select count(*) into v_n
      from public.organisation_invitation i
      join public.licence l on l.held_for_invitation_id = i.id
     where i.organisation_id = v_org
       and i.addressee_email in ('a28-b1@test.local', 'a28-b2@test.local', 'a28-b3@test.local');
    assert v_n = 1, 'B: the pool handed out ' || v_n || ' seats when exactly 1 was spare';

    select count(*) into v_n
      from public.organisation_invitation i
     where i.organisation_id = v_org
       and i.email_state = 'awaiting_seat'
       and i.awaiting_licence_product = 'photographer';
    assert v_n = 2,
        'B: two invitations should be held for want of a seat, got ' || v_n;

    -- NEVER A MAIL PROMISING A LICENCE THAT WAS NOT RESERVED: no held row is queued.
    select count(*) into v_n
      from public.organisation_invitation i
     where i.organisation_id = v_org
       and i.email_state = 'awaiting_seat'
       and i.email_available_at is not null;
    assert v_n = 0, 'B: a held invitation is queued for sending';

    -- The Members table names the product it is waiting for, so the admin knows what
    -- to give them.
    select i.id into v_inv_b1
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.email_state = 'awaiting_seat'
     order by i.addressee_email limit 1;
    select i.id into v_inv_b2
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.email_state = 'awaiting_seat'
     order by i.addressee_email desc limit 1;
    assert v_inv_b1 is distinct from v_inv_b2, 'B: precondition — two distinct held rows';

    select r.member_status, r.licence_product into v_status, v_prod
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv_b1;
    assert v_status = 'awaiting_photographer_seat',
        'B: a held row should stand as awaiting_photographer_seat, got ' || coalesce(v_status, '<null>');
    assert v_prod is null, 'B: a held row must not name a seat nobody is holding';

    -- ==================================================================
    -- C. THE DRAIN SKIPS A HELD ROW, and sees the product on the ones it takes.
    --
    --    ONE CLAIM, READ TWICE. The claim is a WRITE — it moves what it takes to
    --    'sending' — so calling it once per assertion would leave the second call
    --    with nothing to find and report a null that looks exactly like the defect
    --    this case exists to catch. Caught that way while writing this file.
    -- ==================================================================
    create temp table a28_claim on commit drop as
        select * from public.claim_organisation_invitation_emails(50);

    select count(*) into v_n from a28_claim c
     where c.invitation_id in (v_inv_b1, v_inv_b2);
    assert v_n = 0, 'C: the drain claimed a held invitation; it must claim only pending';

    select count(*) into v_n from a28_claim c where c.invitation_id = v_inv_a;
    assert v_n = 1, 'C: the drain did not claim the seated invitation at all';

    select c.held_product, c.undeliverable_reason into v_claim_prod, v_detail
      from a28_claim c where c.invitation_id = v_inv_a;
    assert v_claim_prod = 'photographer',
        'C: the mailer cannot see the licence it is meant to name, got ' || coalesce(v_claim_prod::text, '<null>');
    assert v_detail is null, 'C: a seated, live invitation was marked undeliverable';

    -- ==================================================================
    -- D. A HELD ROW GOES THE MOMENT A SEAT IS RESERVED FOR IT. Free the seat case A
    --    took, then give it to one of the two waiting rows.
    -- ==================================================================
    perform public.set_organisation_invitation_licence(v_org, v_inv_a, null);
    perform public.set_organisation_invitation_licence(v_org, v_inv_b1, 'photographer');

    select i.email_state, i.awaiting_licence_product, i.email_last_error
      into v_state, v_await, v_detail
      from public.organisation_invitation i where i.id = v_inv_b1;
    assert v_state = 'pending',
        'D: reserving a seat did not release the held email, got ' || coalesce(v_state, '<null>');
    assert v_await is null, 'D: the promise was not cleared when it was kept';
    assert v_detail is null, 'D: the stale hold reason is still standing on a released row';

    select r.member_status into v_status
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv_b1;
    assert v_status = 'awaiting_email_verification',
        'D: a released row should stand as awaiting_email_verification, got ' || coalesce(v_status, '<null>');

    -- And it is claimable now, which is the whole point of releasing it.
    select count(*) into v_n
      from public.claim_organisation_invitation_emails(50) c where c.invitation_id = v_inv_b1;
    assert v_n = 1, 'D: a released invitation is still invisible to the drain';

    -- ==================================================================
    -- E. None ON A HELD ROW SENDS IT WITH NO LICENCE, rather than leaving a dead row
    --    waiting for a seat nobody intends to give it.
    -- ==================================================================
    v_inv_e := v_inv_b2;
    perform public.set_organisation_invitation_licence(v_org, v_inv_e, null);

    select i.email_state, i.awaiting_licence_product into v_state, v_await
      from public.organisation_invitation i where i.id = v_inv_e;
    assert v_state = 'pending',
        'E: withdrawing the promise did not send the invitation, got ' || coalesce(v_state, '<null>');
    assert v_await is null, 'E: the withdrawn promise is still on the row';

    select c.held_product into v_claim_prod
      from public.claim_organisation_invitation_emails(50) c where c.invitation_id = v_inv_e;
    assert v_claim_prod is null,
        'E: the mailer would name a licence nobody is holding, got ' || coalesce(v_claim_prod::text, '<null>');

    -- ==================================================================
    -- F. RE-SEND REFUSES A ROW THAT WAS NEVER SENT. Mint a fresh hold to try it on:
    --    every seat is now spoken for, so a streaming invitation has nothing to take.
    -- ==================================================================
    select i.invitation_id into v_inv_h
      from public.invite_organisation_members_by_email(
               v_org, array['a28-f@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.email_state into v_state
      from public.organisation_invitation i where i.id = v_inv_h;
    assert v_state = 'awaiting_seat',
        'F: precondition — an unseatable streaming invitation should be held, got ' || coalesce(v_state, '<null>');

    v_raised := false;
    begin
        perform public.resend_organisation_invitation_email(v_org, v_inv_h);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'F: re-send accepted a row that has never been emailed';
    assert v_msg like '%waiting for a streaming seat%',
        'F: the refusal does not name what it is waiting for, got ' || coalesce(v_msg, '<null>');
    select i.email_state into v_state
      from public.organisation_invitation i where i.id = v_inv_h;
    assert v_state = 'awaiting_seat', 'F: the refused re-send moved the row anyway';

    -- ==================================================================
    -- G. THE GRANTS SURVIVED THE DROP-AND-RECREATE.
    --
    --    This is the assertion 0018 needed and did not have. A DROP discards the ACL
    --    and the CREATE restores Postgres' default of EXECUTE TO PUBLIC; that is how
    --    create_account stayed anon-executable for fourteen migrations. Both functions
    --    below had to be dropped for A28, so both are checked against pg_proc rather
    --    than assumed from the file that was supposed to re-grant them.
    -- ==================================================================
    select p.oid into v_oid from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'invite_organisation_members_by_email';
    assert v_oid is not null, 'G: invite_organisation_members_by_email is missing entirely';

    select count(*) into v_n from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'invite_organisation_members_by_email';
    assert v_n = 1,
        'G: the old four-argument invite function is still there beside the new one, so every '
        || 'existing call is now ambiguous. Found ' || v_n || ' overloads.';

    -- A NULL proacl is the failure mode itself: it means "no explicit grants", which
    -- Postgres reads as EXECUTE TO PUBLIC.
    assert (select p.proacl is not null from pg_proc p where p.oid = v_oid),
        'G: invite_organisation_members_by_email has NO acl at all, which is EXECUTE TO PUBLIC';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = v_oid and a.grantee = 0),
        'G: invite_organisation_members_by_email is executable by PUBLIC';
    assert not has_function_privilege('anon', v_oid, 'execute'),
        'G: invite_organisation_members_by_email is executable by anon';
    assert has_function_privilege('authenticated', v_oid, 'execute'),
        'G: invite_organisation_members_by_email lost its grant to authenticated, so the console cannot invite anybody';

    select p.oid into v_oid from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'claim_organisation_invitation_emails';
    assert v_oid is not null, 'G: claim_organisation_invitation_emails is missing entirely';
    assert (select p.proacl is not null from pg_proc p where p.oid = v_oid),
        'G: claim_organisation_invitation_emails has NO acl at all, which is EXECUTE TO PUBLIC';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = v_oid and a.grantee = 0),
        'G: claim_organisation_invitation_emails is executable by PUBLIC - it hands out recipient addresses';
    assert not has_function_privilege('anon', v_oid, 'execute'),
        'G: claim_organisation_invitation_emails is executable by anon';
    assert not has_function_privilege('authenticated', v_oid, 'execute'),
        'G: claim_organisation_invitation_emails is executable by authenticated; it is service-role only';
    assert has_function_privilege('service_role', v_oid, 'execute'),
        'G: claim_organisation_invitation_emails lost its grant to service_role, so no invitation email can ever be sent';

    -- ==================================================================
    -- H. A NULL PRODUCT IS THE PRE-A28 MINT, UNCHANGED. This is the shape every test
    --    written before A28 uses, and the members table's None spelled at mint time.
    -- ==================================================================
    select i.invitation_id, i.outcome into v_inv_h, v_outcome
      from public.invite_organisation_members_by_email(v_org, array['a28-h@test.local']) i;
    assert v_outcome = 'invited',
        'H: a mint with no licence should be a plain invite, got ' || coalesce(v_outcome, '<null>');
    select i.email_state, i.awaiting_licence_product into v_state, v_await
      from public.organisation_invitation i where i.id = v_inv_h;
    assert v_state = 'pending', 'H: a licence-less mint should queue its email';
    assert v_await is null, 'H: a licence-less mint promised something';
    assert not exists (select 1 from public.licence l where l.held_for_invitation_id = v_inv_h),
        'H: a licence-less mint reserved a seat anyway';

    -- ==================================================================
    -- I. AN ADDRESS THAT CANNOT TAKE A SEAT IS HELD, NOT RAISED, and the rest of the
    --    batch is unaffected. Buy a seat back first so the pool is not the reason.
    -- ==================================================================
    perform public.sync_organisation_subscription(v_org, 'a28-001', 4, 0, 'org', null);
    -- A licence this person pays for THEMSELVES: owner_id is the account, there is no
    -- organisation behind it (licence_exactly_one_owner insists on exactly one of the
    -- two) and a paid licence must name the subscription that funds it. Nothing this
    -- Organisation can do changes it, which is precisely why a seat cannot usefully be
    -- held for them.
    insert into public.subscription (id, owner_id, provider, external_ref, paid_seat_count, tier)
    values (v_sub, v_payer, 'apple_iap', 'a28-payer-ext', 1, 'pro');
    insert into public.licence (kind, owner_id, assignee_id, subscription_id, product)
    values ('paid', v_payer, v_payer, v_sub, 'photographer');

    select i.outcome, i.detail into v_outcome, v_detail
      from public.invite_organisation_members_by_email(
               v_org, array['a28-payer@test.local', 'a28-i2@test.local'], 'member',
               now() + interval '14 days', 'photographer') i
     where i.address = 'a28-payer@test.local';
    assert v_outcome = 'invited_awaiting_seat',
        'I: an address that cannot hold a seat should be held, got ' || coalesce(v_outcome, '<null>');
    assert v_detail like '%already holds a photographer licence%',
        'I: the row does not say what is in the way, got ' || coalesce(v_detail, '<null>');

    select i.email_state into v_state
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'a28-i2@test.local';
    assert v_state = 'pending',
        'I: one unseatable address held up the rest of the batch, got ' || coalesce(v_state, '<null>');

    select i.id into v_inv_i
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'a28-payer@test.local';

    -- ==================================================================
    -- J. THE PAIRING IS UNREPRESENTABLE. Both halves, because either one alone is a
    --    row that lies: a promise outside the hold sends a mail naming a licence
    --    nobody reserved, and a hold with no promise waits for nothing.
    -- ==================================================================
    v_raised := false;
    begin
        update public.organisation_invitation
           set email_state = 'pending'
         where id = v_inv_i;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'J: a row can carry a promised licence with its email already queued';

    v_raised := false;
    begin
        update public.organisation_invitation
           set awaiting_licence_product = null
         where id = v_inv_i;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'J: a row can sit in the hold with nothing to wait for';

    -- ==================================================================
    -- K. HELD ROWS SORT FIRST. They are the only rows on this table where nobody has
    --    been told anything at all, and only the administrator can move them.
    -- ==================================================================
    select r.member_status into v_first
      from public.list_organisation_member_rows(v_org) r limit 1;
    assert v_first in ('awaiting_photographer_seat', 'awaiting_streaming_seat', 'awaiting_seat'),
        'K: a row nobody has been emailed about is not at the top of the Members table, got '
        || coalesce(v_first, '<null>');
end;
$$;

rollback;
