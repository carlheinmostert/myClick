-- 0112_organisation_member_contact_email.test.sql
--
-- ADR-0057 — the address an Organisation has on record for one of its members.
--
-- Contract under test:
--   A. Accepting an invitation records the account's CONFIRMED address with
--      provenance 'snapshot' and a non-null recorded_at. Break the insert and
--      every member who joins after this ships is a UUID again, silently — the
--      0112 backfill is one-shot and nothing else would notice.
--   B. IT IS A SNAPSHOT. Changing auth.users.email afterwards does NOT move the
--      recorded value. This is the founder decision the whole column exists to
--      implement, and the tempting "fix" is a join in the read.
--   C. create_organisation records the FOUNDER's own address. Without it every
--      Organisation founded after 0112 has a founding admin permanently rendered
--      as a UUID to their co-admins and masked on their own screen by "You".
--   D. An UNCONFIRMED address records nothing, the member still joins, and still
--      appears in the roster reading 'none_recorded'. Exclude the VALUE, never
--      the MEMBER (ADR-0046 §2.2 applied to a write).
--   E. An admin reads address, provenance, date and status back through
--      list_organisation_members, and the ROW COUNT is unchanged by the widening.
--   F. A plain member of the same Organisation gets ZERO ROWS — ADR-0046 §7's
--      explicitly rejected "return a member's email to any member".
--   G. remove_organisation_member KEEPS the address (ADR-0057 §6) and the row
--      still reads 'on_record'. Erasing it made a removed member indistinguishable
--      from one whose address was never held, on the one row an admin most needs
--      to read correctly.
--   H. reinstate_organisation_member does not touch the contact columns at all —
--      no erase, no re-read, no new date. The record is older than the removal and
--      survives it unchanged.
--   I. close_account erases the address in EVERY Organisation and the read reports
--      'account_closed' with a null address — while the membership row, its role
--      and its state are untouched. This is the ONLY eraser.
--   J. NEGATIVE CONTROLS on the two CHECKs. Each asserts the refusal AND that the
--      refusal names the right constraint, so a test cannot pass by being refused
--      for an unrelated reason.
--   K. NEGATIVE CONTROLS on the ratchet: an in-place edit of the address raises, an
--      in-place rewrite of the provenance raises, and erasure always passes.
--   L. ACL + STRUCTURE. anon and PUBLIC cannot execute the widened read,
--      authenticated still can, the auth.users resolver is executable by no
--      client role, the table itself is still deny-all, and the read's shipped
--      definition does not mention auth.users.
--   M. THE ERASURE RIGHT IS NOT HERE, and that is asserted rather than assumed:
--      no forget/record RPC exists and no forgotten-at column exists. ADR-0057 §8
--      records the obligation as owed. If somebody ships one, this test tells them
--      to go and read §8 first.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_joiner  uuid := gen_random_uuid();
    v_unconf  uuid := gen_random_uuid();
    v_gone    uuid := gen_random_uuid();
    v_closer  uuid := gen_random_uuid();
    v_org     uuid;
    v_org2    uuid;
    v_token   text;
    v_token2  text;
    v_email   text;
    v_prov    public.organisation_contact_provenance;
    v_status  text;
    v_rec     timestamptz;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_removed timestamptz;
    v_n       int;
    v_count   integer;
    v_raised  boolean;
    v_err     text;
    -- A date that is deliberately NOT now(). See the anchoring note in case G:
    -- now() is frozen for the whole transaction, so a recorded_at captured before
    -- an operation is byte-identical to the one a re-record would stamp, and
    -- comparing the two proves nothing at all. Anchoring the row to a value no
    -- writer would produce is what gives the G and H date assertions teeth.
    v_anchor  timestamptz := now() - interval '90 days';
begin
    -- Confirmed accounts. email_confirmed_at is what _organisation_contact_email
    -- gates on, so an unset one (v_unconf) is a genuinely different account, not a
    -- cosmetic difference.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,  'c-admin@test.local',  now()),
        (v_joiner, 'c-joiner@test.local', now()),
        (v_gone,   'c-gone@test.local',   now()),
        (v_closer, 'c-closer@test.local', now());
    insert into auth.users (id, email) values (v_unconf, 'c-unconf@test.local');

    perform pg_temp.become(v_admin);  perform public.create_account('c-admin@test.local');
    perform pg_temp.become(v_joiner); perform public.create_account('c-joiner@test.local');
    perform pg_temp.become(v_unconf); perform public.create_account('c-unconf@test.local');
    perform pg_temp.become(v_gone);   perform public.create_account('c-gone@test.local');
    perform pg_temp.become(v_closer); perform public.create_account('c-closer@test.local');

    perform pg_temp.become(v_admin);
    v_org  := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    v_org2 := public.create_organisation('Riverside School',  'billing@riverside.test');

    -- ---------------------------------------------------------------------
    -- C. The founder's own address is recorded by create_organisation.
    -- ---------------------------------------------------------------------
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_email = 'c-admin@test.local',
        'C: create_organisation did not record the founder''s address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot', 'C: the founder''s address is not a snapshot';
    assert v_rec is not null, 'C: the founder''s address has no recorded_at';

    -- A22: cohort links are retired. Case A uses an addressed invitation; accept
    -- records provenance confirmed (ADR-0058), not snapshot.
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-joiner@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    select i.invitation_id into v_token2
      from public.invite_organisation_members_by_email(
          v_org2, array['c-joiner@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null and v_token2 is not null, 'A: precondition — addressed invites missing';

    -- ---------------------------------------------------------------------
    -- A. Accepting an addressed invitation records a CONFIRMED address.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_joiner);
    perform public.accept_organisation_invitation(v_token::text);

    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'A: accept did not record the address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'confirmed',
        'A: accept recorded provenance ' || coalesce(v_prov::text, '<null>') || ', not confirmed';
    assert v_rec is not null, 'A: accept recorded no date';

    -- ---------------------------------------------------------------------
    -- B. It does not follow a later change to the account -- and the documented
    --    already-active no-op still writes nothing.
    --
    --    MOVING THE ACCOUNT'S ADDRESS FIRST IS WHAT MAKES THIS DETECT ANYTHING.
    --    now() is frozen for the whole transaction, so comparing recorded_at
    --    before and after cannot tell a re-record from a no-op: a writer that
    --    erased and re-recorded would stamp the identical timestamp. Changing the
    --    auth address first means a re-record produces a DIFFERENT VALUE, and the
    --    assertion is on the value. A recorded_at comparison here would be a test
    --    that passes while guarding nothing.
    -- ---------------------------------------------------------------------
    update auth.users set email = 'c-joiner-moved@test.local' where id = v_joiner;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'B: the recorded address followed a change to auth.users -- it is meant to be a snapshot, got '
        || coalesce(v_email, '<null>');

    perform public.accept_organisation_invitation(v_token);
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'A: re-presenting a token to an ALREADY-ACTIVE member rewrote the contact record -- the documented '
        || 'no-op is broken, got ' || coalesce(v_email, '<null>');

    perform pg_temp.become(v_admin);
    select r.contact_email into v_email
      from public.list_organisation_members(v_org) r where r.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'B: the READ resolved a live address instead of the recorded one, got '
        || coalesce(v_email, '<null>');
    -- Put it back, so nothing downstream reasons about the moved address.
    update auth.users set email = 'c-joiner@test.local' where id = v_joiner;

    -- ---------------------------------------------------------------------
    -- D. An unconfirmed address records nothing; the member still joins.
    --    A22: addressed invites refuse an unconfirmed caller. Hand-insert an
    --    unaddressed invitation so this case still exercises the accept bind.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, null)
    returning id::text into v_token;
    perform pg_temp.become(v_unconf);
    perform public.accept_organisation_invitation(v_token::text);
    select m.state, m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_state, v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_unconf;
    assert v_state = 'active', 'D: an unconfirmed address stopped the member joining';
    assert v_email is null, 'D: an UNCONFIRMED address was recorded: ' || coalesce(v_email, '');
    assert v_prov is null and v_rec is null,
        'D: the triple is half-written for an unconfirmed address';

    perform pg_temp.become(v_admin);
    select r.contact_email_status into v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_unconf;
    assert v_status = 'none_recorded',
        'D: an unrecorded member reads ' || coalesce(v_status, '<null>') || ', not none_recorded';

    -- ---------------------------------------------------------------------
    -- E. The admin read carries the four new columns, and loses no rows.
    -- ---------------------------------------------------------------------
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 3, 'E: the roster returned ' || v_n || ' rows, expected 3 (admin + joiner + unconfirmed)';
    select count(*) into v_count from public.organisation_membership m where m.organisation_id = v_org;
    assert v_n = v_count,
        'E: the widened read returned ' || v_n || ' rows against ' || v_count || ' membership rows';

    select r.contact_email, r.contact_email_provenance, r.contact_email_recorded_at, r.contact_email_status
      into v_email, v_prov, v_rec, v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local', 'E: the read did not return the recorded address';
    assert v_prov = 'confirmed',   'E: the read did not return the provenance';
    assert v_rec is not null,     'E: the read did not return the recorded date';
    assert v_status = 'on_record',
        'E: a recorded address reads status ' || coalesce(v_status, '<null>') || ', not on_record';

    -- ---------------------------------------------------------------------
    -- F. A plain member of the SAME Organisation sees nothing.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_joiner);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0,
        'F: a plain member read ' || v_n || ' roster rows -- every member can now see every other member''s address';

    -- ---------------------------------------------------------------------
    -- G. Removal KEEPS the address, and keeps the row.
    -- H. Reinstatement does not touch the contact columns at all.
    --
    --    ADR-0057 §6. The earlier design erased on removal, which produced a row
    --    reading exactly like a member whose address was never held -- a raw UUID
    --    beside "No address on record" -- on the one row an admin uses to work out
    --    who they just ejected. It was not a privacy control either: reinstatement
    --    re-read the address straight back off the account, so the erasure was one
    --    click deep against the only party it constrained.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-gone@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null, 'G: precondition — addressed invite for gone missing';
    perform pg_temp.become(v_gone);
    perform public.accept_organisation_invitation(v_token::text);

    -- SAME TRICK AS B, FOR THE SAME REASON. Move the account's address before the
    -- removal, so a writer that erased and re-recorded is caught by the VALUE.
    update auth.users set email = 'c-gone-moved@test.local' where id = v_gone;

    -- ...AND THE SAME TRICK AGAIN, FOR THE DATE. `v_rec is not null` cannot tell a
    -- preserved date from a re-stamped one, and neither can a plain before/after
    -- comparison: now() is frozen for the whole transaction, so a writer that
    -- erased and re-recorded would stamp a byte-identical timestamp and the
    -- assertion would stay green over a broken writer. That is the same blindness
    -- the address assertions above were fixed for, left behind on the date.
    --
    -- Fix it the same way — give the row a value the operation under test could not
    -- possibly produce. Erase the triple and record it again anchored 90 days back
    -- (erase-then-record is the permitted way to change a recorded address; case K
    -- asserts both halves). Any writer that re-stamps now() lands 90 days away and
    -- is caught by the comparison.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_gone;
    update public.organisation_membership
       set contact_email             = 'c-gone@test.local',
           contact_email_provenance  = 'snapshot',
           contact_email_recorded_at = v_anchor
     where organisation_id = v_org and account_id = v_gone;

    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_gone);

    select m.state, m.role, m.removed_at, m.contact_email,
           m.contact_email_provenance, m.contact_email_recorded_at
      into v_state, v_role, v_removed, v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_state = 'removed',   'G: removal did not stamp the state';
    assert v_removed is not null, 'G: removal did not stamp removed_at';
    assert v_role = 'member',     'G: removal rewrote the role';
    assert v_email = 'c-gone@test.local',
        'G: removal erased the address -- a removed member now reads exactly like one whose address was never held, got '
        || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot',
        'G: removal rewrote the provenance of a record it should not have touched, got '
        || coalesce(v_prov::text, '<null>');
    assert v_rec = v_anchor,
        'G: removal MOVED the recorded date of a record it should not have touched -- expected the '
        || 'anchored ' || v_anchor::text || ', got ' || coalesce(v_rec::text, '<null>')
        || '. A re-stamped date re-ages a stale snapshot into a fresh-looking one, and the console '
        || 'tells an admin to check that date before acting on the address.';

    select r.contact_email_status, r.contact_email into v_status, v_email
      from public.list_organisation_members(v_org) r where r.account_id = v_gone;
    assert v_status = 'on_record',
        'G: a removed member reads ' || coalesce(v_status, '<null>') || ', not on_record -- the console cannot tell '
        || 'a removed member from one whose address was never held';
    assert v_email = 'c-gone@test.local', 'G: the read hid the address of a removed member';
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 4, 'G: the roster stopped listing the removed member (got ' || v_n || ' rows, expected 4)';

    perform public.reinstate_organisation_member(v_org, v_gone);
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_email = 'c-gone@test.local',
        'H: reinstatement re-read the address off the account -- the record is older than the removal and must '
        || 'survive it unchanged, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot', 'H: reinstatement rewrote the provenance';
    -- "no new date" is the third clause of this case's own header, and until now it
    -- was the one clause never asserted. Anchored, so a re-stamp cannot hide behind
    -- a frozen now().
    assert v_rec = v_anchor,
        'H: reinstatement stamped a NEW recorded date -- expected the anchored ' || v_anchor::text
        || ', got ' || coalesce(v_rec::text, '<null>')
        || '. The record is older than the removal and must survive it unchanged, date included.';
    -- Put it back before the closer's scenario reasons about addresses.
    update auth.users set email = 'c-gone@test.local' where id = v_gone;

    -- ---------------------------------------------------------------------
    -- I. Closing an account erases the address in EVERY Organisation.
    --    The ONLY eraser there is.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-closer@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    select i.invitation_id into v_token2
      from public.invite_organisation_members_by_email(
          v_org2, array['c-closer@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null and v_token2 is not null,
        'I: precondition — addressed invites for closer missing';
    perform pg_temp.become(v_closer);
    perform public.accept_organisation_invitation(v_token::text);
    perform public.accept_organisation_invitation(v_token2::text);
    select count(*) into v_n
      from public.organisation_membership m
     where m.account_id = v_closer and m.contact_email is not null;
    assert v_n = 2, 'I: precondition failed -- the closer holds ' || v_n || ' recorded addresses, expected 2';

    perform public.close_account();

    select count(*) into v_n
      from public.organisation_membership m
     where m.account_id = v_closer
       and (m.contact_email is not null
            or m.contact_email_provenance is not null
            or m.contact_email_recorded_at is not null);
    assert v_n = 0, 'I: closing the account left ' || v_n || ' addresses on record';

    select m.state, m.role into v_state, v_role
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_closer;
    assert v_state = 'active' and v_role = 'member',
        'I: closing the account rewrote the membership row -- belonging is the Organisation''s record';

    perform pg_temp.become(v_admin);
    select r.contact_email, r.contact_email_provenance, r.contact_email_recorded_at, r.contact_email_status
      into v_email, v_prov, v_rec, v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_closer;
    assert v_status = 'account_closed',
        'I: a closed account reads ' || coalesce(v_status, '<null>') || ', not account_closed';
    assert v_email is null and v_prov is null and v_rec is null,
        'I: the read emitted something for a closed account';

    -- ---------------------------------------------------------------------
    -- J. NEGATIVE CONTROLS -- the two CHECK constraints.
    --    Each asserts BOTH that the write was refused and that it was refused for
    --    the right reason. A refusal from an unrelated rule would otherwise read
    --    as a pass.
    -- ---------------------------------------------------------------------
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email = 'orphan@test.local'
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: an address with no provenance and no date was accepted';
    assert v_err like '%organisation_membership_contact_email_triple%',
        'J: the triple write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = v_unconf::text,   -- a raw UUID has no '@'
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: a raw account UUID was accepted as an address -- the auth_ref trap is open';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'J: the UUID write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = 'Mixed@Case.test',
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: an un-normalised address was accepted -- two spellings of one address can now coexist';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'J: the mixed-case write was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- ---------------------------------------------------------------------
    -- K. NEGATIVE CONTROLS -- the ratchet.
    --
    --    This is the part of the trigger that is NOT scaffolding from the erasure
    --    right that ADR-0057 §8 defers: it is what stops a future writer replacing
    --    a value an admin has already acted on, leaving a recorded_at describing a
    --    value that came from somewhere else.
    -- ---------------------------------------------------------------------
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email = 'edited-in-place@test.local'
         where organisation_id = v_org and account_id = v_gone;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'K: a recorded address was edited in place -- recorded_at now describes a different value';
    assert v_err like '%written once%',
        'K: the in-place edit was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- Rewriting the provenance in place is the same defect wearing the provenance
    -- column's clothes: 'confirmed' stops meaning anybody proved anything.
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_provenance = 'confirmed'
         where organisation_id = v_org and account_id = v_gone;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'K: a recorded provenance was rewritten in place -- ''confirmed'' no longer means anybody proved anything';
    assert v_err like '%written once%',
        'K: the provenance rewrite was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- MOVING THE DATE UNDER AN UNCHANGED ADDRESS IS THE THIRD FORM OF THE SAME
    -- DEFECT, and the guard did not cover it until this was written. An UPDATE
    -- touching only recorded_at cleared the all-three early-out, cleared both null
    -- branches, and reached the final IF with the two compared columns unchanged --
    -- so it was ACCEPTED, and the date could be moved to any value at all on a row
    -- already holding an address. Verified on staging before the fix: it moved to
    -- 2029 with no error.
    --
    -- It matters most on exactly the column the console asks an admin to trust. The
    -- shipped copy tells them to check the date before acting on the address, so a
    -- date that can be re-aged under a fixed address makes the one judgement the UI
    -- requests worthless. Erase-and-record-again remains the permitted route, and
    -- the two writes below assert it still works.
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_recorded_at = now() + interval '1000 days'
         where organisation_id = v_org and account_id = v_gone;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised,
        'K: the recorded date was MOVED under an unchanged address -- a stale snapshot can be re-aged '
        || 'into a fresh-looking one, and the console tells the admin to trust that date';
    assert v_err like '%written once%',
        'K: the date move was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- Erasure ALWAYS passes. If this raises, close_account cannot close.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_gone;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_email is null, 'K: the ratchet refused an ERASURE -- erasure is never refused';

    -- ...and recording again after an erasure is the permitted way to change a
    -- value. Without this the ratchet would be a one-way door on the column.
    update public.organisation_membership
       set contact_email             = 're-recorded@test.local',
           contact_email_provenance  = 'snapshot',
           contact_email_recorded_at = now()
     where organisation_id = v_org and account_id = v_gone;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_email = 're-recorded@test.local',
        'K: the ratchet refused a record after an erasure -- write-once became write-never';

    -- ---------------------------------------------------------------------
    -- L. ACL + STRUCTURE. The 0018/0032 grant-loss shape, and the tempting join.
    -- ---------------------------------------------------------------------
    assert not has_function_privilege('anon', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: anon can execute list_organisation_members after the 0112 drop + create';
    assert not has_function_privilege('public', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: PUBLIC can execute list_organisation_members after the 0112 drop + create';
    assert has_function_privilege('authenticated', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: authenticated LOST execute on list_organisation_members';
    assert not has_function_privilege('authenticated', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'L: the auth.users resolver is executable by a client role';
    assert not has_function_privilege('anon', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'L: the auth.users resolver is executable by anon';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'L: authenticated can select organisation_membership directly, addresses and all';
    assert pg_get_functiondef(to_regprocedure('public.list_organisation_members(uuid)'))
             not like '%auth.users%',
        'L: list_organisation_members now reads auth.users -- the snapshot must not be freshened on read';

    -- ---------------------------------------------------------------------
    -- M. THE ERASURE RIGHT IS OWED, NOT SHIPPED (ADR-0057 §8).
    --
    --    Asserted rather than assumed, because the first attempt at it landed
    --    broken: the restore path raised 42501 on exactly the caller it existed to
    --    serve -- somebody whose address could not be resolved, which is the state
    --    a member who has just erased theirs is in. If you are here because one of
    --    these failed, you are shipping the erasure right: go and read ADR-0057 §8,
    --    then delete the assertion you just broke.
    -- ---------------------------------------------------------------------
    assert to_regprocedure('public.forget_my_organisation_email(uuid)') is null,
        'M: forget_my_organisation_email exists. Read ADR-0057 section 8 before shipping it.';
    assert to_regprocedure('public.record_my_organisation_email(uuid)') is null,
        'M: record_my_organisation_email exists. Read ADR-0057 section 8 before shipping it.';
    assert not exists (
        select 1 from information_schema.columns
         where table_schema = 'public'
           and table_name   = 'organisation_membership'
           and column_name  = 'contact_email_forgotten_at'),
        'M: contact_email_forgotten_at exists. It records a member objection nothing can set. Read ADR-0057 section 8.';
end $$;

-- `raise notice` does not come back through the MCP relay, so an empty result
-- would be indistinguishable from a file that never ran.
select '0112 organisation member contact email: PASS' as verdict;

rollback;
