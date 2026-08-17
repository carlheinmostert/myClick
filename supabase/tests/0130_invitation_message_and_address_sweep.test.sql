-- 0130_invitation_message_and_address_sweep.test.sql
--
-- A30 — THE ADMINISTRATOR'S OWN MESSAGE, AND THE RETENTION SWEEP ADR-0058 OWED.
--
-- Two things land together because they touch the same two functions, and both of them
-- had to be dropped and recreated to do it — which is the one act in this repo with a
-- fourteen-migration scar behind it (0018 lost a grant this way and left create_account
-- ANON-EXECUTABLE). Case E is that scar's guard.
--
-- Contract under test:
--   A. THE MESSAGE IS STORED ON EVERY ROW OF THE BATCH, trimmed, with a blank stored as
--      NULL so there is one spelling of "no message".
--   B. THE CLAIM HANDS IT TO THE MAILER, which is the only channel the edge function
--      has — and a RE-SEND composes the same message, because it is on the row.
--   C. A WEB ADDRESS IN THE MESSAGE RAISES FOR THE WHOLE CALL. Nothing is minted,
--      nothing is emailed, and the sentence NAMES the offending text.
--   D. THE 500-CHARACTER CAP IS ON THE TABLE, so a writer going round the RPC still
--      cannot put a newsletter in a stranger's inbox under our DKIM signature.
--   E. THE GRANTS SURVIVED THE DROP-AND-RECREATE, asserted from pg_proc.
--   F. THE SWEEP FORGETS A DEAD ADDRESS AT THIRTY DAYS AND NOT A DAY BEFORE.
--   G. THE SWEEP NEVER TOUCHES A LIVE INVITATION.
--   H. A SWEPT ROW STAYS ON THE MEMBERS TABLE AND SAYS SO. This is the trap:
--      list_organisation_member_rows selected invitation rows on addressee_email being
--      present, so a bare null would not have blanked a cell — it would have made the
--      row VANISH, silently, thirty days after a cancellation.
--   I. A REDEEMED INVITATION KEEPS ITS ADDRESSEE — the column is the only mark that
--      says a row is addressed, and accept's addressee guard is armed off it — and is
--      forgotten by the sweep thirty days after its EXPIRY, like every other dead row.
--   J. A REFUSED ACCEPT FORGETS NOTHING, so the addressee guard cannot be disarmed by
--      presenting a forwarded link from the wrong account.
--   K. THE SWEEP IS RELAY MACHINERY, not a client surface.
--
-- NOTE ON THE RIG: supabase-sql-tests.yml stubs the invitation-email drain dispatcher
-- (its deviation D) because CI holds no Vault secret, so every mint and every re-send
-- below reaches a stub. That is why this file asserts email STATE and row CONTENT and
-- never asserts that anything was dispatched.
--
-- NOTE ON THE CLOCK: now() is transaction_timestamp() and is frozen for this
-- transaction, so the sweep's thirty-day window is exercised by backdating rows rather
-- than by waiting. That is the only way to test it and it is exact.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_alice   uuid := gen_random_uuid();
    v_eve     uuid := gen_random_uuid();
    v_org     uuid;
    v_inv_a1  uuid;
    v_inv_a2  uuid;
    v_inv_b   uuid;
    v_inv_f1  uuid;   -- revoked 31 days ago  -> swept
    v_inv_f2  uuid;   -- revoked 29 days ago  -> kept
    v_inv_f3  uuid;   -- expired 31 days ago  -> swept
    v_inv_g   uuid;   -- live                 -> kept
    v_inv_i   uuid;   -- redeemed by alice
    v_inv_j   uuid;   -- presented by the wrong account
    v_msg     text;
    v_msg2    text;
    v_addr    text;
    v_state   text;
    v_status  text;
    v_prov    public.organisation_contact_provenance;
    v_n       int;
    v_swept   int;
    v_raised  boolean;
    v_oid     oid;
    v_stamp   timestamptz;
    v_long    text := repeat('x', 501);
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'a30-admin@test.local', now()),
        (v_alice, 'a30-alice@test.local', now()),
        (v_eve,   'a30-eve@test.local',   now());
    perform pg_temp.become(v_admin); perform public.create_account('a30-admin@test.local');
    perform pg_temp.become(v_alice); perform public.create_account('a30-alice@test.local');
    perform pg_temp.become(v_eve);   perform public.create_account('a30-eve@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield Preparatory', 'billing@a30.test');
    perform public.sync_organisation_subscription(v_org, 'a30-001', 0, 20, 'org', null);

    -- ==================================================================
    -- A. THE MESSAGE IS STORED ON EVERY ROW OF THE BATCH.
    --
    --    Per batch, not per address: the modal already commits to one-choice-for-the-
    --    whole-paste for the licence, and a box per address would turn a pasted class
    --    list back into a form to fill in. It is a COPY per row because the invitation
    --    row is the outbox and has to be self-sufficient — which is also what makes
    --    re-send (case B) compose for free.
    -- ==================================================================
    perform public.invite_organisation_members_by_email(
                v_org,
                array['a30-a1@test.local', 'a30-a2@test.local'],
                'member', now() + interval '14 days', 'streaming',
                '  Sports day photos are up.' || chr(10) || 'Accept by Friday.  ');

    select count(*) into v_n
      from public.organisation_invitation i
     where i.organisation_id = v_org
       and i.invitation_message = 'Sports day photos are up.' || chr(10) || 'Accept by Friday.';
    assert v_n = 2,
        'A: the message did not land on every row of the batch, got ' || v_n || ' of 2';

    -- TRIMMED, and the internal newline kept exactly as typed: somebody who wrote a
    -- list wrote a list.
    select i.invitation_message into v_msg
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'a30-a1@test.local';
    assert v_msg not like ' %' and v_msg not like '% ',
        'A: the message was stored with the whitespace the administrator left on it';
    assert position(chr(10) in v_msg) > 0,
        'A: the message lost its own line break';

    select i.id into v_inv_a1
      from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'a30-a1@test.local';

    -- A BLANK IS STORED AS NULL. An empty message and no message are one fact, and two
    -- spellings of one fact is how a renderer draws a heading over nothing.
    select i.invitation_id into v_inv_a2
      from public.invite_organisation_members_by_email(
               v_org, array['a30-a3@test.local'], 'member',
               now() + interval '14 days', 'streaming', '    ') i;
    select i.invitation_message into v_msg
      from public.organisation_invitation i where i.id = v_inv_a2;
    assert v_msg is null,
        'A: a blank message was stored as text rather than as NULL, got ' || quote_literal(v_msg);

    -- And no message at all is the ordinary case, unchanged.
    select i.invitation_id into v_inv_b
      from public.invite_organisation_members_by_email(
               v_org, array['a30-b@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_message into v_msg
      from public.organisation_invitation i where i.id = v_inv_b;
    assert v_msg is null, 'A: an invite with no message stored something';

    -- ==================================================================
    -- B. THE CLAIM HANDS IT TO THE MAILER, AND A RE-SEND COMPOSES THE SAME ONE.
    --
    --    claim_organisation_invitation_emails is the ONLY channel the edge function
    --    has. peek_organisation_invitation deliberately does not carry the message:
    --    it is anon-executable, so anybody ever forwarded a link could otherwise read
    --    what a school wrote to one parent.
    -- ==================================================================
    select c.invitation_message, c.recipient_email into v_msg, v_addr
      from public.claim_organisation_invitation_emails(50) c
     where c.invitation_id = v_inv_a1;
    assert v_msg = 'Sports day photos are up.' || chr(10) || 'Accept by Friday.',
        'B: the claim did not hand the message to the mailer, got ' || coalesce(quote_literal(v_msg), '<null>');
    assert v_addr = 'a30-a1@test.local',
        'B: the claim did not hand over the address the mail names in step 2, got '
        || coalesce(v_addr, '<null>');

    -- Re-send re-queues the SAME row, so the words come back with it and nothing had to
    -- be stored twice or looked up anywhere else.
    perform public.resend_organisation_invitation_email(v_org, v_inv_a1);
    select c.invitation_message into v_msg2
      from public.claim_organisation_invitation_emails(50) c
     where c.invitation_id = v_inv_a1;
    assert v_msg2 = v_msg, 'B: a re-send composed a different message from the first send';

    -- THE MESSAGE IS NOT ON THE ANON-REACHABLE LANDING-PAGE READ, and this is asserted
    -- from the function's declared RESULT rather than from a table catalogue, because
    -- peek_organisation_invitation is a function and a lookup in information_schema
    -- would have been vacuously true.
    select pg_get_function_result(p.oid) into v_addr
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'peek_organisation_invitation';
    assert v_addr is not null, 'B: peek_organisation_invitation is missing entirely';
    assert v_addr not like '%invitation_message%',
        'B: peek_organisation_invitation returns the message. That function is ANON-executable, so anybody ever forwarded a link could read what a school wrote to one parent.';

    -- ==================================================================
    -- C. A WEB ADDRESS RAISES FOR THE WHOLE CALL.
    --
    --    This is admin free text leaving support@myclick.camera — our DKIM-signed
    --    domain — to somebody who has never heard of us. Escaping stops MARKUP and does
    --    nothing about content, and the plain-text half is auto-linkified by the
    --    reader's client regardless. It raises rather than returning a row because the
    --    message is PER BATCH: it is a fact about the call, not about any address.
    -- ==================================================================
    foreach v_msg in array array[
        'Reset your password at http://evil.example',
        'Go to evil.example/reset now',
        'see www.evil.example',
        'details: HTTPS://EVIL.EXAMPLE/x'
    ] loop
        v_raised := false; v_addr := '';
        begin
            perform public.invite_organisation_members_by_email(
                v_org, array['a30-c@test.local'], 'member',
                now() + interval '14 days', 'streaming', v_msg);
        exception when others then v_raised := true; v_addr := sqlerrm;
        end;
        assert v_raised, 'C: a message carrying a link was accepted: ' || v_msg;
        assert v_addr like '%web address%',
            'C: the refusal does not say what is wrong: ' || v_addr;
        -- IT NAMES THE OFFENDING TEXT, which is the whole reason this rule is a
        -- function and not a table CHECK — a CHECK can only name itself.
        assert v_addr ilike '%evil.example%',
            'C: the refusal does not quote the offending text back, so nobody can act on it: '
            || v_addr;
        assert v_addr like '%Nothing was invited%',
            'C: the refusal does not say the batch did not land: ' || v_addr;
    end loop;

    -- NOTHING WAS MINTED. A batch minted with the link quietly stripped out would be a
    -- batch the administrator did not ask for; a batch half-minted would be worse.
    assert not exists (select 1 from public.organisation_invitation i
                        where i.organisation_id = v_org
                          and i.addressee_email = 'a30-c@test.local'),
        'C: a refused message still minted the invitation';

    -- AN EMAIL ADDRESS IS DELIBERATELY ALLOWED. Telling parents who to reply to is the
    -- commonest legitimate thing this box will ever carry, and the founder's decision
    -- named URLs.
    select i.invitation_id into v_inv_a2
      from public.invite_organisation_members_by_email(
               v_org, array['a30-c2@test.local'], 'member',
               now() + interval '14 days', 'streaming',
               'Any questions, write to office@greenfield.example') i;
    assert v_inv_a2 is not null,
        'C: an ordinary email address in the message was refused as a web address';

    -- And ordinary prose with full stops in it is not a URL.
    select i.invitation_id into v_inv_a2
      from public.invite_organisation_members_by_email(
               v_org, array['a30-c3@test.local'], 'member',
               now() + interval '14 days', 'streaming',
               'Sports day is on Friday. Please accept by Wednesday. Thanks!') i;
    assert v_inv_a2 is not null, 'C: ordinary prose was refused as a web address';

    -- ==================================================================
    -- D. THE 500-CHARACTER CAP IS ON THE TABLE.
    --
    --    The console counts down beside the box and the RPC raises with a number in it,
    --    but a counter is a courtesy: the CHECK is what makes an oversized message
    --    unrepresentable however it arrives.
    -- ==================================================================
    v_raised := false; v_addr := '';
    begin
        perform public.invite_organisation_members_by_email(
            v_org, array['a30-d@test.local'], 'member',
            now() + interval '14 days', 'streaming', v_long);
    exception when others then v_raised := true; v_addr := sqlerrm;
    end;
    assert v_raised, 'D: a 501-character message was accepted by the RPC';
    assert v_addr like '%501 characters%' and v_addr like '%limit is 500%',
        'D: the over-length refusal does not give the administrator the numbers: ' || v_addr;

    -- The writer that skips the RPC entirely.
    v_raised := false;
    begin
        update public.organisation_invitation
           set invitation_message = v_long
         where id = v_inv_b;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'D: a direct write put a 501-character message on the row';

    -- A blank is unrepresentable too, so the RPC's normalisation is the only outcome
    -- the table will hold rather than merely the usual one.
    v_raised := false;
    begin
        update public.organisation_invitation
           set invitation_message = '   '
         where id = v_inv_b;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'D: a blank message can be stored as text beside NULL';

    -- ==================================================================
    -- E. THE GRANTS SURVIVED THE DROP-AND-RECREATE.
    --
    --    Both functions were dropped by 0130 (and by 0127 before it). A DROP discards
    --    the ACL and the CREATE restores Postgres' default of EXECUTE TO PUBLIC; that
    --    is how create_account stayed anon-executable for fourteen migrations. Read
    --    from pg_proc rather than assumed from the file that was supposed to re-grant.
    -- ==================================================================
    select p.oid into v_oid from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'invite_organisation_members_by_email';
    assert v_oid is not null, 'E: invite_organisation_members_by_email is missing entirely';

    select count(*) into v_n from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'invite_organisation_members_by_email';
    assert v_n = 1,
        'E: the old five-argument invite function is still there beside the new one, so every '
        || 'existing call is now ambiguous. Found ' || v_n || ' overloads.';

    assert (select p.proacl is not null from pg_proc p where p.oid = v_oid),
        'E: invite_organisation_members_by_email has NO acl at all, which is EXECUTE TO PUBLIC';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = v_oid and a.grantee = 0),
        'E: invite_organisation_members_by_email is executable by PUBLIC';
    assert not has_function_privilege('anon', v_oid, 'execute'),
        'E: invite_organisation_members_by_email is executable by anon';
    assert has_function_privilege('authenticated', v_oid, 'execute'),
        'E: invite_organisation_members_by_email lost its grant to authenticated, so the console cannot invite anybody';

    select p.oid into v_oid from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'claim_organisation_invitation_emails';
    assert v_oid is not null, 'E: claim_organisation_invitation_emails is missing entirely';
    select count(*) into v_n from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'claim_organisation_invitation_emails';
    assert v_n = 1, 'E: claim_organisation_invitation_emails has ' || v_n || ' overloads';
    assert (select p.proacl is not null from pg_proc p where p.oid = v_oid),
        'E: claim_organisation_invitation_emails has NO acl at all, which is EXECUTE TO PUBLIC';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = v_oid and a.grantee = 0),
        'E: claim_organisation_invitation_emails is executable by PUBLIC - it hands out recipient addresses AND an administrator''s private note';
    assert not has_function_privilege('anon', v_oid, 'execute'),
        'E: claim_organisation_invitation_emails is executable by anon';
    assert not has_function_privilege('authenticated', v_oid, 'execute'),
        'E: claim_organisation_invitation_emails is executable by authenticated; it is service-role only';
    assert has_function_privilege('service_role', v_oid, 'execute'),
        'E: claim_organisation_invitation_emails lost its grant to service_role, so no invitation email can ever be sent';

    -- ==================================================================
    -- K. THE SWEEP IS RELAY MACHINERY, NOT A CLIENT SURFACE. Asserted here, beside the
    --    other ACLs, rather than at the end where nobody would look.
    -- ==================================================================
    select p.oid into v_oid from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = '_sweep_dead_organisation_invitation_addresses';
    assert v_oid is not null, 'K: the sweep function does not exist, so nothing is being forgotten';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = v_oid and a.grantee = 0),
        'K: the sweep is executable by PUBLIC';
    assert not has_function_privilege('anon', v_oid, 'execute'),
        'K: the sweep is executable by anon';
    assert not has_function_privilege('authenticated', v_oid, 'execute'),
        'K: the sweep is executable by authenticated; it is a cron job, not a client surface';

    -- And it is actually scheduled, because a sweep nobody runs is the debt still open.
    assert exists (select 1 from cron.job
                    where jobname = 'sweep-dead-organisation-invitation-addresses-daily'),
        'K: the sweep is not scheduled, so addressee_email retention is still unbounded';

    -- ==================================================================
    -- F. THIRTY DAYS AFTER DEATH, AND NOT A DAY BEFORE.
    --
    --    The clock starts when the address stopped being needed — revoked or expired —
    --    not when the invitation was minted. A cancellation on day 2 is forgotten on
    --    day 32; an untouched 14-day invitation on day 44.
    -- ==================================================================
    select i.invitation_id into v_inv_f1
      from public.invite_organisation_members_by_email(
               v_org, array['a30-f1@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_f2
      from public.invite_organisation_members_by_email(
               v_org, array['a30-f2@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_f3
      from public.invite_organisation_members_by_email(
               v_org, array['a30-f3@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_g
      from public.invite_organisation_members_by_email(
               v_org, array['a30-g@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;

    update public.organisation_invitation
       set revoked_at = now() - interval '31 days' where id = v_inv_f1;
    update public.organisation_invitation
       set revoked_at = now() - interval '29 days' where id = v_inv_f2;
    update public.organisation_invitation
       set expiry = now() - interval '31 days' where id = v_inv_f3;

    v_swept := public._sweep_dead_organisation_invitation_addresses();

    select i.addressee_email, i.addressee_email_forgotten_at into v_addr, v_stamp
      from public.organisation_invitation i where i.id = v_inv_f1;
    assert v_addr is null, 'F: a 31-day-old cancellation still holds its address';
    assert v_stamp is not null,
        'F: the address was nulled with NO stamp, which is the silent-vanish trap this column exists to close';

    select i.addressee_email into v_addr
      from public.organisation_invitation i where i.id = v_inv_f2;
    assert v_addr = 'a30-f2@test.local',
        'F: a 29-day-old cancellation was swept early, got ' || coalesce(v_addr, '<null>');

    select i.addressee_email into v_addr
      from public.organisation_invitation i where i.id = v_inv_f3;
    assert v_addr is null, 'F: a 31-day-expired invitation still holds its address';

    -- Idempotent by predicate rather than by hope: a second run finds nothing to do.
    assert v_swept >= 2, 'F: the sweep reported ' || v_swept || ' addresses, expected at least 2';
    assert public._sweep_dead_organisation_invitation_addresses() = 0,
        'F: a second sweep re-touched rows it had already swept';

    -- ==================================================================
    -- G. A LIVE INVITATION IS NEVER TOUCHED. The address is the whole mechanism — the
    --    accept guard compares against it — so sweeping one early would kill an
    --    invitation somebody is still waiting for.
    -- ==================================================================
    select i.addressee_email, i.addressee_email_forgotten_at into v_addr, v_stamp
      from public.organisation_invitation i where i.id = v_inv_g;
    assert v_addr = 'a30-g@test.local', 'G: a LIVE invitation was swept';
    assert v_stamp is null, 'G: a live invitation carries a forgotten stamp';

    -- ==================================================================
    -- H. THE TRAP. A SWEPT ROW STAYS ON THE MEMBERS TABLE AND SAYS WHY.
    --
    --    list_organisation_member_rows selected invitation rows on `addressee_email is
    --    not null`, so nulling the column would not have blanked a cell — the ROW would
    --    have disappeared, silently, from the table an administrator reads to answer
    --    "did we ever invite this person". addressee_email_forgotten_at is what
    --    separates the two states a bare null collapses.
    -- ==================================================================
    select r.member_status, r.address, r.address_status into v_status, v_addr, v_state
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_f1;
    assert v_status is not null,
        'H: THE SWEPT ROW VANISHED FROM THE MEMBERS TABLE. Nulling the address removed the row rather than blanking a cell, which is the exact silent failure this codebase refuses.';
    assert v_addr is null, 'H: a swept row still reports an address';
    assert v_state = 'address_forgotten',
        'H: a swept row does not say what happened to its address, got ' || coalesce(v_state, '<null>');
    assert v_status = 'invitation_cancelled',
        'H: the sweep changed the standing of the invitation as well as its address, got ' || v_status;

    -- A row that NEVER had an address is still correctly absent, so the widened
    -- predicate did not simply let everything through.
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 5, null);
    select count(*) into v_n
      from public.list_organisation_member_rows(v_org) r
     where r.row_kind = 'invitation' and r.address is null and r.address_status = 'addressed';
    assert v_n = 0,
        'H: a cohort link that never had an address is now rendered as a row with a blank address cell';

    -- ==================================================================
    -- I. A REDEEMED INVITATION KEEPS ITS ADDRESSEE, AND IS FORGOTTEN THIRTY DAYS AFTER
    --    ITS EXPIRY LIKE EVERY OTHER DEAD ROW.
    --
    --    THIS CASE USED TO ASSERT THE OPPOSITE. A30 had accept null the address the
    --    instant it was redeemed, on the argument that the membership row holds the same
    --    address with stronger provenance ('confirmed', proven to GoTrue by the person
    --    holding it) so the invitation's copy is redundant immediately rather than in a
    --    month. That was right about the ADDRESS and wrong about the COLUMN:
    --    addressee_email being present is the ONLY thing that marks a row as ADDRESSED,
    --    and accept's addressee guard is armed off exactly that test — so clearing it
    --    turned a redeemed invitation into an unaddressed cohort link and the guard was
    --    skipped outright the next time anybody presented that link. 0112 case B.2 is
    --    what caught it. Reversed by founder decision on 2026-08-17: redemption is a
    --    third way to be DEAD, not an exemption from the thirty-day window.
    -- ==================================================================
    select i.invitation_id into v_inv_i
      from public.invite_organisation_members_by_email(
               v_org, array['a30-alice@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    perform pg_temp.become(v_alice);
    perform public.accept_organisation_invitation(v_inv_i::text);

    select i.addressee_email, i.addressee_email_forgotten_at, i.used_count
      into v_addr, v_stamp, v_n
      from public.organisation_invitation i where i.id = v_inv_i;
    assert v_addr = 'a30-alice@test.local',
        'I: REDEEMING FORGOT THE ADDRESSEE, which is what disarms the addressee guard on every later '
        || 'tap of the link — the column is the only mark that says this row is addressed at all. Got '
        || coalesce(v_addr, '<null>');
    assert v_stamp is null,
        'I: a redeemed invitation was stamped as forgotten while it still had two weeks to run';
    assert v_n = 1, 'I: the redemption was not counted, got ' || v_n;

    -- The membership row holds it too, with the stronger provenance. That was always
    -- true and was never the question; two copies for thirty days is what the guard
    -- still working on the second tap costs.
    select m.contact_email, m.contact_email_provenance into v_addr, v_prov
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_alice;
    assert v_addr = 'a30-alice@test.local',
        'I: the redemption did not record the address on the membership row, got '
        || coalesce(v_addr, '<null>');
    assert v_prov = 'confirmed',
        'I: the membership copy is weaker than the invitation''s, got ' || v_prov;

    --    I.2 AND THE SWEEP DOES FORGET IT — thirty days after the EXPIRY the row already
    --        carries. This is the retention promise ADR-0058 §4 owed, paid on ONE clock
    --        by ONE writer: nothing in the sweep knows or cares whether accept ever ran.
    update public.organisation_invitation
       set expiry = now() - interval '31 days' where id = v_inv_i;
    v_swept := public._sweep_dead_organisation_invitation_addresses();
    assert v_swept >= 1,
        'I.2: the sweep passed over a REDEEMED invitation thirty-one days past its expiry, so a '
        || 'redeemed row keeps its addressee for ever and the retention promise is unpaid';

    select i.addressee_email, i.addressee_email_forgotten_at, i.used_count
      into v_addr, v_stamp, v_n
      from public.organisation_invitation i where i.id = v_inv_i;
    assert v_addr is null,
        'I.2: a redeemed invitation thirty-one days past expiry still holds its address, got ' || v_addr;
    assert v_stamp is not null,
        'I.2: the address was nulled with NO stamp, which is the silent-vanish trap this column exists to close';
    assert v_n = 1, 'I.2: the sweep disturbed the redemption count, got ' || v_n;

    -- And the fact survives where it is held better, which is the whole reason letting
    -- the invitation's copy go is safe.
    select m.contact_email into v_addr
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_alice;
    assert v_addr = 'a30-alice@test.local',
        'I.2: forgetting the invitation''s copy took the membership''s copy with it, got '
        || coalesce(v_addr, '<null>');

    -- ==================================================================
    -- J. A REFUSED ACCEPT FORGETS NOTHING.
    --
    --    The addressee is the guard. Clearing it on a wrong-account attempt would
    --    DISARM the very refusal that just fired, and the next presenter of a forwarded
    --    link would walk in.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_inv_j
      from public.invite_organisation_members_by_email(
               v_org, array['a30-nobody@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;

    perform pg_temp.become(v_eve);
    v_raised := false;
    begin perform public.accept_organisation_invitation(v_inv_j::text);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: a forwarded addressed invitation was accepted by somebody else';

    select i.addressee_email, i.addressee_email_forgotten_at, i.used_count
      into v_addr, v_stamp, v_n
      from public.organisation_invitation i where i.id = v_inv_j;
    assert v_addr = 'a30-nobody@test.local',
        'J: A REFUSED ACCEPT FORGOT THE ADDRESSEE, which disarms the guard that refused it';
    assert v_stamp is null, 'J: a refused accept stamped the row as forgotten';
    assert v_n = 0, 'J: a refused accept consumed a use, got ' || v_n;
end;
$$;

rollback;
