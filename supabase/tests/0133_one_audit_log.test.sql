-- 0133_one_audit_log.test.sql
--
-- A41 (founder decision, 2026-08-15). Carl: "there's only one audit log. I never approved
-- a separate audit log for an organization."
--
-- WHAT THIS FILE IS FOR. The merge itself is easy to verify by reading; what is easy to
-- lose is the set of small rules that make ONE table behave like the two it replaced. Each
-- case below pins one of those rules, and each is a rule whose quiet failure would be
-- invisible in the console until somebody was looking at the wrong number or the wrong
-- person's row.
--
-- Contract under test:
--   A. The second table is GONE, and its writer RAISES rather than failing with a bare
--      missing-relation error.
--   B. _audit_append REFUSES to guess an audience for a row that names an Organisation.
--      This is the one guard standing between a future writer and a school silently
--      losing sight of its own event.
--   C. It DERIVES the audience for the two shapes that have exactly one, so the twenty-odd
--      pre-A41 callers keep the reach they have always had: a Click row is 'click', a
--      Click-less row is 'operator'.
--   D. A collapsed dual-writer writes ONE row, not two. set_organisation_role is the
--      simplest of the twelve and stands for all of them.
--   E. HAZARD ONE, list_organisation_flow_topups: one row per purchase, not two. Both
--      halves of the old pair used the SAME action string, so without the audience
--      predicate this reports every top-up twice — with one of each pair missing the
--      balance, because the operator half never carried it.
--   F. HAZARD TWO, fetch_audit_log: a Click admin cannot reach an organisation row EVEN
--      IF one is planted carrying both a click_id and an organisation_id. Before A41 the
--      exclusion was an accident of `click_id = p_click_id` never matching a NULL; this
--      asserts it is now a rule, by constructing exactly the row the accident would have
--      let through.
--   G. The five licence functions that wrote NOTHING since 0010 now write, at audience
--      operator with no Organisation named — the shape the merge exists to make possible,
--      and the case Carl gave as the reason for one log: an account in no Organisation.
--   H. remove_organisation_member's audit row still names its subject, now from the one
--      log. A29's reason is unchanged; only the table it lands in moved.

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

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_member  uuid := gen_random_uuid();
    v_org     uuid;
    v_click   uuid;
    v_licence uuid;
    v_expiry  timestamptz := date_trunc('second', now() + interval '365 days');
    v_n       int;
    v_msg     text;
    v_email   text;
    v_aud     public.audit_audience;
    v_orgid   uuid;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,  'a41-admin@test.local',  now()),
        (v_member, 'a41-member@test.local', now());
    perform pg_temp.become(v_admin);  perform public.create_account('a41-admin@test.local');
    perform pg_temp.become(v_member); perform public.create_account('a41-member@test.local');

    perform pg_temp.become(v_admin);
    v_org   := public.create_organisation('A41 School', 'billing@a41.test');
    v_click := public.create_click(encode('sealed-a41'::bytea, 'base64'), 'peer');

    -- =====================================================================
    -- A. THE SECOND TABLE IS GONE, AND ITS WRITER RAISES.
    --
    --    Carl's second decision, and the reason for it: a table left standing empty is an
    --    invitation for the next writer to use it and re-split the log. The raise is the
    --    same guard one layer up.
    -- =====================================================================
    assert to_regclass('public.organisation_audit_log') is null,
        'A: organisation_audit_log still exists; the merge left the second table standing';

    begin
        perform public._organisation_audit_append(v_org, 'organisation.test', '{}'::jsonb);
        assert false, 'A: the retired organisation writer accepted a write';
    exception when others then
        get stacked diagnostics v_msg = message_text;
        assert v_msg like '%retired%',
            'A: the retired writer raised, but not with a sentence naming its replacement: ' || v_msg;
    end;

    -- =====================================================================
    -- B. IT REFUSES TO GUESS AN AUDIENCE FOR AN ORGANISATION ROW.
    --
    --    Any default here would be 'operator' for a forgetful caller, and an
    --    operator-audience row is invisible to the school it is about with nothing said.
    --    That is the failure this raise exists to prevent, so it is asserted rather than
    --    trusted.
    -- =====================================================================
    begin
        perform public._audit_append(
            null, 'organisation.guess_me', 'organisation', v_org, '{}'::jsonb,
            p_organisation_id => v_org);
        assert false, 'B: an organisation row was accepted with no audience';
    exception when others then
        get stacked diagnostics v_msg = message_text;
        assert v_msg like '%no audience%',
            'B: refused, but not for the stated reason: ' || v_msg;
    end;

    -- An 'organisation' audience with no Organisation is the same mistake read from the
    -- other end: a row no reader could ever return.
    begin
        perform public._audit_append(
            v_click, 'organisation.no_org', 'click', v_click, '{}'::jsonb,
            p_audience => 'organisation');
        assert false, 'B: an organisation-audience row was accepted with no Organisation';
    exception when others then null;
    end;

    -- =====================================================================
    -- C. THE TWO DERIVATIONS, which are what let every pre-A41 caller stay unedited.
    -- =====================================================================
    perform public._audit_append(v_click, 'a41.click_probe', 'click', v_click, '{}'::jsonb);
    select a.audience into v_aud from public.audit_log a where a.action = 'a41.click_probe';
    assert v_aud = 'click',
        'C: a row with a Click did not derive audience click, got ' || coalesce(v_aud::text, '<null>');

    perform public._audit_append(null, 'a41.operator_probe', 'person', v_member, '{}'::jsonb);
    select a.audience into v_aud from public.audit_log a where a.action = 'a41.operator_probe';
    assert v_aud = 'operator',
        'C: a Click-less row did not derive audience operator, got ' || coalesce(v_aud::text, '<null>');

    -- =====================================================================
    -- D. A COLLAPSED DUAL-WRITER WRITES ONE ROW.
    --
    --    Twelve functions used to append the same action string to both logs. If any of
    --    them kept both calls, the Audit log room would show every one of its events
    --    twice. One row, at the audience that reaches the Seat-Admin.
    -- =====================================================================
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (v_org, v_member, 'member', 'active');

    perform public.set_organisation_role(v_org, v_member, 'admin'::public.organisation_role);

    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org and a.action = 'organisation.role_set';
    assert v_n = 1,
        'D: organisation.role_set wrote ' || v_n || ' rows; the dual write was not collapsed';

    select a.audience into v_aud
      from public.audit_log a
     where a.organisation_id = v_org and a.action = 'organisation.role_set';
    assert v_aud = 'organisation',
        'D: the surviving role_set row is not readable by the Organisation, audience ' || v_aud;

    -- And the console read agrees, which is the assertion that matters to a person.
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.role_set';
    assert v_n = 1,
        'D: a Seat-Admin sees ' || v_n || ' role_set rows for one role change';

    -- =====================================================================
    -- E. HAZARD ONE — THE TOP-UP HISTORY COUNTS EACH PURCHASE ONCE.
    --
    --    credit_organisation_flow_pack wrote 'organisation.flow_pack_credited' to BOTH
    --    logs. Merged, both halves would sit in one table under one action for one
    --    Organisation, and a query filtering on those two alone returns two rows per
    --    purchase. The Size and Paid columns would each be right and the history would
    --    claim the school bought twice what it did.
    -- =====================================================================
    perform pg_temp.become_operator();
    perform public.credit_organisation_flow_pack(v_org, 100, v_expiry);
    perform pg_temp.become(v_admin);

    select count(*) into v_n from public.list_organisation_flow_topups(v_org);
    assert v_n = 1,
        'E: one Flow purchase produced ' || v_n || ' rows of history; the audience predicate '
        || 'is not keeping the operator half out';

    -- The surviving row is the RICHER half. The operator half never carried balance_gb,
    -- so a merge that kept the wrong one would show an empty balance column instead of a
    -- duplicate — a quieter failure, and the reason this is asserted separately.
    select count(*) into v_n
      from public.list_organisation_flow_topups(v_org) t
     where t.balance_after_gb = 100;
    assert v_n = 1,
        'E: the top-up history lost balance_after_gb, so the collapse kept the operator half';

    -- =====================================================================
    -- F. HAZARD TWO — A CLICK ADMIN CANNOT REACH AN ORGANISATION ROW.
    --
    --    Constructed rather than assumed. This plants the exact row the old null
    --    comparison would have let through — a genuine click_id AND an organisation_id,
    --    at audience 'click' — and asserts fetch_audit_log still returns nothing, because
    --    its gate is now `organisation_id is null` and not an accident.
    --
    --    The control row directly after is what makes the zero meaningful: the same call,
    --    same admin, same Click, differing only in carrying no Organisation.
    -- =====================================================================
    perform public._audit_append(
        v_click, 'a41.leak_probe', 'click', v_click, '{}'::jsonb,
        p_audience => 'click', p_organisation_id => v_org);

    select count(*) into v_n
      from public.fetch_audit_log(v_click) f
     where f.action = 'a41.leak_probe';
    assert v_n = 0,
        'F: a Click admin reached a row carrying an organisation_id; fetch_audit_log''s '
        || 'organisation_id IS NULL gate is not holding';

    select count(*) into v_n
      from public.fetch_audit_log(v_click) f
     where f.action = 'a41.click_probe';
    assert v_n = 1,
        'F: precondition — the same admin cannot read their own Click''s row either, so the '
        || 'zero above proves nothing, got ' || v_n;

    -- =====================================================================
    -- G. THE FIVE THAT WROTE NOTHING NOW WRITE.
    --
    --    audience operator, organisation_id NULL. That shape is the whole point: it is
    --    the row an account in NO Organisation can have, which neither pre-merge table
    --    could hold, and which is why these five went unaudited from 0010 to A41.
    -- =====================================================================
    perform pg_temp.become(v_member);
    select l.id into v_licence
      from public.licence l
     where l.owner_id = v_member and l.assignee_id = v_member
     limit 1;
    assert v_licence is not null,
        'G: precondition — create_account did not leave this account a licence to accept';

    perform public.accept_licence(v_licence);

    select count(*) into v_n
      from public.audit_log a
     where a.action = 'licence.accepted' and a.target_id = v_licence;
    assert v_n = 1, 'G: accept_licence still writes nothing, rows = ' || v_n;

    select a.audience, a.organisation_id into v_aud, v_orgid
      from public.audit_log a
     where a.action = 'licence.accepted' and a.target_id = v_licence;
    assert v_aud = 'operator',
        'G: the licence row is not operator-audience, got ' || v_aud;
    assert v_orgid is null,
        'G: the licence row named an Organisation; the generic licence family must not, '
        || 'or a Seat-Admin is shown the same act twice worded two ways';

    -- revoke_licence records WHO was displaced, which is the fact the database holds
    -- nowhere else the moment it returns.
    perform public.revoke_licence(v_licence);
    select count(*) into v_n
      from public.audit_log a
     where a.action = 'licence.revoked'
       and a.target_id = v_licence
       and a.detail->>'previous_assignee_id' = v_member::text;
    assert v_n = 1,
        'G: revoke_licence did not record the displaced assignee, rows = ' || v_n;

    -- =====================================================================
    -- H. THE REMOVAL ROW STILL NAMES ITS SUBJECT.
    --
    --    A29's reason is untouched by the merge: removal DELETES the membership row, so
    --    without the recorded address the entry renders a bare UUID for the one act that
    --    most needs a name on it. Only the table moved. Retention is what changed, and
    --    that is carried in the copy and in ADR-0059's open obligation (A42), not here.
    -- =====================================================================
    perform pg_temp.become(v_admin);

    -- All three columns together: organisation_membership_contact_email_triple refuses an
    -- address with no provenance and no recorded_at, which is the constraint 0112 added so
    -- an address can never be present without saying where it came from.
    update public.organisation_membership
       set contact_email             = 'a41-member@test.local',
           contact_email_provenance  = 'snapshot'::public.organisation_contact_provenance,
           contact_email_recorded_at = now()
     where organisation_id = v_org and account_id = v_member;

    -- create_organisation already made v_admin an admin, and case D made v_member one too,
    -- so this removal cannot strand the Organisation with zero admins.
    perform public.remove_organisation_member(v_org, v_member);

    select a.detail ->> 'subject_address' into v_email
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.member_removed';
    assert v_email = 'a41-member@test.local',
        'H: the removal row does not name the person it was about, got ' || coalesce(v_email, '<null>');

    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org and a.action = 'organisation.member_removed';
    assert v_n = 1,
        'H: the removal wrote ' || v_n || ' rows; the dual write was not collapsed';
end;
$$;

rollback;
