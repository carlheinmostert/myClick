-- _organisation_audit_names_people.test.sql
--
-- A66. NO MIGRATION, so no ordinal: this pins ONE canonical function file
-- (list_organisation_audit_rows), and function bodies are not migration work (ADR-0050).
-- Named like _member_joined_reaches_the_school.test.sql for the same reason.
--
-- WHAT THIS FILE IS FOR. The Audit log room printed a raw account uuid wherever it had to
-- name somebody. There are no display names in this console -- the ADDRESS is the person
-- -- so an entry naming an account said nothing a human could read. Only a removal was
-- ever different, because remove_organisation_member stores the address on its own row.
--
-- list_organisation_audit_rows resolves the ACTOR and the SUBJECT of every row, server
-- side, from the address THIS Organisation has on record. This file pins the resolution,
-- and pins the three ways it could quietly go wrong: reading the address out of the auth
-- layer (which is not the Organisation's to read), showing an address the account holder
-- has had erased, and collapsing the states where there is no address into one phrase.
--
-- Contract under test:
--   A. A live member is named by the address on record -- as the subject AND as the actor.
--   B. A removed member is named by the address the removal row captured at write time,
--      even though the membership row it used to be resolved from is gone.
--   C. That capture is the FIRST rung and not a fallback: the same removed person's own
--      JOIN row, which captured nothing, reads 'no_longer_on_record'.
--   D. A closed account says so. close_account destroyed the address on purpose, and that
--      is a fact worth a school knowing rather than an absence to paper over.
--   E. A member still on the roster with nothing recorded is 'none_recorded' -- neither
--      closed nor gone.
--   F. THE THREE NON-ADDRESS WORDS ARE THREE. One phrase for all of them would tell a
--      school its records had been lost when in fact somebody had left.
--   G. A row that names nobody carries a null subject, not an unresolved one.
--   H. NOTHING IN THE RESULT IS EVER A UUID where a person's name belongs.
--   I. The address comes from organisation_membership, NEVER from auth.users. Proven both
--      ways: the body reads no auth relation, and a member whose auth address is present
--      and confirmed still reads 'none_recorded' once the Organisation's record is erased.
--   J. It is the same SET as list_organisation_audit_log, only wider. Resolving people is
--      not licence to change which rows a school can see.
--   K. Seat-Admin only -- a stranger gets an empty result, not an error.
--   L. The EXECUTE posture is authenticated-only. A new function starts at Postgres's
--      default of EXECUTE TO PUBLIC, so the revoke in the file is load-bearing.
--   M. A removed member who then closes their account keeps their name on the removal row
--      and loses it everywhere else -- the one case where the captured copy and the
--      closed-account rule point different ways, and the order that settles it.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.become_operator() returns void
language sql as $$
    select set_config('request.jwt.claim.sub', '', true);
    select set_config('request.jwt.claims', '', true);
$$;

create or replace function pg_temp.join_as(p_org uuid, p_account uuid, p_email text)
returns void
language plpgsql as $$
declare
    v_admin uuid := current_setting('request.jwt.claim.sub', true)::uuid;
    v_token text;
begin
    select i.invitation_id::text into v_token
      from public.invite_organisation_members_by_email(
          p_org, array[p_email], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    if v_token is null then
        raise exception 'join_as: invite of % failed', p_email;
    end if;

    perform pg_temp.become(p_account);
    perform public.accept_organisation_invitation(v_token);
    perform pg_temp.become(v_admin);
end;
$$;

do $$
declare
    -- The Seat-Admin. Every invitation is theirs, so they are the actor on the
    -- members_invited and member_removed rows.
    v_admin    uuid := gen_random_uuid();
    -- A live member with an address on record.
    v_member   uuid := gen_random_uuid();
    -- A live member whose Organisation-held address has been erased. Their auth address
    -- is confirmed and present throughout -- that is the whole point of them.
    v_bare     uuid := gen_random_uuid();
    -- Removed. Their removal row captures the address; their join row captured nothing.
    v_removed  uuid := gen_random_uuid();
    -- Closed their own account.
    v_closed   uuid := gen_random_uuid();
    v_stranger uuid := gen_random_uuid();

    v_org      uuid;
    v_n        int;
    v_addr     text;
    v_status   text;
    v_status2  text;
    v_acct     uuid;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'am-admin@test.local',    now()),
        (v_member,   'am-member@test.local',   now()),
        (v_bare,     'am-bare@test.local',     now()),
        (v_removed,  'am-removed@test.local',  now()),
        (v_closed,   'am-closed@test.local',   now()),
        (v_stranger, 'am-stranger@test.local', now());

    perform pg_temp.become(v_admin);    perform public.create_account('am-admin@test.local');
    perform pg_temp.become(v_member);   perform public.create_account('am-member@test.local');
    perform pg_temp.become(v_bare);     perform public.create_account('am-bare@test.local');
    perform pg_temp.become(v_removed);  perform public.create_account('am-removed@test.local');
    perform pg_temp.become(v_closed);   perform public.create_account('am-closed@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('am-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Audit Names School', 'billing@an.test');

    -- Four joins. Each writes an organisation.member_joined row whose ACTOR and SUBJECT
    -- are both the joiner, which is why one join covers both halves of the resolution.
    perform pg_temp.join_as(v_org, v_member,  'am-member@test.local');
    perform pg_temp.join_as(v_org, v_bare,    'am-bare@test.local');
    perform pg_temp.join_as(v_org, v_removed, 'am-removed@test.local');
    perform pg_temp.join_as(v_org, v_closed,  'am-closed@test.local');

    -- The three states that are not an address, each made the way the product makes it.
    --
    -- ERASED BUT STILL A MEMBER. There is no RPC for this on purpose -- close_account is
    -- the only eraser in the transactional environment (ADR-0057) and it also stamps
    -- closed_at, which is the OTHER state. Written directly so the two can be told apart.
    -- All three columns go together: the ratchet permits erasure and the table CHECK
    -- requires the triple.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_bare;

    perform public.remove_organisation_member(v_org, v_removed);

    perform pg_temp.become(v_closed);
    perform public.close_account();
    perform pg_temp.become(v_admin);

    -- =====================================================================
    -- A. A LIVE MEMBER IS NAMED, AS THE SUBJECT AND AS THE ACTOR.
    -- =====================================================================
    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.subject_account_id = v_member;
    assert v_addr = 'am-member@test.local',
        'A: the subject of a join resolves to ' || coalesce(v_addr, '<null>')
        || ', not the address on record';
    assert v_status = 'on_record', 'A: subject status is ' || coalesce(v_status, '<null>');

    select r.actor_address, r.actor_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.actor_id = v_member;
    assert v_addr = 'am-member@test.local',
        'A: the ACTOR of a row is not resolved, got ' || coalesce(v_addr, '<null>')
        || '. A log that names the subject and not the actor answers what happened to '
        || 'whom and not who did it.';
    assert v_status = 'on_record', 'A: actor status is ' || coalesce(v_status, '<null>');

    -- =====================================================================
    -- B. A REMOVED MEMBER IS NAMED BY THE ADDRESS THE ROW CAPTURED.
    --
    --    The membership row is DELETED (ADR-0059), so there is nothing live to resolve
    --    against. remove_organisation_member writes the address for exactly this reason
    --    and is the ONE writer permitted to.
    -- =====================================================================
    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_removed'
       and r.subject_account_id = v_removed;
    assert v_addr = 'am-removed@test.local',
        'B: a removal cannot name who it was about, got ' || coalesce(v_addr, '<null>');
    assert v_status = 'on_record', 'B: removal subject status is ' || coalesce(v_status, '<null>');

    assert not exists (
        select 1 from public.organisation_membership m
         where m.organisation_id = v_org and m.account_id = v_removed),
        'B: the membership row survived the removal, so B proves nothing';

    -- =====================================================================
    -- C. THE CAPTURED COPY IS THE FIRST RUNG, NOT A FALLBACK.
    --
    --    The same person's JOIN row captured no address, and their membership is gone.
    --    It must NOT borrow the address from the removal row -- an audit row records what
    --    was true at the time, and one that reaches sideways into another row has started
    --    changing its mind again.
    -- =====================================================================
    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.subject_account_id = v_removed;
    assert v_addr is null,
        'C: a row that stored no address produced one anyway: ' || coalesce(v_addr, '<null>');
    assert v_status = 'no_longer_on_record',
        'C: a departed member with nothing captured reads ' || coalesce(v_status, '<null>');

    select r.actor_address_status into v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.actor_id = v_removed;
    assert v_status = 'no_longer_on_record',
        'C: the actor half disagrees with the subject half: ' || coalesce(v_status, '<null>');

    -- =====================================================================
    -- D. A CLOSED ACCOUNT SAYS SO, AND HANDS BACK NO ADDRESS.
    -- =====================================================================
    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.subject_account_id = v_closed;
    assert v_addr is null,
        'D: a closed account still shows an address (' || coalesce(v_addr, '<null>')
        || '). close_account erased it deliberately and no read may resurrect it.';
    assert v_status = 'account_closed',
        'D: a closed account reads ' || coalesce(v_status, '<null>');

    -- =====================================================================
    -- E. STILL A MEMBER, NOTHING RECORDED. NEITHER CLOSED NOR GONE.
    -- =====================================================================
    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.subject_account_id = v_bare;
    assert v_addr is null, 'E: a member with nothing recorded produced an address';
    assert v_status = 'none_recorded',
        'E: a member still on the roster with no address reads '
        || coalesce(v_status, '<null>');

    assert exists (
        select 1 from public.organisation_membership m
         where m.organisation_id = v_org and m.account_id = v_bare),
        'E: the bare member left the roster, so E is testing the wrong thing';

    -- =====================================================================
    -- F. THE THREE NON-ADDRESS WORDS ARE THREE.
    --
    --    Asserted as a SET rather than one by one: the failure this guards against is a
    --    later simplification that maps two of them onto one sentence, and that failure
    --    is invisible to three separate equality checks written today.
    -- =====================================================================
    select count(distinct r.subject_address_status) into v_n
      from public.list_organisation_audit_rows(v_org) r
     where r.subject_address_status is not null
       and r.subject_address is null;
    assert v_n = 3,
        'F: the states with no address collapsed to ' || v_n || ' word(s). A closed account '
        || 'is something the person chose, a member with nothing recorded is an ordinary '
        || 'state, and a vanished membership is a question we cannot answer.';

    -- =====================================================================
    -- G. A ROW THAT NAMES NOBODY IS NOT A ROW WE FAILED TO RESOLVE.
    -- =====================================================================
    select r.subject_account_id, r.subject_address_status into v_acct, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.members_invited'
     limit 1;
    assert v_acct is null,   'G: an invite batch named a subject account';
    assert v_status is null,
        'G: a row with no subject carries the status ' || coalesce(v_status, '<null>')
        || '; a null id must mean nobody, not somebody unresolved';

    -- =====================================================================
    -- H. NOTHING WHERE A PERSON'S NAME BELONGS IS EVER A UUID.
    --
    --    The whole reason this function exists. Asserted across the entire result rather
    --    than on the rows the cases above happen to look at.
    -- =====================================================================
    select count(*) into v_n
      from public.list_organisation_audit_rows(v_org) r
     where coalesce(r.actor_address, '')   ~* '^[0-9a-f]{8}-[0-9a-f]{4}-'
        or coalesce(r.subject_address, '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-';
    assert v_n = 0, 'H: ' || v_n || ' row(s) resolved a person to a uuid';

    -- =====================================================================
    -- I. THE ADDRESS IS THE ORGANISATION'S RECORD, NEVER auth.users.
    --
    --    Two proofs, because either alone is weak. The body may not read the auth layer
    --    at all -- that is the invariant _organisation_contact_email's header states for
    --    the whole Organisation READ surface. And the bare member is the behavioural
    --    proof: their auth address is present and confirmed this whole time, and once the
    --    Organisation's own record is erased they stop being nameable. A function that
    --    reached into auth.users would still be printing am-bare@test.local.
    -- =====================================================================
    assert not exists (
        select 1 from pg_proc p
          join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'
           and p.proname = 'list_organisation_audit_rows'
           and p.prosrc ~* 'auth\.'),
        'I: the Organisation audit read touches the auth layer. It is not the '
        || 'Organisation''s to read; _organisation_contact_email is the one door and it is '
        || 'a write-side helper.';

    assert exists (
        select 1 from auth.users u
         where u.id = v_bare
           and u.email = 'am-bare@test.local'
           and u.email_confirmed_at is not null),
        'I: the bare member''s auth address is gone, so the behavioural half proves nothing';

    select count(*) into v_n
      from public.list_organisation_audit_rows(v_org) r
     where coalesce(r.actor_address, '')   = 'am-bare@test.local'
        or coalesce(r.subject_address, '') = 'am-bare@test.local';
    assert v_n = 0,
        'I: ' || v_n || ' row(s) named the bare member by an address only the auth layer '
        || 'still holds';

    -- =====================================================================
    -- J. THE SAME SET AS list_organisation_audit_log, ONLY WIDER.
    -- =====================================================================
    select count(*) into v_n from public.list_organisation_audit_rows(v_org);
    assert v_n = (select count(*) from public.list_organisation_audit_log(v_org)),
        'J: the two reads disagree about which rows this Organisation may see. Resolving '
        || 'people is not licence to change the audience.';
    assert v_n > 0, 'J: both reads returned nothing, so J compares two empties';

    -- =====================================================================
    -- K. SEAT-ADMIN ONLY. A STRANGER GETS EMPTY, NOT AN ERROR.
    -- =====================================================================
    perform pg_temp.become(v_stranger);
    select count(*) into v_n from public.list_organisation_audit_rows(v_org);
    assert v_n = 0, 'K: a stranger read ' || v_n || ' of this Organisation''s audit rows';

    -- A plain member is not a Seat-Admin either.
    perform pg_temp.become(v_member);
    select count(*) into v_n from public.list_organisation_audit_rows(v_org);
    assert v_n = 0, 'K: a plain member read ' || v_n || ' audit rows';

    -- =====================================================================
    -- L. EXECUTE POSTURE. A NEW FUNCTION STARTS AT EXECUTE TO PUBLIC.
    -- =====================================================================
    assert has_function_privilege('authenticated',
        'public.list_organisation_audit_rows(uuid)', 'EXECUTE'),
        'L: authenticated cannot execute list_organisation_audit_rows';
    assert not has_function_privilege('anon',
        'public.list_organisation_audit_rows(uuid)', 'EXECUTE'),
        'L: anon can execute list_organisation_audit_rows -- the revoke in the canonical '
        || 'file is the only thing standing between a new function and Postgres''s default '
        || 'of EXECUTE TO PUBLIC';

    -- =====================================================================
    -- M. THE ONE CASE WHERE THE TWO RULES POINT DIFFERENT WAYS, AND IT IS SETTLED.
    --
    --    The removed member now closes their account. close_account clears the
    --    TRANSACTIONAL environment; the audit environment is retained for child-safety
    --    traceability and is expressly NOT reached (ADR-0057 s8, amended 2026-08-17), so
    --    the address on their removal row survives and the row still names them. Their
    --    JOIN row, which captured nothing, flips from 'no_longer_on_record' to
    --    'account_closed' -- the read has a new fact about them and says so.
    --
    --    Run LAST on purpose: cases B and C above assert the same two rows in the state
    --    before this, so the pair together show these are two states and not one.
    -- =====================================================================
    perform pg_temp.become(v_removed);
    perform public.close_account();
    perform pg_temp.become(v_admin);

    select r.subject_address, r.subject_address_status into v_addr, v_status
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_removed'
       and r.subject_account_id = v_removed;
    assert v_addr = 'am-removed@test.local',
        'M: closing an account silently emptied a retained audit row, got '
        || coalesce(v_addr, '<null>') || '. The audit environment is retained and the row '
        || 'records what was true at the time.';
    assert v_status = 'on_record', 'M: removal row status became ' || coalesce(v_status, '<null>');

    select r.subject_address, r.subject_address_status into v_addr, v_status2
      from public.list_organisation_audit_rows(v_org) r
     where r.action = 'organisation.member_joined'
       and r.subject_account_id = v_removed;
    assert v_addr is null, 'M: the join row produced an address for a closed account';
    assert v_status2 = 'account_closed',
        'M: a row with nothing captured, about a closed account, reads '
        || coalesce(v_status2, '<null>') || ' rather than account_closed';
    assert v_status <> v_status2,
        'M: the captured row and the uncaptured row about the SAME person now say the same '
        || 'thing, so the ladder is not consulting the captured copy first';
end;
$$;

rollback;
