-- 0124_organisation_licence_overlap.test.sql
--
-- A21 (founder decision 2026-08-13). Organisation licence overlap guard.
--
-- Contract under test:
--   A. Assigning an Organisation photographer seat DROPS any Organisation
--      streaming seat on that account immediately (same org), with an honest
--      organisation-audience audit row, and receive still admits via photographer.
--      (That row was written to organisation_audit_log when this test was authored;
--      A41/0133 merged that table into public.audit_log and dropped it, so the reads
--      below are audit_log filtered by audience.)
--   B. Cross-Organisation: Org B photographer assign drops Org A's streaming seat;
--      Org A still gets the supersession audit row.
--   C. sponsor_stream_seat REFUSES when the account already holds a paid
--      photographer seat — "sending and receiving rights", never naming an
--      Organisation.
--   D. 0124's unique index is the storage half: a direct write cannot leave both.
--   E. Self-funded / Apple streaming (organisation_id null) survives an
--      Organisation photographer assign (ADR-0055 §2.4).
--   F. Sponsorship-withdrawn notice is NOT enqueued on the A21 drop path.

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
    values (p_org, p_account, 'member', 'active')
    on conflict do nothing;
end;
$$;

do $$
declare
    v_admin_a uuid := gen_random_uuid();
    v_admin_b uuid := gen_random_uuid();
    v_member  uuid := gen_random_uuid();
    v_payer   uuid := gen_random_uuid();
    v_org_a   uuid;
    v_org_b   uuid;
    v_org_e   uuid;
    v_stream  uuid;
    v_photo   uuid;
    v_photo_b uuid;
    v_assg    uuid;
    v_n       int;
    v_msg     text;
    v_raised  boolean;
    v_notices int;
    v_status  text;
    v_source  text;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin_a, 'a21-admin-a@test.local', now()),
        (v_admin_b, 'a21-admin-b@test.local', now()),
        (v_member,  'a21-member@test.local',  now()),
        (v_payer,   'a21-payer@test.local',   now());
    perform pg_temp.become(v_admin_a); perform public.create_account('a21-admin-a@test.local');
    perform pg_temp.become(v_admin_b); perform public.create_account('a21-admin-b@test.local');
    perform pg_temp.become(v_member);  perform public.create_account('a21-member@test.local');
    perform pg_temp.become(v_payer);   perform public.create_account('a21-payer@test.local');

    perform pg_temp.become(v_admin_a);
    v_org_a := public.create_organisation('A21 School A', 'billing-a@a21.test');
    perform public.sync_organisation_subscription(
        v_org_a, 'a21-a-sub', 2, 2, 'school', now() + interval '30 days');

    perform pg_temp.become(v_admin_b);
    v_org_b := public.create_organisation('A21 School B', 'billing-b@a21.test');
    perform public.sync_organisation_subscription(
        v_org_b, 'a21-b-sub', 2, 2, 'school', now() + interval '30 days');

    perform pg_temp.become(v_admin_a);
    perform pg_temp.admit_org_member(v_org_a, v_member);
    perform pg_temp.become(v_admin_b);
    perform pg_temp.admit_org_member(v_org_b, v_member);

    -- ==================================================================
    -- A. Same-org: streaming then photographer drops streaming.
    -- ==================================================================
    perform pg_temp.become(v_admin_a);
    select l.id into v_stream from public.licence l
     where l.organisation_id = v_org_a and l.product = 'streaming' and l.assignee_id is null
     limit 1;
    perform public.sponsor_stream_seat(v_stream, v_member);

    select count(*) into v_notices
      from public.account_notice_delivery d
     where d.target_account_id = v_member and d.kind = 'sponsorship-withdrawn';

    perform public.set_organisation_member_licence(v_org_a, v_member, 'photographer');

    select l.assignee_id into v_assg from public.licence l where l.id = v_stream;
    assert v_assg is null, 'A: Organisation streaming seat was not dropped when photographer was assigned';

    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org_a and l.assignee_id = v_member and l.product = 'photographer';
    assert v_n = 1, 'A: photographer seat was not assigned, count=' || v_n;

    assert public._stream_entitlement_admits(v_member),
        'A: receive no longer admits after photographer assign';

    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org_a
       and a.audience = 'organisation'
       and a.action = 'organisation.streaming_superseded_by_photographer'
       and a.detail->>'account_id' = v_member::text;
    assert v_n >= 1, 'A: no streaming_superseded_by_photographer audit on org A';

    select count(*) into v_n
      from public.account_notice_delivery d
     where d.target_account_id = v_member and d.kind = 'sponsorship-withdrawn';
    assert v_n = v_notices,
        'F: A21 photographer upgrade enqueued a sponsorship-withdrawn notice';

    -- ==================================================================
    -- C. Refuse streaming onto a photographer (readable, no org name).
    -- ==================================================================
    select l.id into v_stream from public.licence l
     where l.organisation_id = v_org_a and l.product = 'streaming' and l.assignee_id is null
     limit 1;
    v_raised := false;
    v_msg := null;
    begin
        perform public.sponsor_stream_seat(v_stream, v_member);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised, 'C: streaming was assigned to a photographer holder';
    assert v_msg ~* 'sending and receiving rights',
        'C: refusal did not say sending and receiving rights: ' || coalesce(v_msg, '<null>');
    assert v_msg !~* 'organisation',
        'C: refusal named an Organisation: ' || v_msg;

    -- ==================================================================
    -- B. Cross-org: Org B photographer drops Org A's streaming.
    -- ==================================================================
    perform public.set_organisation_member_licence(v_org_a, v_member, null);
    -- Also clear Org B photographer from the refuse path above if any.
    perform pg_temp.become(v_admin_b);
    perform public.set_organisation_member_licence(v_org_b, v_member, null);

    perform pg_temp.become(v_admin_a);
    perform public.sponsor_stream_seat(v_stream, v_member);

    perform pg_temp.become(v_admin_b);
    select l.id into v_photo_b from public.licence l
     where l.organisation_id = v_org_b and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    perform public.assign_licence(v_photo_b, v_member);

    select l.assignee_id into v_assg from public.licence l where l.id = v_stream;
    assert v_assg is null, 'B: Org A streaming seat survived Org B photographer assign';

    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org_a
       and a.audience = 'organisation'
       and a.action = 'organisation.streaming_superseded_by_photographer'
       and a.detail->>'licence_id' = v_stream::text;
    assert v_n >= 1, 'B: Org A did not get a supersession audit for its dropped streaming seat';

    assert public._stream_entitlement_admits(v_member),
        'B: receive no longer admits after cross-org photographer assign';

    -- ==================================================================
    -- D. Index refuses a direct dual write.
    -- ==================================================================
    assert exists (select 1 from pg_indexes
                    where schemaname = 'public'
                      and indexname = 'licence_one_paid_organisation_seat_per_assignee'),
        'D: 0124 index missing';

    perform pg_temp.become(v_admin_b);
    perform public.set_organisation_member_licence(v_org_b, v_member, null);

    perform pg_temp.become(v_admin_a);
    perform public.sponsor_stream_seat(v_stream, v_member);
    select l.id into v_photo from public.licence l
     where l.organisation_id = v_org_a and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    v_raised := false;
    v_msg := null;
    begin
        update public.licence set assignee_id = v_member where id = v_photo;
    exception when unique_violation then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised, 'D: direct write allowed photographer + streaming on one account';
    assert v_msg ~ 'licence_one_paid_organisation_seat_per_assignee',
        'D: refusal was not on the A21 index: ' || coalesce(v_msg, '<null>');

    -- ==================================================================
    -- E. Self-funded streaming survives Organisation photographer.
    -- ==================================================================
    update public.licence set assignee_id = null where id = v_stream;
    perform public._release_sponsored_receive(v_stream, v_member);

    perform pg_temp.become(v_admin_a);
    v_org_e := public.create_organisation('A21 School E', 'billing-e@a21.test');
    perform public.sync_organisation_subscription(
        v_org_e, 'a21-e-sub', 1, 0, 'school', now() + interval '30 days');
    perform pg_temp.admit_org_member(v_org_e, v_payer);

    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'web'::public.subscription_provider, 'a21-self-sub', 'pro', now() + interval '30 days', null);

    perform pg_temp.become(v_admin_a);
    select l.id into v_photo from public.licence l
     where l.organisation_id = v_org_e and l.product = 'photographer' and l.assignee_id is null
     limit 1;
    perform public.assign_licence(v_photo, v_payer);

    select e.status::text, e.source::text into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'E: Organisation photographer assign disturbed self-funded streaming, got '
        || coalesce(v_status, '<null>') || '/' || coalesce(v_source, '<null>');

    raise notice 'PASS 0124: Organisation licence overlap (A21) verified.';
end;
$$;

rollback;
