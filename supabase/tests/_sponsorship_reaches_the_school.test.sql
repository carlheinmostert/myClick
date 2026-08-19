-- _sponsorship_reaches_the_school.test.sql
--
-- NO MIGRATION, so no ordinal. This pins a change to two canonical function files
-- (_light_sponsored_receive and withdraw_stream_sponsorship), and function bodies are not
-- migration work (ADR-0050). Named like _member_joined_reaches_the_school.test.sql and
-- _credit_organisation_flow_pack_audit.test.sql for the same reason.
--
-- WHAT THIS FILE IS FOR. A41 (0133) gave audit_log an audience and settled every
-- member-lifecycle event, and deliberately left four writers out of scope. Two of them are
-- the sponsorship pair, and they kept what they had: audience 'operator' on a row whose
-- organisation_id was NULL, because the call passed 'organisation' as the TARGET KIND and
-- the org id as the TARGET ID and never set p_organisation_id.
--
-- That is TWO failures, not one. list_organisation_audit_log filters on the audience AND
-- on organisation_id, so a repair that named only the audience would have looked done and
-- shown a school nothing. It is the same shape member_joined had.
--
-- Carl's decision (2026-08-18): the test is whether the event answers a question a school
-- admin will actually ask about their own people. "Why did this parent stop getting
-- photos?" is that question. "When was my Organisation created?" is not.
--
-- Contract under test:
--   A. A sponsorship STARTING reaches the Seat-Admin at all. This is half the hole.
--   B. A sponsorship being WITHDRAWN reaches the Seat-Admin at all. This is the half Carl
--      named: the school could see nothing about the day it ended.
--   C. Each appears EXACTLY ONCE, asserted at the TABLE. One event, one row -- not the
--      operator/organisation pair that made list_organisation_flow_topups report every
--      top-up twice.
--   D. The operator's view is not narrowed. Audience is a ladder of REACH: the operator
--      reads audit_log directly and still sees both, now with organisation_id filled in
--      rather than null.
--   E. create_organisation and sync_organisation_subscription stay INVISIBLE to the
--      school. They were in the same out-of-scope four and are deliberately not promoted.
--   F. NOTHING in the Seat-Admin's whole list is listed twice.
--   G. The two rows whose payload is not the school's to read stay operator-side:
--      sponsorship_skipped_self_paying (the parent's own billing arrangement) and
--      sponsorship_displaced_prior (another Organisation's identifier).
--   H. The promoted rows do not leak sideways into a Click admin's feed.
--   I. Wider readership is not wider content: the two promoted details still say only an
--      account and a licence, and carry nothing address-shaped.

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
    v_admin   uuid := gen_random_uuid();
    v_par     uuid := gen_random_uuid();
    v_payer   uuid := gen_random_uuid();
    v_clicker uuid := gen_random_uuid();
    v_org     uuid;
    v_click   uuid;
    v_seats   uuid[];
    v_seat    uuid;
    v_seat2   uuid;
    v_n       int;
    v_aud     public.audit_audience;
    v_orgid   uuid;
    v_detail  jsonb;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,   'sr-admin@test.local',   now()),
        (v_par,     'sr-parent@test.local',  now()),
        (v_payer,   'sr-payer@test.local',   now()),
        (v_clicker, 'sr-clicker@test.local', now());
    perform pg_temp.become(v_admin);   perform public.create_account('sr-admin@test.local');
    perform pg_temp.become(v_par);     perform public.create_account('sr-parent@test.local');
    perform pg_temp.become(v_payer);   perform public.create_account('sr-payer@test.local');
    perform pg_temp.become(v_clicker); perform public.create_account('sr-clicker@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Sponsorship School', 'billing@sr.test');
    perform public.sync_organisation_subscription(v_org, 'web-sr-001', 1, 4, 'org', null);
    perform pg_temp.admit_org_member(v_org, v_par);
    perform pg_temp.admit_org_member(v_org, v_payer);
    perform pg_temp.become(v_admin);

    -- Distinct seat rows, bound once. Every seat is minted by one bulk insert inside
    -- sync_organisation_subscription, so "the first unassigned seat" re-queried later
    -- hands back the same row and two variables silently alias. 0108's setup explains
    -- this at length; the same trap applies here.
    select array_agg(l.id order by l.id) into v_seats
      from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming';
    assert coalesce(array_length(v_seats, 1), 0) = 4,
        'setup: expected 4 streaming seats, got ' || coalesce(array_length(v_seats, 1), 0);
    v_seat  := v_seats[1];
    v_seat2 := v_seats[2];

    -- The parent is sponsored, and then the sponsorship ends. Those are the two events.
    perform public.sponsor_stream_seat(v_seat, v_par);
    perform public.withdraw_stream_sponsorship(v_seat);

    -- =====================================================================
    -- A. THE SPONSORSHIP STARTING REACHES THE SCHOOL.
    --
    --    Before this change the row was audience 'operator' with a null
    --    organisation_id, so it failed BOTH halves of list_organisation_audit_log's
    --    predicate and a Seat-Admin saw nothing.
    -- =====================================================================
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.receive_sponsored';
    assert v_n = 1,
        'A: a Seat-Admin sees ' || v_n || ' rows for a sponsorship that just started';

    -- =====================================================================
    -- B. AND THE SPONSORSHIP ENDING REACHES IT TOO.
    --
    --    This is the one Carl named: "why did this parent stop getting photos?" The
    --    audit log was silent on it, which is the worst of the three postures -- the
    --    school could watch a sponsorship begin and learn nothing about the day it
    --    ended.
    -- =====================================================================
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.sponsorship_withdrawn';
    assert v_n = 1,
        'B: a Seat-Admin sees ' || v_n || ' rows for a withdrawal that just happened';

    -- =====================================================================
    -- C. EXACTLY ONCE, AT THE TABLE, WHICH IS THE POINT OF DOING IT THIS WAY.
    --
    --    The alternative repair -- keep the operator row and append a second row at
    --    audience 'organisation' -- would satisfy A and B and be wrong: two rows, one
    --    event, one action string. That is the dual write A41 abolished and the shape
    --    that made list_organisation_flow_topups report every top-up twice. Asserted at
    --    the TABLE so it fails here rather than in whatever reader is written next.
    --
    --    And both halves are asserted, because the audience alone would have achieved
    --    nothing: organisation_id has to be there too or the reader still cannot find it.
    -- =====================================================================
    perform pg_temp.become_operator();

    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.receive_sponsored' and a.target_id = v_org;
    assert v_n = 1,
        'C: one sponsorship wrote ' || v_n || ' audit rows; the promotion became a dual write';

    select a.audience, a.organisation_id into v_aud, v_orgid
      from public.audit_log a
     where a.action = 'organisation.receive_sponsored' and a.target_id = v_org;
    assert v_aud = 'organisation',
        'C: the sponsorship row is audience ' || v_aud || ', so no Seat-Admin can read it';
    assert v_orgid = v_org,
        'C: the sponsorship row names no Organisation, so list_organisation_audit_log cannot '
        || 'find it even at the right audience';

    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.sponsorship_withdrawn' and a.target_id = v_org;
    assert v_n = 1,
        'C: one withdrawal wrote ' || v_n || ' audit rows; the promotion became a dual write';

    select a.audience, a.organisation_id into v_aud, v_orgid
      from public.audit_log a
     where a.action = 'organisation.sponsorship_withdrawn' and a.target_id = v_org;
    assert v_aud = 'organisation',
        'C: the withdrawal row is audience ' || v_aud || ', so no Seat-Admin can read it';
    assert v_orgid = v_org,
        'C: the withdrawal row names no Organisation, so list_organisation_audit_log cannot '
        || 'find it even at the right audience';

    -- =====================================================================
    -- D. THE OPERATOR LOSES NOTHING.
    --
    --    Audience is a ladder of REACH, not a label of ownership: audit_log is deny-all
    --    RLS and the operator reads it directly, so it sees every row at every audience.
    --    The promotion widens the school's reach and takes nothing away -- the operator
    --    in fact gains organisation_id, which the old rows left null.
    -- =====================================================================
    select count(*) into v_n
      from public.audit_log a
     where a.target_id = v_org
       and a.action in ('organisation.receive_sponsored', 'organisation.sponsorship_withdrawn');
    assert v_n = 2,
        'D: the operator sees ' || v_n || ' sponsorship rows for this Organisation, expected 2';

    -- And it still names the admin who acted, which is the fact the room is asked for.
    select count(*) into v_n
      from public.audit_log a
     where a.target_id = v_org
       and a.action in ('organisation.receive_sponsored', 'organisation.sponsorship_withdrawn')
       and a.actor_id = v_admin;
    assert v_n = 2,
        'D: ' || (2 - v_n) || ' of the two sponsorship rows do not name the admin as actor';

    -- =====================================================================
    -- E. THE OTHER TWO OUT-OF-SCOPE WRITERS STAY OPERATOR-ONLY.
    --
    --    create_organisation and sync_organisation_subscription were in the same four
    --    A41 left alone, and Carl's decision keeps them there: "when was my Organisation
    --    created?" is not a question about the school's own people. Both fired during
    --    setup above, so this asserts a live absence rather than a vacuous one -- the
    --    operator sees them and the school does not.
    -- =====================================================================
    select count(*) into v_n
      from public.audit_log a
     where a.target_id = v_org
       and a.action in ('organisation.created', 'organisation.subscription_synced');
    assert v_n = 2,
        'E: the operator sees ' || v_n || ' of the two out-of-scope rows; setup did not write '
        || 'them and the absence below would prove nothing';

    perform pg_temp.become(v_admin);
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action in ('organisation.created', 'organisation.subscription_synced');
    assert v_n = 0,
        'E: a Seat-Admin can read ' || v_n || ' rows that were deliberately left operator-only';

    -- =====================================================================
    -- F. NOTHING IN THE ROOM IS LISTED TWICE.
    --
    --    Not per action -- across the whole list. A double-count would not necessarily
    --    show up in C, which only looks at the two actions this change touched.
    -- =====================================================================
    select count(*) - count(distinct r.id) into v_n
      from public.list_organisation_audit_log(v_org) r;
    assert v_n = 0,
        'F: the Seat-Admin''s list holds ' || v_n || ' duplicate rows';

    -- =====================================================================
    -- G. THE TWO ROWS WHOSE PAYLOAD IS NOT THE SCHOOL'S TO READ STAY OPERATOR-SIDE.
    --
    --    Checking the payload before widening who may read it is the whole discipline.
    --    sponsorship_skipped_self_paying carries existing_source -- the parent's own
    --    billing arrangement, and family_shared says another household is paying for
    --    them. sponsorship_displaced_prior carries another Organisation's identifier.
    --    Neither is the school's fact, so both were left exactly as they were, and this
    --    asserts that rather than trusting it.
    --
    --    The skip is provoked for real: a second parent with their own active
    --    subscription is sponsored, the precedence rule declines, and the seat is still
    --    assigned so the admin's inventory stays honest.
    -- =====================================================================
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider, 'storekit-sr-payer', 'stream', null, null);
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat2, v_payer);

    perform pg_temp.become_operator();
    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.sponsorship_skipped_self_paying' and a.target_id = v_org;
    assert v_n = 1,
        'G: the skip wrote ' || v_n || ' rows; the provocation did not take and the absence '
        || 'below would prove nothing';

    select a.audience, a.organisation_id, a.detail into v_aud, v_orgid, v_detail
      from public.audit_log a
     where a.action = 'organisation.sponsorship_skipped_self_paying' and a.target_id = v_org;
    assert v_aud = 'operator',
        'G: the skip row is audience ' || v_aud || ', so a school can read the parent''s own '
        || 'billing arrangement';
    assert v_orgid is null,
        'G: the skip row now names an Organisation, which is half of making it readable';
    assert v_detail ? 'existing_source',
        'G: the skip row no longer says what the parent was already funded by -- if the field '
        || 'was stripped to make the row shippable, that is the other refused option';

    perform pg_temp.become(v_admin);
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action in ('organisation.sponsorship_skipped_self_paying',
                        'organisation.sponsorship_displaced_prior');
    assert v_n = 0,
        'G: a Seat-Admin can read ' || v_n || ' rows carrying a parent''s billing arrangement '
        || 'or another Organisation''s id';

    -- =====================================================================
    -- H. IT DOES NOT LEAK SIDEWAYS.
    --
    --    fetch_audit_log requires audience 'click' AND organisation_id IS NULL. These
    --    rows carry an organisation_id for the first time, so they are excluded by
    --    construction rather than by the null comparison that used to do it by accident.
    -- =====================================================================
    perform pg_temp.become(v_clicker);
    v_click := public.create_click(encode('sealed-sr'::bytea, 'base64'), 'peer');

    select count(*) into v_n
      from public.fetch_audit_log(v_click) f
     where f.action in ('organisation.receive_sponsored', 'organisation.sponsorship_withdrawn');
    assert v_n = 0,
        'H: a Click admin can read ' || v_n || ' of the Organisation''s sponsorship rows';

    -- =====================================================================
    -- I. WIDER READERSHIP IS NOT WIDER CONTENT.
    --
    --    The rows now reach the school and still say only which account and which seat --
    --    both already on the Seat-Admin's own member and licence lists. No price, no
    --    address, no other Organisation. Audit is retained indefinitely until A42 sets a
    --    period, so what a promoted row carries matters for as long as the row exists.
    -- =====================================================================
    perform pg_temp.become_operator();

    select a.detail into v_detail
      from public.audit_log a
     where a.action = 'organisation.receive_sponsored' and a.target_id = v_org;
    assert v_detail ? 'account_id', 'I: the sponsorship row does not say who was sponsored';
    assert v_detail ? 'licence_id', 'I: the sponsorship row does not say which seat funded it';
    assert (select count(*) from jsonb_object_keys(v_detail)) = 2,
        'I: the sponsorship row carries more than the account and the seat: ' || v_detail::text;
    assert v_detail::text not like '%@%',
        'I: the sponsorship row carries something address-shaped: ' || v_detail::text;

    select a.detail into v_detail
      from public.audit_log a
     where a.action = 'organisation.sponsorship_withdrawn' and a.target_id = v_org;
    assert v_detail ? 'account_id', 'I: the withdrawal row does not say whose sponsorship ended';
    assert v_detail ? 'licence_id', 'I: the withdrawal row does not say which seat was freed';
    assert (select count(*) from jsonb_object_keys(v_detail)) = 2,
        'I: the withdrawal row carries more than the account and the seat: ' || v_detail::text;
    assert v_detail::text not like '%@%',
        'I: the withdrawal row carries something address-shaped: ' || v_detail::text;
end;
$$;

rollback;
