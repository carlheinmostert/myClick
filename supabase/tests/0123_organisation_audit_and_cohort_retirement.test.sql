-- 0123_organisation_audit_and_cohort_retirement.test.sql
--
-- Contract under test (A22 + A24, 2026-08-13):
--   A. create_organisation_invitation always raises with the retirement sentence.
--   B. list_organisation_invitations always raises with the retirement sentence.
--   C. A live unaddressed invitation is revoked by migration 0123's predicate
--      (simulated here by applying the same UPDATE).
--   D. invite_organisation_members_by_email writes ONE organisation-audience audit
--      row with counts, never an address. (A24 put that row in
--      organisation_audit_log; A41/0133 merged that table into public.audit_log and
--      dropped it, so the reads below are audit_log filtered by audience.)
--   E. set_organisation_member_licence writes organisation.licence_set and rolls
--      back if the audit insert cannot land (fail-loud).
--   F. list_organisation_audit_log is Seat-Admin only (stranger gets empty).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_member  uuid := gen_random_uuid();
    v_stranger uuid := gen_random_uuid();
    v_org     uuid;
    v_seat    uuid;
    v_raised  boolean;
    v_msg     text;
    v_n       int;
    v_action  text;
    v_detail  jsonb;
    v_cohort  uuid;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'a23-admin@test.local', now()),
        (v_member, 'a23-member@test.local', now()),
        (v_stranger, 'a23-stranger@test.local', now());
    perform pg_temp.become(v_admin); perform public.create_account('a23-admin@test.local');
    perform pg_temp.become(v_member); perform public.create_account('a23-member@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('a23-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('A23 School', 'billing@a23.test');
    perform public.sync_organisation_subscription(v_org, 'a23-sub', 2, 0, 'org', null);

    -- A. Cohort mint retired.
    v_raised := false; v_msg := null;
    begin
        perform public.create_organisation_invitation(
            v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'A: create_organisation_invitation should raise';
    assert v_msg like '%we do not want this function%',
        'A: retirement message missing: ' || coalesce(v_msg, '<null>');

    -- B. Cohort list retired.
    v_raised := false; v_msg := null;
    begin
        perform 1 from public.list_organisation_invitations(v_org);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'B: list_organisation_invitations should raise';
    assert v_msg like '%we do not want this function%',
        'B: retirement message missing: ' || coalesce(v_msg, '<null>');

    -- C. One-shot revoke predicate (same WHERE as migration 0123).
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', null, null)
    returning id into v_cohort;
    assert v_cohort is not null, 'C: precondition — cohort row missing';

    update public.organisation_invitation i
       set revoked_at = now()
     where i.addressee_email is null
       and i.revoked_at is null
       and i.expiry >= now()
       and (i.max_uses is null or i.used_count < i.max_uses)
       and i.id = v_cohort;

    assert exists (
        select 1 from public.organisation_invitation i
         where i.id = v_cohort and i.revoked_at is not null),
        'C: live unaddressed invitation was not revoked';

    -- D. Addressed invite audits counts, never emails.
    perform public.invite_organisation_members_by_email(
        v_org, array['a23-member@test.local'], 'member'::public.organisation_role,
        now() + interval '14 days');

    -- A41: one audit log. The audience predicate is what the Seat-Admin read applies,
    -- so the test asserts against the same rows the console actually gets.
    select a.action, a.detail into v_action, v_detail
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.members_invited'
     order by a.created_at desc
     limit 1;
    assert v_action = 'organisation.members_invited', 'D: invite did not write org audit';
    assert (v_detail->>'invited')::int = 1, 'D: invited count wrong';
    assert v_detail::text not like '%a23-member@test.local%',
        'D: org audit stored an invitee email';

    -- Admit member and allocate a seat; E checks licence_set audit.
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (v_org, v_member, 'member', 'active');
    -- Cancel the live invitation so it does not hold a seat.
    update public.organisation_invitation
       set revoked_at = now()
     where organisation_id = v_org and addressee_email = 'a23-member@test.local'
       and revoked_at is null;

    perform public.set_organisation_member_licence(v_org, v_member, 'photographer');
    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.licence_set'
       and a.detail->>'to' = 'photographer'
       and a.detail->>'account_id' = v_member::text;
    assert v_n = 1, 'E: licence allocate did not write organisation.licence_set, got ' || v_n;

    -- F. Stranger sees nothing; admin sees rows.
    perform pg_temp.become(v_stranger);
    select count(*) into v_n from public.list_organisation_audit_log(v_org);
    assert v_n = 0, 'F: a stranger saw organisation audit rows';
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_audit_log(v_org);
    assert v_n >= 2, 'F: admin should see invite + licence audit rows, got ' || v_n;
end;
$$;

rollback;
