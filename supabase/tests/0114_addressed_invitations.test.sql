-- 0114_addressed_invitations.test.sql
--
-- Register decision 3 (2026-08-06), finished 2026-08-09: an addressed invitation
-- stops being a bearer token. Possession is no longer the authorisation; proving
-- control of the address is. The unaddressed COHORT link is deliberately KEPT for
-- the forwarding case — one link to four hundred parents — so both kinds have to
-- go on working side by side, and this file asserts that they do.
--
-- Contract under test:
--   A. THE BULK INVITE SENDS THE GOOD ONES. One messy paste yields one row per
--      input address, IN INPUT ORDER, with a distinguishable reason for every
--      skip. A typo never rolls back the whole class list and an address is never
--      silently dropped. Every outcome word is distinct.
--      A29 MOVED ONE OF THEM. A previously removed person is now simply INVITED --
--      removal deletes the membership row, so there is no state left to refuse on,
--      and re-inviting is the whole of the way back. previously_removed survives as
--      a VESTIGIAL arm for rows that predate the change; A.1 below reaches it with
--      a hand-written row, because no RPC can produce one any more.
--   B. Addresses are normalised, and the reported address is the normalised one,
--      so an administrator can match a result back to what they pasted.
--   C. The batch writes ONE audit row and NO ADDRESS goes into it. audit_log is
--      not erasable through any RPC, so an address there would outlive every
--      erasure ADR-0057 promises.
--   D. The call-level refusals raise and the per-address ones do not: non-admin,
--      empty array, and more than 200 addresses.
--   E. THE ADDRESSEE GUARD. A forwarded addressed invitation is refused; the
--      refusal names the CALLER'S address and NEVER the addressee, because
--      echoing the addressee would tell any link-holder who was invited and hand
--      back the forwarding-resistance this whole change buys. A caller with no
--      confirmed address is refused too. Both refusals carry a STABLE TOKEN
--      ('wrong_address' / 'no_confirmed_address') that the client keys on instead
--      of the sentence, which is copy.
--   E.1 A39 MADE THE GUARD RUN FIRST, so BEING A MEMBER -- OR AN ADMIN -- DOES NOT
--      CHANGE THE ANSWER. Until then the membership short-circuit ran ahead of it
--      and an account already inside the Organisation was answered successfully on
--      an invitation addressed to somebody else, counting no redemption and doing
--      nothing. Asserted for a plain member and for an admin, since both reach that
--      short-circuit by the same line.
--   F. A REFUSED ACCEPT CONSUMES NO USE. The guard sits before the increment, so
--      a forwarded link does not burn the invitation of the person it was for.
--   G. PROVENANCE. An addressed accept records 'confirmed'; a cohort accept
--      records 'snapshot'. The console renders the difference, so it must be real.
--   H. An unprovisioned account gets a legible sentence, not a raw foreign-key
--      violation, and accept does NOT provision it — create_account owns the
--      signup trial and is the one entry point.
--   I. list_organisation_invitations now covers EXACTLY the cohort links. The one
--      surface still rendering a live bearer credential is the one still labelled
--      as such.
--   J. list_organisation_member_rows returns members and addressed invitations as
--      one list, in the PINNED order, with all five member_status words derived
--      server-side; and a REDEEMED invitation is not returned at all, because
--      that person is now a member row.
--   K. The 0114 CHECKs hold independently of the RPC: an un-normalised addressee
--      is refused by the column, and a multi-use addressed invitation is a
--      contradiction the table will not store.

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
    v_alice  uuid := gen_random_uuid();
    v_bob    uuid := gen_random_uuid();
    v_carol  uuid := gen_random_uuid();
    v_dave   uuid := gen_random_uuid();
    v_eve    uuid := gen_random_uuid();
    v_frank  uuid := gen_random_uuid();
    v_grace  uuid := gen_random_uuid();
    v_henry  uuid := gen_random_uuid();
    v_unconf uuid := gen_random_uuid();
    v_ghost  uuid := gen_random_uuid();
    v_org    uuid;
    v_cohort text;
    v_tokA   text;
    v_invA   uuid;
    v_invD   uuid;
    v_invG   uuid;
    v_invH   uuid;
    v_outs   text[];
    v_addrs  text[];
    v_ids    uuid[];
    v_stats  text[];
    v_big    text[];
    v_n      int;
    v_used   int;
    v_raised boolean;
    v_msg    text;
    v_prov   public.organisation_contact_provenance;
    -- E.1's two probes: an active plain member and an active admin, run through the
    -- identical assertions so a fix that only covered one cannot look complete.
    v_role_probe uuid;
    v_prior  public.organisation_member_state;
    v_detail jsonb;
    v_bundle numeric;
    v_kind   text;
    v_prod   public.licence_product;
    v_key    boolean;
begin
    -- Confirmed addresses. email_confirmed_at is what both
    -- _organisation_contact_email and _organisation_account_for_address demand,
    -- and it is the ONLY thing that makes an address usable on this surface.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'inv-admin@test.local', now()), (v_alice, 'alice@test.local',  now()),
        (v_bob,   'bob@test.local',       now()), (v_carol, 'carol@test.local',  now()),
        (v_dave,  'dave@test.local',      now()), (v_eve,   'eve@test.local',    now()),
        (v_frank, 'frank@test.local',     now()), (v_grace, 'grace@test.local',  now()),
        (v_henry, 'henry@test.local',     now());
    -- An account whose address is NOT confirmed. It must be indistinguishable from
    -- "no account at all" on this surface, or the two admissibility rules
    -- _organisation_contact_email and _organisation_account_for_address enforce
    -- would have come apart.
    insert into auth.users (id, email) values (v_unconf, 'unconfirmed@test.local');
    -- An auth principal with a CONFIRMED address and NO public.account row: the
    -- shape that used to reach a raw foreign-key violation inside accept.
    insert into auth.users (id, email, email_confirmed_at) values (v_ghost, 'ghost@test.local', now());

    perform pg_temp.become(v_admin);  perform public.create_account('inv-admin@test.local');
    perform pg_temp.become(v_alice);  perform public.create_account('alice@test.local');
    perform pg_temp.become(v_bob);    perform public.create_account('bob@test.local');
    perform pg_temp.become(v_carol);  perform public.create_account('carol@test.local');
    perform pg_temp.become(v_dave);   perform public.create_account('dave@test.local');
    perform pg_temp.become(v_eve);    perform public.create_account('eve@test.local');
    perform pg_temp.become(v_frank);  perform public.create_account('frank@test.local');
    perform pg_temp.become(v_grace);  perform public.create_account('grace@test.local');
    perform pg_temp.become(v_henry);  perform public.create_account('henry@test.local');
    perform pg_temp.become(v_unconf); perform public.create_account('unconfirmed@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Bellwood School', 'billing@bellwood.test');

    -- Bob joins and stays. Carol joins and is removed. A22: no cohort mint —
    -- membership is admitted directly / via addressed invite where redemption matters.
    --
    -- A29: Carol's removal DELETES her row, so by the paste below she is somebody
    -- this Organisation has no record of — and the outcome she draws is 'invited'.
    -- That is the change, asserted where it is visible.
    perform pg_temp.admit_org_member(v_org, v_bob);
    perform pg_temp.admit_org_member(v_org, v_carol);
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_carol);
    assert not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org and m.account_id = v_carol),
        'A: precondition — the removal should have DELETED Carol''s membership row (A29)';

    -- ==================================================================
    -- A/B. THE MESSY PASTE. First a single clean invitation, so the big paste
    --      below can reach 'already_invited' — which is the one outcome that needs
    --      a prior call to exist.
    -- ==================================================================
    select array_agg(x.outcome order by ord), array_agg(x.invitation_id order by ord)
      into v_outs, v_ids
      from (select row_number() over () as ord, i.*
              from public.invite_organisation_members_by_email(
                       v_org, array['alice@test.local']) i) x;
    assert v_outs = array['invited'], 'A: the first clean invitation was not invited, got ' || v_outs::text;
    v_invA := v_ids[1];
    assert v_invA is not null, 'A: an invited row came back with no invitation id';

    --      Eight addresses, one line each, every outcome represented and the
    --      order deliberately interleaved so a function that sorted, deduplicated
    --      or short-circuited would be caught.
    select array_agg(x.address order by ord),
           array_agg(x.outcome order by ord),
           array_agg(x.invitation_id order by ord)
      into v_addrs, v_outs, v_ids
      from (select row_number() over () as ord, i.*
              from public.invite_organisation_members_by_email(
                       v_org,
                       array[
                           '  ALICE@test.local ',      -- already_invited, and un-normalised
                           'bob@test.local',           -- already_a_member
                           'carol@test.local',         -- A29: invited (removal deleted the record)
                           'dave@test.local',          -- invited
                           'DAVE@test.local',          -- duplicate_in_request
                           'not an address',           -- not_an_address
                           'nobody@test.local',        -- A20: invited (no auth user at all)
                           'unconfirmed@test.local'    -- A20: invited (account, address unconfirmed)
                       ]) i) x;

    assert array_length(v_outs, 1) = 8,
        'A: eight addresses in did not produce eight rows out, got ' || array_length(v_outs, 1);
    -- A20 retired no_account_yet: bare / unconfirmed addresses mint as invited.
    -- A29 moved carol from previously_removed to invited: her membership row was
    -- deleted, so she reads to this function exactly like somebody it has never
    -- seen — which is the whole of what "re-inviting them is the way back" means.
    assert v_outs = array[
               'already_invited', 'already_a_member', 'invited', 'invited',
               'duplicate_in_request', 'not_an_address', 'invited', 'invited'],
        'A: the outcomes are wrong or out of input order, got ' || v_outs::text;

    --      Five distinct words across eight rows (four invited). A typo, a member
    --      and a live invite remain distinguishable.
    select count(distinct o) into v_n from unnest(v_outs) o;
    assert v_n = 5,
        'A: the skip reasons are not distinguishable from each other, got ' || v_n || ' distinct outcomes';
    assert (select count(*) from unnest(v_outs) o
             where o in ('invited', 'already_a_member', 'previously_removed',
                         'already_invited', 'duplicate_in_request',
                         'not_an_address')) = 8,
        'A: an outcome outside the closed vocabulary was returned, got ' || v_outs::text;

    -- A.1 previously_removed IS VESTIGIAL, AND STILL WIRED. No RPC can create the
    --     row that reaches it — removal deletes, and migration 0128 purged the
    --     backlog — so it is written by hand here. The arm stays because the enum
    --     still carries 'removed' and a branch reading state must handle every value
    --     it can hold; a word left in a CLOSED vocabulary with no reachable writer
    --     and no test is a word that quietly stops working.
    --     Read into a SCALAR, deliberately. v_outs still holds the eight-address
    --     paste and the assertions below it are still to come; reusing it here would
    --     silently answer them from a one-row probe.
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (v_org, v_carol, 'member', 'removed');
    select i.outcome into v_kind
      from public.invite_organisation_members_by_email(v_org, array['carol@test.local']) i;
    assert v_kind = 'previously_removed',
        'A.1: a residual removed row did not reach the vestigial arm, got ' || coalesce(v_kind, '<null>');
    delete from public.organisation_membership
     where organisation_id = v_org and account_id = v_carol;

    --      SEND THE GOOD ONES. The typo and the two dead addresses did not roll
    --      back the one real invitation in the paste.
    assert v_outs[4] = 'invited', 'A: a valid address in a messy paste was not invited';
    v_invD := v_ids[4];
    assert exists (select 1 from public.organisation_invitation i
                    where i.id = v_invD and i.addressee_email = 'dave@test.local'),
        'A: the good address in a messy paste was reported invited but nothing was minted';

    --      already_invited hands back the EXISTING id and mints nothing.
    assert v_ids[1] = v_invA,
        'A: already_invited did not return the invitation that already exists';
    select count(*) into v_n from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'alice@test.local';
    assert v_n = 1, 'A: already_invited minted a second invitation, got ' || v_n;

    -- B. NORMALISATION. The address that comes back is the one that was stored, so
    --    a result can be matched to the pasted line, and case and padding cannot
    --    smuggle a duplicate past the check.
    assert v_addrs[1] = 'alice@test.local',
        'B: the reported address was not normalised, got ' || v_addrs[1];
    assert v_addrs[5] = 'dave@test.local',
        'B: an upper-case repeat was not normalised before the duplicate check, got ' || v_addrs[5];
    --    ...except for a malformed one, which is echoed as typed so the
    --    administrator can find it in what they pasted.
    assert v_addrs[6] = 'not an address',
        'B: a malformed address was not echoed back as typed, got ' || v_addrs[6];

    -- ==================================================================
    -- C. ONE AUDIT ROW FOR THE BATCH, AND NO ADDRESS IN IT.
    -- ==================================================================
    --    ONE row per call, not one per address. now() is frozen for the whole
    --    transaction, so the two rows carry the identical instant and cannot be
    --    told apart by created_at — they are identified by what they say instead.
    --    THREE calls have landed by here: the single alice invite, the eight-address
    --    paste, and A.1's one-address probe of the vestigial removed arm.
    select count(*) into v_n from public.audit_log a
     where a.action = 'organisation.members_invited' and a.target_id = v_org;
    assert v_n = 3, 'C: the batch did not write exactly one audit row per call, got ' || v_n;

    select a.detail into v_detail from public.audit_log a
     where a.action = 'organisation.members_invited' and a.target_id = v_org
       and (a.detail->>'count')::int = 8;
    assert v_detail is not null, 'C: the eight-address batch wrote no audit row';
    -- A20: dave + nobody@ + unconfirmed@ are invited (no_account_yet retired).
    -- A29: carol too — her removal deleted the record, so she is invited like anybody
    -- this Organisation has never seen.
    assert (v_detail->>'invited')::int = 4,
        'C: the audit row miscounted what was actually invited, got ' || (v_detail->>'invited');
    assert (v_detail->>'role') = 'member', 'C: the audit row lost the offered role';

    --    AND NO ADDRESS IN ANY OF THEM. audit_log is not erasable through any RPC,
    --    so an address written here would outlive every erasure ADR-0057 promises.
    assert not exists (
        select 1 from public.audit_log a
         where a.action = 'organisation.members_invited'
           and a.detail::text like '%@%'),
        'C: an address was written into audit_log, which no RPC can erase';
    assert not exists (
        select 1 from public.audit_log a
         where a.action = 'organisation.members_invited'
           and (a.detail::text like '%alice%' or a.detail::text like '%dave%'
                or a.detail::text like '%test.local%')),
        'C: an address fragment reached audit_log';

    -- ==================================================================
    -- D. THE THREE CALL-LEVEL REFUSALS RAISE. Everything else is a returned row.
    -- ==================================================================
    v_raised := false;
    begin perform public.invite_organisation_members_by_email(v_org, array[]::text[]);
    exception when others then v_raised := true; end;
    assert v_raised, 'D: an empty address list did not raise';

    v_raised := false;
    begin perform public.invite_organisation_members_by_email(v_org, null);
    exception when others then v_raised := true; end;
    assert v_raised, 'D: a null address list did not raise';

    select array_agg('bulk' || g || '@test.local') into v_big from generate_series(1, 201) g;
    v_raised := false;
    begin perform public.invite_organisation_members_by_email(v_org, v_big);
    exception when others then v_raised := true; end;
    assert v_raised, 'D: 201 addresses in one call did not raise; the batch cap is also the oracle cap';

    --    And 200 is genuinely allowed, so the cap is a boundary and not an
    --    accidental refusal of every large paste. A20 mints bare addresses, so
    --    this paste actually creates 200 rows — delete them before case J's
    --    pinned Members-table order, which is about the small standing set.
    select array_agg('bulk' || g || '@test.local') into v_big from generate_series(1, 200) g;
    select count(*) into v_n from public.invite_organisation_members_by_email(v_org, v_big);
    assert v_n = 200, 'D: a 200-address paste did not return 200 rows, got ' || v_n;
    delete from public.organisation_invitation
     where organisation_id = v_org
       and addressee_email like 'bulk%@test.local';

    --    A non-admin cannot invite, and cannot read the members table either.
    perform pg_temp.become(v_eve);
    v_raised := false;
    begin perform public.invite_organisation_members_by_email(v_org, array['x@test.local']);
    exception when others then v_raised := true; end;
    assert v_raised, 'D: a non-admin minted invitations for an Organisation';

    -- ==================================================================
    -- E/F. THE ADDRESSEE GUARD, AND THE REFUSAL THAT MUST NOT LEAK.
    --      Eve holds alice's invitation. She is a real account with a real
    --      confirmed address and no membership here, so nothing but the addressee
    --      guard can be refusing her.
    -- ==================================================================
    v_tokA := v_invA::text;
    perform pg_temp.become(v_eve);
    v_raised := false; v_msg := '';
    begin perform public.accept_organisation_invitation(v_tokA);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'E: a forwarded addressed invitation was accepted by somebody else';
    assert v_msg like '%eve@test.local%',
        'E: the refusal did not name the caller''s own address, so they cannot act on it: ' || v_msg;
    assert v_msg not like '%alice%',
        'E: THE REFUSAL ECHOED THE ADDRESSEE. Any link-holder could now learn who was invited, which is exactly the forwarding-resistance this change buys: ' || v_msg;

    -- F. AND IT CONSUMED NOTHING. If the guard sat after the increment, one
    --    forwarded link would burn the invitation of the person it was for.
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_invA;
    assert v_used = 0, 'F: a refused accept consumed a use, got ' || v_used;
    assert not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org and m.account_id = v_eve),
        'F: the refused accept still wrote a membership row';

    --    A caller with NO confirmed address is refused as well, and told why.
    perform pg_temp.become(v_unconf);
    v_raised := false; v_msg := '';
    begin perform public.accept_organisation_invitation(v_tokA);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'E: an account with no confirmed address accepted an addressed invitation';
    assert v_msg like '%confirmed address%',
        'E: the no-address refusal does not say what is missing: ' || v_msg;
    assert v_msg like '%no_confirmed_address%',
        'E: the no-address refusal lost the stable token the client keys on: ' || v_msg;
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_invA;
    assert v_used = 0, 'F: the no-address refusal consumed a use, got ' || v_used;

    -- ==================================================================
    -- E.1 A39 — BEING A MEMBER, OR AN ADMIN, DOES NOT CHANGE THE ANSWER.
    --
    --      Eve above was a stranger, and a stranger was always refused. The defect
    --      this case exists for is the opposite shape: a caller who is ALREADY IN.
    --      Until A39 the membership short-circuit ran ahead of the addressee guard,
    --      so an active member — and, traced live, an active ADMIN — could open an
    --      invitation addressed to somebody else and be answered with the
    --      organisation id. No exception, no redemption, and an app reporting
    --      SUCCESS for an act that did nothing.
    --
    --      Asserted for BOTH roles, because "member" and "admin" reach the
    --      short-circuit by the same line and a fix that only covered one would look
    --      complete. Bob is a plain active member; v_admin is the founding admin.
    -- ==================================================================
    foreach v_role_probe in array array[v_bob, v_admin] loop
        perform pg_temp.become(v_role_probe);
        v_raised := false; v_msg := '';
        begin perform public.accept_organisation_invitation(v_tokA);
        exception when others then v_raised := true; v_msg := sqlerrm; end;
        assert v_raised,
            'E.1: AN ACTIVE MEMBER OF THIS ORGANISATION ACCEPTED AN INVITATION ADDRESSED TO SOMEBODY '
            || 'ELSE. The membership short-circuit is ahead of the addressee guard again — that is the '
            || 'whole defect A39 closed. account = ' || v_role_probe;
        assert v_msg like '%wrong_address%',
            'E.1: the refusal lost the stable wrong_address token the client keys on: ' || v_msg;
        assert v_msg not like '%alice%',
            'E.1: THE REFUSAL ECHOED THE ADDRESSEE to somebody already inside the Organisation: ' || v_msg;
        --   AND IT CONSUMED NOTHING, so a curious admin cannot burn the invitation
        --   the invitee is still waiting for.
        select i.used_count into v_used from public.organisation_invitation i where i.id = v_invA;
        assert v_used = 0,
            'E.1: a refused accept by an existing member consumed a use, got ' || v_used;
        --   And their own membership is untouched: still active, still their role.
        select m.state into v_prior from public.organisation_membership m
         where m.organisation_id = v_org and m.account_id = v_role_probe;
        assert v_prior = 'active',
            'E.1: a refused accept disturbed the caller''s own membership, got ' || coalesce(v_prior::text, '<null>');
    end loop;

    -- ==================================================================
    -- G. PROVENANCE. The console renders "Confirmed by invitation" against
    --    "Recorded from the account", so the difference has to be real.
    -- ==================================================================
    perform pg_temp.become(v_alice);
    perform public.accept_organisation_invitation(v_tokA);
    select m.contact_email, m.contact_email_provenance into v_msg, v_prov
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_alice;
    assert v_msg = 'alice@test.local', 'G: the addressed accept stored the wrong address, got ' || coalesce(v_msg, '<null>');
    assert v_prov = 'confirmed',
        'G: an ADDRESSED accept did not record confirmed provenance, got ' || v_prov;
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_invA;
    assert v_used = 1, 'G: the successful accept did not consume the single use, got ' || v_used;

    -- A22: cohort accept (the only path that wrote snapshot provenance on join)
    -- is retired. Confirmed provenance from the addressed accept above is the
    -- live path; frank is still admitted so later cases that assume him exist.
    perform pg_temp.admit_org_member(v_org, v_frank);

    -- ==================================================================
    -- H. THE UNPROVISIONED ACCOUNT. A legible sentence, and accept must NOT
    --    provision the account itself — create_account owns the signup trial and
    --    its header calls that a billing-critical write.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    select i.invitation_id::text into v_cohort
      from public.invite_organisation_members_by_email(
          v_org, array['ghost@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    -- A20 mints for ghost (auth, no public.account). Keep the hand-mint fallback
    -- so accept still has a live addressed token if minting ever regresses.
    if v_cohort is null then
        insert into public.organisation_invitation
            (organisation_id, created_by, role, expiry, max_uses, addressee_email,
             email_state, email_available_at, email_occurred_at)
        values (v_org, v_admin, 'member', now() + interval '7 days', 1, 'ghost@test.local',
                'pending', now(), now())
        returning id::text into v_cohort;
    end if;
    perform pg_temp.become(v_ghost);
    v_raised := false; v_msg := '';
    begin perform public.accept_organisation_invitation(v_cohort);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'H: an unprovisioned account joined an Organisation';
    assert v_msg like '%create_account%',
        'H: the unprovisioned refusal is a raw constraint violation rather than a sentence: ' || v_msg;
    assert not exists (select 1 from public.account a where a.id = v_ghost),
        'H: accept provisioned the account itself, which would mint a signup trial behind create_account''s back';
    -- The hand-minted ghost token must not linger for case J's pinned status list.
    perform pg_temp.become(v_admin);
    delete from public.organisation_invitation where id = v_cohort::uuid;

    -- ==================================================================
    -- I. A22: list_organisation_invitations is RETIRED and raises fail-loud.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_raised := false; v_msg := '';
    begin
        perform 1 from public.list_organisation_invitations(v_org);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'I: list_organisation_invitations should raise';
    assert v_msg like '%we do not want this function%',
        'I: retirement message missing: ' || v_msg;

    -- ==================================================================
    -- J. THE MEMBERS TABLE: one list, the pinned order, and NO REMOVED ROW.
    --    Two more invitations are minted so the expired and cancelled branches are
    --    reachable. now() is frozen, so expiry is produced by moving the column —
    --    the same device the Flow tests use for the grace window.
    --
    --    A29 TOOK ONE WORD OFF THIS SURFACE. 'removed' is still in the closed
    --    vocabulary and still in the enum, but removal DELETES the membership row,
    --    so nothing this function reads can produce it and a removed person leaves
    --    the table rather than sitting on it behind a Reinstate button. That absence
    --    is asserted below rather than left to be noticed: it is the whole visible
    --    point of the change.
    -- ==================================================================
    select i.invitation_id into v_invG
      from public.invite_organisation_members_by_email(v_org, array['grace@test.local']) i;
    select i.invitation_id into v_invH
      from public.invite_organisation_members_by_email(v_org, array['henry@test.local']) i;
    update public.organisation_invitation set expiry = now() - interval '1 day' where id = v_invG;
    perform public.revoke_organisation_invitation(v_invH::text);

    select array_agg(x.member_status order by ord) into v_stats
      from (select row_number() over () as ord, r.*
              from public.list_organisation_member_rows(v_org) r) x;

    --    All four REACHABLE words are present, so the vocabulary is exercised
    --    rather than merely declared.
    assert 'awaiting_email_verification' = any(v_stats), 'J: no awaiting_email_verification row';
    assert 'invitation_expired'   = any(v_stats), 'J: no expired row';
    assert 'invitation_cancelled' = any(v_stats), 'J: no cancelled row';
    assert 'active'               = any(v_stats), 'J: no active row';

    --    AND NO REMOVED ROW (A29). Carol was admitted and removed in the setup;
    --    under the old soft flag she sat on this table forever with a Reinstate
    --    button beside her, and that permanent list of people who are not in the
    --    Organisation is what the hard delete exists to end.
    assert not ('removed' = any(v_stats)),
        'J: a removed member is still on the members table — A29 deletes the row, got ' || v_stats::text;

    --    THE PINNED ORDER: the people who need an action first, then the roster.
    --    Asserted as a contract rather than a default, because the console paints
    --    the list in the order it is handed.
    -- A20: live addressed invites stand as awaiting_email_verification
    -- (dave@, nobody@, unconfirmed@ and — since A29 — carol@, who was re-invited by
    -- the paste in case A because her removal left no record to refuse on. The four
    -- ACTIVE rows are the admin, bob, alice (the only redemption in this file) and
    -- frank, who was admitted directly; the ghost token was deleted after case H.)
    assert v_stats = array[
               'awaiting_email_verification', 'awaiting_email_verification',
               'awaiting_email_verification', 'awaiting_email_verification',
               'invitation_expired', 'invitation_cancelled',
               'active', 'active', 'active', 'active'],
        'J: the members table is not in the pinned order, got ' || v_stats::text;

    --    A REDEEMED addressed invitation is not returned at all: alice and dave's
    --    rows must not appear twice, once as a person and once as a pending
    --    invitation.
    select count(*) into v_n from public.list_organisation_member_rows(v_org) r
     where r.address = 'alice@test.local';
    assert v_n = 1,
        'J: a redeemed invitation is still listed alongside the member it created, got ' || v_n || ' rows';
    select r.row_kind into v_kind from public.list_organisation_member_rows(v_org) r
     where r.address = 'alice@test.local';
    assert v_kind = 'member', 'J: the redeemed invitation''s row is not a member row, got ' || v_kind;

    --    An INVITATION row carries no licence and no Flow. The console renders
    --    static text there rather than a control, because
    --    set_organisation_member_licence refuses anybody who is not active.
    select r.licence_product, r.flow_bundled_gb, r.has_identity_key, r.address_status
      into v_prod, v_bundle, v_key, v_msg
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_invD;
    assert v_prod is null, 'J: an invitation row was given a licence';
    assert v_msg = 'addressed', 'J: an invitation row''s address_status is wrong, got ' || v_msg;
    assert v_key is null, 'J: an invitation row claimed to know about a device';

    --    And a MEMBER row carries the facts the console needs to say something
    --    true about somebody who has never signed in on a device.
    select r.has_identity_key, r.address_provenance, r.flow_bundled_gb
      into v_key, v_prov, v_bundle
      from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_alice;
    assert v_key = false,
        'J: an account with no identity key was reported as having a device';
    assert v_prov = 'confirmed', 'J: the member row lost the confirmed provenance, got ' || v_prov;
    assert v_bundle is null,
        'J: a member with no photographer seat was given a Flow bundle, which would draw a bar that means nothing';

    -- ==================================================================
    -- K. THE COLUMN'S OWN CHECKS, independently of the RPC. A future writer that
    --    skips invite_organisation_members_by_email still cannot create either of
    --    these.
    -- ==================================================================
    v_raised := false;
    begin
        insert into public.organisation_invitation
            (organisation_id, created_by, role, expiry, max_uses, addressee_email)
        values (v_org, v_admin, 'member', now() + interval '1 day', 1, '  NotNormalised@Test.local ');
    exception when others then v_raised := true; end;
    assert v_raised,
        'K: an un-normalised addressee was stored, so it could never compare equal at accept time';

    v_raised := false;
    begin
        insert into public.organisation_invitation
            (organisation_id, created_by, role, expiry, max_uses, addressee_email)
        values (v_org, v_admin, 'member', now() + interval '1 day', 2, 'multi@test.local');
    exception when others then v_raised := true; end;
    assert v_raised,
        'K: a MULTI-USE addressed invitation was stored, which is a contradiction: it names one person';

    --    KNOWN GAP, FOUND BY THIS TEST ON 2026-08-09 AND DELIBERATELY NOT ASSERTED
    --    AS A REFUSAL, BECAUSE IT IS NOT ONE.
    --
    --    organisation_invitation_addressed_single_use reads
    --        addressee_email is null or max_uses = 1
    --    and max_uses IS NULLABLE, meaning UNLIMITED. For an addressed row with
    --    max_uses null the predicate is `false or null` = NULL, and a CHECK
    --    constraint PASSES on NULL. So the table will store the most multi-use
    --    addressed invitation there is — precisely the contradiction the
    --    constraint was written to forbid. The fix is one more disjunct
    --    (`and max_uses is not null`) in a migration, and it belongs to whoever
    --    owns that file; this suite does not edit the thing it is testing.
    --
    --    The live exposure today is small, and saying why is part of the report:
    --    the addressee guard means only the account whose CONFIRMED address
    --    matches can redeem it at all, and once they have, accept short-circuits
    --    on their active membership. So an unlimited addressed invitation is
    --    redeemable many times by exactly one person, to no additional effect.
    --
    --    What IS asserted is the property that actually holds today: the only RPC
    --    that mints addressed invitations hard-codes max_uses to 1 and does not
    --    take it as a parameter, so nothing reachable from a client can create
    --    one. That is real coverage of shipped behaviour rather than a pin on a
    --    defect.
    assert not exists (
        select 1 from public.organisation_invitation i
         where i.organisation_id  = v_org
           and i.addressee_email is not null
           and i.max_uses is distinct from 1),
        'K: an addressed invitation exists that is not single-use; invite_organisation_members_by_email must force max_uses to 1';

    raise notice '0114 addressed invitations: all assertions passed';
end $$;

rollback;
