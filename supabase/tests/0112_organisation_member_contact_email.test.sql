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
--   G. remove_organisation_member ERASES the address, leaves role/state/removed_at
--      alone, and the row still LISTS, reading 'none_recorded'.
--   H. reinstate_organisation_member re-records as 'snapshot', NEVER 'confirmed',
--      even when the row had been confirmed before the removal. A spent
--      confirmation is not resurrected.
--   I. close_account erases the address in EVERY Organisation, stamps the
--      member's objection, and the read reports 'account_closed' with a null
--      address — while the membership row, its role and its state are untouched.
--   J. forget_my_organisation_email erases and stamps, the status flips to
--      'forgotten_at_member_request', a second call does not move the stamp, and
--      a subsequent admin reinstatement does NOT re-record over the objection.
--   K. record_my_organisation_email clears the stamp and records 'snapshot',
--      touches only the caller's own rows, and is a no-op returning 0 when there
--      is nothing to do. Without it the objection is a one-way door and the
--      console copy promising an undo is a lie.
--   L. NEGATIVE CONTROLS on the three CHECKs. Each asserts the refusal AND that
--      the refusal names the right constraint, so a test cannot pass by being
--      refused for an unrelated reason.
--   M. NEGATIVE CONTROLS on the ratchet: 'snapshot' over 'confirmed' raises, an
--      in-place edit raises, clearing the stamp without recording raises, and
--      erasure always passes.
--   N. ACL + STRUCTURE. anon and PUBLIC cannot execute the widened read,
--      authenticated still can, the auth.users resolver is executable by no
--      client role, the table itself is still deny-all, and the read's shipped
--      definition does not mention auth.users.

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
    v_forget  uuid := gen_random_uuid();
    v_org     uuid;
    v_org2    uuid;
    v_token   text;
    v_token2  text;
    v_email   text;
    v_email2  text;
    v_prov    public.organisation_contact_provenance;
    v_status  text;
    v_rec     timestamptz;
    v_rec0    timestamptz;
    v_forgot  timestamptz;
    v_forgot0 timestamptz;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_removed timestamptz;
    v_joined  timestamptz;
    v_n       int;
    v_count   integer;
    v_raised  boolean;
    v_err     text;
begin
    -- Confirmed accounts. email_confirmed_at is what _organisation_contact_email
    -- gates on, so an unset one (v_unconf) is a genuinely different account, not a
    -- cosmetic difference.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,  'c-admin@test.local',  now()),
        (v_joiner, 'c-joiner@test.local', now()),
        (v_gone,   'c-gone@test.local',   now()),
        (v_closer, 'c-closer@test.local', now()),
        (v_forget, 'c-forget@test.local', now());
    insert into auth.users (id, email) values (v_unconf, 'c-unconf@test.local');

    perform pg_temp.become(v_admin);  perform public.create_account('c-admin@test.local');
    perform pg_temp.become(v_joiner); perform public.create_account('c-joiner@test.local');
    perform pg_temp.become(v_unconf); perform public.create_account('c-unconf@test.local');
    perform pg_temp.become(v_gone);   perform public.create_account('c-gone@test.local');
    perform pg_temp.become(v_closer); perform public.create_account('c-closer@test.local');
    perform pg_temp.become(v_forget); perform public.create_account('c-forget@test.local');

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

    -- Unlimited-use cohort links: the shipped join path, and the only one there is.
    v_token  := public.create_organisation_invitation(
        v_org,  'member'::public.organisation_role, now() + interval '7 days', null);
    v_token2 := public.create_organisation_invitation(
        v_org2, 'member'::public.organisation_role, now() + interval '7 days', null);

    -- ---------------------------------------------------------------------
    -- A. Accepting records a confirmed address as a SNAPSHOT.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_joiner);
    perform public.accept_organisation_invitation(v_token);

    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'A: accept did not record the address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot',
        'A: accept recorded provenance ' || coalesce(v_prov::text, '<null>') || ', not snapshot';
    assert v_rec is not null, 'A: accept recorded no date';

    -- ---------------------------------------------------------------------
    -- B. It does not follow a later change to the account.
    -- ---------------------------------------------------------------------
    update auth.users set email = 'c-joiner-moved@test.local' where id = v_joiner;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'B: the recorded address followed a change to auth.users -- it is meant to be a snapshot, got '
        || coalesce(v_email, '<null>');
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
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_unconf);
    perform public.accept_organisation_invitation(v_token);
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
    assert v_prov = 'snapshot',   'E: the read did not return the provenance';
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
    -- G. Removal erases the address and keeps the row.
    -- H. Reinstatement re-records as snapshot, never confirmed.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_gone);
    perform public.accept_organisation_invitation(v_token);

    -- Promote the recorded snapshot to 'confirmed' by hand: nothing writes that
    -- value yet (invite-by-email is owed), and H is meaningless without a row that
    -- once carried it. The ratchet permits this — same address, snapshot -> confirmed.
    update public.organisation_membership
       set contact_email_provenance = 'confirmed'
     where organisation_id = v_org and account_id = v_gone;

    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_gone);

    select m.state, m.role, m.removed_at, m.contact_email,
           m.contact_email_provenance, m.contact_email_recorded_at, m.contact_email_forgotten_at
      into v_state, v_role, v_removed, v_email, v_prov, v_rec, v_forgot
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_state = 'removed',   'G: removal did not stamp the state';
    assert v_removed is not null, 'G: removal did not stamp removed_at';
    assert v_role = 'member',     'G: removal rewrote the role';
    assert v_email is null,
        'G: the Organisation kept the address of somebody it ejected: ' || coalesce(v_email, '');
    assert v_prov is null and v_rec is null, 'G: removal left half a record behind';
    assert v_forgot is null,
        'G: removal stamped the MEMBER''s objection -- that stamp belongs to the data subject, not to the Organisation';

    select r.contact_email_status into v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_gone;
    assert v_status = 'none_recorded',
        'G: a removed member reads ' || coalesce(v_status, '<null>') || ', not none_recorded';
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 4, 'G: the roster stopped listing the removed member (got ' || v_n || ' rows, expected 4)';

    perform public.reinstate_organisation_member(v_org, v_gone);
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_email = 'c-gone@test.local',
        'H: reinstatement did not re-record the address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot',
        'H: reinstatement resurrected a SPENT confirmation (provenance ' || coalesce(v_prov::text, '<null>') || ')';
    assert v_rec is not null, 'H: reinstatement recorded no date';

    -- ---------------------------------------------------------------------
    -- I. Closing an account erases the address in EVERY Organisation.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_closer);
    perform public.accept_organisation_invitation(v_token);
    perform public.accept_organisation_invitation(v_token2);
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
    select count(*) into v_n
      from public.organisation_membership m
     where m.account_id = v_closer and m.contact_email_forgotten_at is not null;
    assert v_n = 2, 'I: closing the account stamped ' || v_n || ' objections, expected 2';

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
    -- J. The member's own erasure right, and that it BINDS.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_forget);
    perform public.accept_organisation_invitation(v_token);
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_forget;
    assert v_email = 'c-forget@test.local', 'J: precondition failed -- no address to forget';

    v_count := public.forget_my_organisation_email(v_org);
    assert v_count = 1, 'J: forget reported ' || v_count || ' Organisations changed, expected 1';
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at,
           m.contact_email_forgotten_at
      into v_email, v_prov, v_rec, v_forgot0
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_forget;
    assert v_email is null and v_prov is null and v_rec is null, 'J: forget did not erase the record';
    assert v_forgot0 is not null, 'J: forget did not stamp the objection';

    perform pg_temp.become(v_admin);
    select r.contact_email_status into v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_forget;
    assert v_status = 'forgotten_at_member_request',
        'J: a forgotten address reads ' || coalesce(v_status, '<null>') || ', not forgotten_at_member_request';

    perform pg_temp.become(v_forget);
    v_count := public.forget_my_organisation_email(v_org);
    assert v_count = 0, 'J: a second forget reported ' || v_count || ' changed, expected 0';
    select m.contact_email_forgotten_at into v_forgot
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_forget;
    assert v_forgot = v_forgot0, 'J: a second forget moved the date of the FIRST objection';

    -- And the objection survives the Organisation's own writers. Removal erases
    -- again (a no-op here) and reinstatement must NOT record over the stamp.
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_forget);
    perform public.reinstate_organisation_member(v_org, v_forget);
    select m.contact_email, m.contact_email_forgotten_at, m.state
      into v_email, v_forgot, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_forget;
    assert v_state = 'active', 'J: precondition failed -- the reinstatement did not land';
    assert v_email is null,
        'J: an admin reinstatement recorded over a standing objection: ' || coalesce(v_email, '');
    assert v_forgot = v_forgot0, 'J: the Organisation''s own writers moved the member''s objection';

    -- ---------------------------------------------------------------------
    -- K. The way back, and that only the caller walks it.
    -- ---------------------------------------------------------------------
    select m.contact_email_recorded_at into v_rec0
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_admin;

    perform pg_temp.become(v_forget);
    v_count := public.record_my_organisation_email(null);   -- every Organisation they are in
    assert v_count = 1, 'K: record reported ' || v_count || ' Organisations changed, expected 1';
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at,
           m.contact_email_forgotten_at
      into v_email, v_prov, v_rec, v_forgot
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_forget;
    assert v_email = 'c-forget@test.local',
        'K: record did not put the address back, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot',
        'K: re-consenting recorded ' || coalesce(v_prov::text, '<null>') || ' -- it is not proof of control';
    assert v_rec is not null,   'K: record wrote no date';
    assert v_forgot is null,    'K: record did not clear the objection it was written to clear';

    v_count := public.record_my_organisation_email(null);
    assert v_count = 0, 'K: a second record reported ' || v_count || ' changed, expected 0';

    select m.contact_email_recorded_at into v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_rec = v_rec0, 'K: record_my_organisation_email touched somebody else''s row';

    -- ---------------------------------------------------------------------
    -- L. NEGATIVE CONTROLS -- the three CHECK constraints.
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
    assert v_raised, 'L: an address with no provenance and no date was accepted';
    assert v_err like '%organisation_membership_contact_email_triple%',
        'L: the triple write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = v_unconf::text,   -- a raw UUID has no '@'
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'L: a raw account UUID was accepted as an address -- the auth_ref trap is open';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'L: the UUID write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = 'Mixed@Case.test',
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'L: an un-normalised address was accepted -- two spellings of one address can now coexist';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'L: the mixed-case write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email              = 'both@test.local',
               contact_email_provenance   = 'snapshot',
               contact_email_recorded_at  = now(),
               contact_email_forgotten_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'L: an address and a standing objection were accepted on one row';
    assert v_err like '%organisation_membership_contact_email_not_while_forgotten%',
        'L: the address-over-objection write was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- ---------------------------------------------------------------------
    -- M. NEGATIVE CONTROLS -- the ratchet.
    -- ---------------------------------------------------------------------
    -- Set up a CONFIRMED row to ratchet against. v_gone currently holds a
    -- snapshot; promote it in place (permitted: same address, upgrade).
    update public.organisation_membership
       set contact_email_provenance = 'confirmed'
     where organisation_id = v_org and account_id = v_gone;

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_provenance = 'snapshot'
         where organisation_id = v_org and account_id = v_gone;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'M: a CONFIRMED address was downgraded by one read off the account';
    assert v_err like '%not overwritable by one read off the account%',
        'M: the downgrade was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email = 'edited-in-place@test.local'
         where organisation_id = v_org and account_id = v_gone;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'M: a recorded address was edited in place -- recorded_at now describes a different value';
    assert v_err like '%written once%',
        'M: the in-place edit was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- Erasure ALWAYS passes. If this raises, close_account cannot close.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_gone;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_email is null, 'M: the ratchet refused an ERASURE -- erasure is never refused';

    -- ...but an erasure may not withdraw the member's objection. v_closer's rows
    -- carry a stamp and no address, which is exactly that shape.
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_forgotten_at = null
         where organisation_id = v_org and account_id = v_closer;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'M: the member''s objection was withdrawn without recording an address';
    assert v_err like '%cleared only by recording an address%',
        'M: the stamp-clearing was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- ---------------------------------------------------------------------
    -- N. ACL + STRUCTURE. The 0018/0032 grant-loss shape, and the tempting join.
    -- ---------------------------------------------------------------------
    assert not has_function_privilege('anon', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'N: anon can execute list_organisation_members after the 0112 drop + create';
    assert not has_function_privilege('public', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'N: PUBLIC can execute list_organisation_members after the 0112 drop + create';
    assert has_function_privilege('authenticated', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'N: authenticated LOST execute on list_organisation_members';
    assert not has_function_privilege('authenticated', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'N: the auth.users resolver is executable by a client role';
    assert not has_function_privilege('anon', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'N: the auth.users resolver is executable by anon';
    assert not has_function_privilege('anon', 'public.forget_my_organisation_email(uuid)', 'EXECUTE'),
        'N: anon can execute forget_my_organisation_email';
    assert not has_function_privilege('anon', 'public.record_my_organisation_email(uuid)', 'EXECUTE'),
        'N: anon can execute record_my_organisation_email';
    assert has_function_privilege('authenticated', 'public.forget_my_organisation_email(uuid)', 'EXECUTE'),
        'N: authenticated cannot exercise its own erasure right';
    assert has_function_privilege('authenticated', 'public.record_my_organisation_email(uuid)', 'EXECUTE'),
        'N: authenticated cannot undo its own objection';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'N: authenticated can select organisation_membership directly, addresses and all';
    assert pg_get_functiondef(to_regprocedure('public.list_organisation_members(uuid)'))
             not like '%auth.users%',
        'N: list_organisation_members now reads auth.users -- the snapshot must not be freshened on read';
end $$;

-- `raise notice` does not come back through the MCP relay, so an empty result
-- would be indistinguishable from a file that never ran.
select '0112 organisation member contact email: PASS' as verdict;

rollback;
