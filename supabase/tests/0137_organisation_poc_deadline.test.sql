-- 0137_organisation_poc_deadline.test.sql
--
-- A58 — A PROOF OF CONCEPT IS A DATE, AND BILLING DOES NOT START UNTIL SOMEBODY WAS TOLD.
--
-- Contract under test:
--   A. THE DEFAULT IS A PAYING CUSTOMER, and every Organisation returns a row saying so.
--      An absent row is a fault, never an empty state, so this asserts exactly one row for
--      an Organisation that has never heard of a proof of concept.
--   B. THE SCHOOL SEES THE DEADLINE AND CANNOT SET IT. The write is granted to NOBODY and
--      the read to authenticated only, asserted from the catalogue rather than trusted.
--   C. THE REFUSALS. An unknown Organisation, a null exemption, a not-exempt Organisation
--      with a future start date, and an exempt one with a deadline that has passed.
--   D. THE THIRTY-DAY WARNING FIRES AT THIRTY AND NOT AT THIRTY-ONE, and carries the SAME
--      money get_organisation_billing shows. This is the anti-disagreement assertion.
--   E. ONE WARNING PER ORGANISATION PER TICK. A deadline inside seven days does not send
--      two emails in one night.
--   F. THE SWEEP SKIPS AN ORGANISATION WHOSE STATE IS NOT ACTIVE.
--   G. FAIL-CLOSED. A seven-day warning marked SENT is not delivery: the deadline arrives,
--      billing does NOT start, and the hold is recorded.
--   H. THE HOLD SAYS ITSELF ONCE. A second tick with nothing changed writes no second row.
--   I. DELIVERY IS WHAT LETS IT THROUGH. With delivered_at stamped — which only lane
--      bounce-ingestion writes in production — the exemption ends and the school gets an
--      ORGANISATION-audience audit row it can actually read.
--   J. A BOUNCE HOLDS, with its own reason, and never starts billing.
--   K. MOVING THE DEADLINE re-arms the warnings, clears the hold, and makes the claim
--      refuse the warning composed for the old date.
--   L. THE MARK CANNOT CERTIFY DELIVERY. 'delivered' is not in its vocabulary.
--   M. THE OPERATOR ROW IS INVISIBLE TO THE SCHOOL, and the billing-start row is not.
--
-- NOTE ON THE CLOCK. current_date is fixed for the transaction, so "seven days pass" is
-- simulated by moving the deadline AND the warnings that name it back by the same seven
-- days. Moving only the Organisation would break the (organisation, kind, deadline) join
-- the sweep uses and would test something else entirely.
--
-- NOTE ON THE SEAM. delivered_at and bounced_at are written HERE BY HAND, with a plain
-- UPDATE, because nothing in this lane may write them. That is the property under test in
-- case G as much as it is a fixture: if a future change lets any function in this lane
-- stamp its own delivery, case G stops proving anything and the gate is gone.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();
    v_stranger uuid := gen_random_uuid();
    v_org      uuid;   -- the proof of concept under test
    v_far      uuid;   -- deadline 31 days out: outside the thirty-day window
    v_soon     uuid;   -- deadline 5 days out: inside both windows at once
    v_susp     uuid;   -- suspended
    t          record;
    b          record;
    c          record;
    v_sweep    jsonb;
    v_n        integer;
    v_state    text;
    v_raised   boolean;
    v_msg      text;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'poc-admin@test.local',    now()),
        (v_stranger, 'poc-stranger@test.local', now());
    perform pg_temp.become(v_admin);    perform public.create_account('poc-admin@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('poc-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org  := public.create_organisation('Pinelands High',   'bursar@pinelands.test');
    v_far  := public.create_organisation('Rondebosch Prep',  'bursar@rondebosch.test');
    v_soon := public.create_organisation('Claremont Junior', 'bursar@claremont.test');
    v_susp := public.create_organisation('Kenilworth House',  'bursar@kenilworth.test');

    -- Real seats, so the warning has real money in it rather than a row of zeros that
    -- would agree with anything.
    perform public.sync_organisation_subscription(v_org,  'poc-001', 8, 20, 'org', null);
    perform public.sync_organisation_subscription(v_soon, 'poc-002', 2,  0, 'org', null);

    -- ==================================================================
    -- A. THE DEFAULT IS A PAYING CUSTOMER, AND IT STILL RETURNS A ROW.
    -- ==================================================================
    select count(*) into v_n from public.get_organisation_billing_terms(v_org);
    assert v_n = 1,
        'A: an Organisation on no proof of concept must still return exactly one row, got ' || v_n;

    select * into t from public.get_organisation_billing_terms(v_org);
    assert t.billing_exempt = false,           'A: a fresh Organisation must be billable';
    assert t.billing_starts_on is null,        'A: a fresh Organisation has no deadline';
    assert t.days_until_billing_starts is null,'A: no deadline means no countdown';
    assert t.thirty_day_warning_state = 'not-raised',
        'A: an absent warning must have a WORD, got ' || coalesce(t.thirty_day_warning_state, '<null>');
    assert t.seven_day_warning_state = 'not-raised',
        'A: an absent warning must have a WORD, got ' || coalesce(t.seven_day_warning_state, '<null>');
    assert t.billing_start_held = false,       'A: nothing is held on a fresh Organisation';
    assert t.billing_email = 'bursar@pinelands.test',
        'A: the school must be able to see the address we will write to';

    --    A stranger gets nothing, and it is an EMPTY RESULT rather than an error.
    perform pg_temp.become(v_stranger);
    select count(*) into v_n from public.get_organisation_billing_terms(v_org);
    assert v_n = 0, 'A: a non-admin must get zero rows, got ' || v_n;
    perform pg_temp.become(v_admin);

    -- ==================================================================
    -- B. THE SCHOOL SEES IT AND CANNOT SET IT.
    --    Asserted from the catalogue: a grant nobody checks is the grant that goes
    --    missing, and 0018 is the scar (create_account, anon-executable for fourteen
    --    migrations after a recreate reset its ACL).
    -- ==================================================================
    assert not has_function_privilege('authenticated',
               'public.set_organisation_billing_terms(uuid,boolean,date)', 'EXECUTE'),
        'B: set_organisation_billing_terms is OPERATOR ONLY and must be granted to nobody';
    assert not has_function_privilege('anon',
               'public.set_organisation_billing_terms(uuid,boolean,date)', 'EXECUTE'),
        'B: set_organisation_billing_terms must not be anon-executable';
    assert has_function_privilege('authenticated',
               'public.get_organisation_billing_terms(uuid)', 'EXECUTE'),
        'B: a Seat-Admin must be able to read their own deadline';
    assert not has_function_privilege('anon',
               'public.get_organisation_billing_terms(uuid)', 'EXECUTE'),
        'B: the deadline read must not be anon-executable';
    assert not has_function_privilege('authenticated',
               'public._sweep_organisation_billing_deadlines()', 'EXECUTE'),
        'B: the sweep is relay machinery, not a client surface';
    assert not has_function_privilege('authenticated',
               'public.claim_organisation_billing_notices(integer)', 'EXECUTE'),
        'B: the outbox claim is service_role only';
    assert not has_function_privilege('authenticated',
               'public.mark_organisation_billing_notice(uuid,text,text)', 'EXECUTE'),
        'B: the outbox mark is service_role only';

    -- ==================================================================
    -- C. THE REFUSALS.
    -- ==================================================================
    v_raised := false;
    begin
        perform public.set_organisation_billing_terms(gen_random_uuid(), true, current_date + 60);
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'C: an unknown Organisation must RAISE, not report a zero-row update as success';

    v_raised := false;
    begin
        perform public.set_organisation_billing_terms(v_org, null, current_date + 60);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'C: a null exemption is a caller who has not decided, and must raise';

    v_raised := false;
    begin
        perform public.set_organisation_billing_terms(v_org, false, current_date + 60);
    exception when others then v_raised := true;
    end;
    assert v_raised,
        'C: billable AND billing starts later says two things at once, and must raise';

    v_raised := false;
    begin
        perform public.set_organisation_billing_terms(v_org, true, current_date);
    exception when others then v_raised := true;
    end;
    assert v_raised,
        'C: a deadline nobody can be warned about must raise while the operator is still typing';

    --    And the refusals CHANGED NOTHING.
    select * into t from public.get_organisation_billing_terms(v_org);
    assert t.billing_exempt = false and t.billing_starts_on is null,
        'C: a refused call must leave the Organisation exactly as it was';

    -- ==================================================================
    -- D. THIRTY DAYS, AND NOT THIRTY-ONE. AND THE MONEY AGREES WITH THE PAGE.
    -- ==================================================================
    perform public.set_organisation_billing_terms(v_org,  true, current_date + 30);
    perform public.set_organisation_billing_terms(v_far,  true, current_date + 31);

    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'thirty_day_warnings_raised')::integer = 1,
        'D: exactly one Organisation is inside the thirty-day window, the sweep said ' ||
        (v_sweep ->> 'thirty_day_warnings_raised');

    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_org and n.notice_kind = 'thirty-day';
    assert v_n = 1, 'D: the Organisation at exactly thirty days must be warned, got ' || v_n;

    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_far;
    assert v_n = 0, 'D: thirty-one days is outside the window, got ' || v_n || ' warning(s)';

    --    THE ANTI-DISAGREEMENT ASSERTION. The warning and the school's own Licences page
    --    must be the same arithmetic, or a bursar reads one figure and is charged another.
    select * into b from public.get_organisation_billing(v_org);
    select * into c from public.organisation_billing_notice n
     where n.organisation_id = v_org and n.notice_kind = 'thirty-day';

    assert (c.charge_summary ->> 'monthly_total_incl_vat')::numeric = b.monthly_total_incl_vat,
        'D: the warning quotes ' || (c.charge_summary ->> 'monthly_total_incl_vat') ||
        ' and the Licences page shows ' || b.monthly_total_incl_vat;
    assert (c.charge_summary ->> 'monthly_subtotal_ex_vat')::numeric = b.monthly_subtotal_ex_vat
       and (c.charge_summary ->> 'monthly_vat_amount')::numeric      = b.monthly_vat_amount
       and (c.charge_summary ->> 'monthly_net_ex_vat')::numeric      = b.monthly_net_ex_vat,
        'D: the warning and the Licences page disagree about a line';
    assert (c.charge_summary ->> 'photographer_seats')::integer = 8
       and (c.charge_summary ->> 'streaming_seats')::integer    = 20,
        'D: the warning must quote the seats the Organisation actually OWNS';
    assert c.charge_summary ? 'monthly_total_incl_vat' and not (c.charge_summary ? 'invoice_number'),
        'D: the warning is a SUMMARY and must never carry an invoice number';
    assert c.recipient_email = 'bursar@pinelands.test',
        'D: the warning snapshots the billing address it was addressed to';
    assert c.billing_starts_on = current_date + 30,
        'D: the warning names the deadline it was composed for';
    assert c.delivered_at is null and c.bounced_at is null,
        'D: NOTHING in this lane may write the delivery seam';

    --    And the school can see that it has been warned.
    select * into t from public.get_organisation_billing_terms(v_org);
    assert t.billing_exempt = true,                 'D: a proof of concept is not billed';
    assert t.days_until_billing_starts = 30,        'D: the countdown must read 30, got ' ||
        coalesce(t.days_until_billing_starts::text, '<null>');
    assert t.thirty_day_warning_state = 'queued',
        'D: a composed but unsent warning is queued, got ' || t.thirty_day_warning_state;
    assert t.seven_day_warning_state = 'not-raised', 'D: the seven-day warning is not due yet';

    --    A SECOND TICK ON THE SAME DAY SENDS NOTHING NEW.
    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'thirty_day_warnings_raised')::integer = 0,
        'D: a warning must be raised once per deadline, not once per tick';

    -- ==================================================================
    -- E. ONE WARNING PER ORGANISATION PER TICK.
    -- ==================================================================
    perform public.set_organisation_billing_terms(v_soon, true, current_date + 5);

    v_sweep := public._sweep_organisation_billing_deadlines();
    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_soon;
    assert v_n = 1,
        'E: five days out satisfies both windows, and must still send ONE email tonight, got ' || v_n;
    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_soon and n.notice_kind = 'thirty-day';
    assert v_n = 1, 'E: the thirty-day warning is the one that goes first';

    v_sweep := public._sweep_organisation_billing_deadlines();
    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_soon and n.notice_kind = 'seven-day';
    assert v_n = 1, 'E: the seven-day warning follows on the next tick, got ' || v_n;

    -- ==================================================================
    -- F. A NON-ACTIVE ORGANISATION IS SKIPPED.
    -- ==================================================================
    perform public.set_organisation_billing_terms(v_susp, true, current_date + 10);
    update public.organisation set state = 'suspended' where id = v_susp;

    v_sweep := public._sweep_organisation_billing_deadlines();
    select count(*) into v_n from public.organisation_billing_notice n where n.organisation_id = v_susp;
    assert v_n = 0,
        'F: a suspended Organisation has lost the page the warning points at and must be skipped, got '
        || v_n || ' warning(s)';

    --    Its deadline is not lost, only unacted on.
    assert (select billing_starts_on from public.organisation where id = v_susp) = current_date + 10,
        'F: skipping must not clear the deadline';

    -- ==================================================================
    -- G. FAIL-CLOSED. 'sent' IS NOT DELIVERY.
    --    Seven days pass: the deadline and the warnings that name it move together, so the
    --    (organisation, kind, deadline) join the sweep uses stays intact.
    -- ==================================================================
    update public.organisation_billing_notice
       set email_state = 'sent', email_sent_at = now()
     where organisation_id = v_soon;

    update public.organisation      set billing_starts_on = current_date        where id = v_soon;
    update public.organisation_billing_notice
       set billing_starts_on = current_date where organisation_id = v_soon;

    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'exemptions_ended')::integer = 0,
        'G: a warning we merely SENT is not a warning anybody received; billing must not start';
    assert (v_sweep ->> 'holds_raised')::integer = 1,
        'G: the deadline must HOLD and raise to the operator, holds_raised was ' ||
        (v_sweep ->> 'holds_raised');

    assert (select billing_exempt from public.organisation where id = v_soon) = true,
        'G: the exemption must survive a deadline nobody was proved to have been told about';

    select * into t from public.get_organisation_billing_terms(v_soon);
    assert t.billing_start_held = true, 'G: the school must be told its billing is held';
    assert t.billing_start_hold_reason like '%no delivery has been confirmed%',
        'G: the hold reason must say what is actually wrong, got ' ||
        coalesce(t.billing_start_hold_reason, '<null>');
    assert t.seven_day_warning_state = 'sent',
        'G: sent and delivered must not be collapsed on the way out, got ' || t.seven_day_warning_state;

    select count(*) into v_n from public.audit_log a
     where a.organisation_id = v_soon and a.action = 'organisation.billing_start_held';
    assert v_n = 1, 'G: the operator must be told once, got ' || v_n || ' row(s)';

    -- ==================================================================
    -- H. THE HOLD SAYS ITSELF ONCE.
    -- ==================================================================
    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'holds_raised')::integer = 0,
        'H: a hold with nothing new to say must not write a second row';
    select count(*) into v_n from public.audit_log a
     where a.organisation_id = v_soon and a.action = 'organisation.billing_start_held';
    assert v_n = 1, 'H: one hold, one audit row, got ' || v_n;

    -- ==================================================================
    -- I. DELIVERY IS WHAT LETS IT THROUGH.
    --    The stamp is written BY HAND here because nothing in this lane may write it; in
    --    production it arrives from lane bounce-ingestion.
    -- ==================================================================
    update public.organisation_billing_notice
       set delivered_at = now()
     where organisation_id = v_soon and notice_kind = 'seven-day';

    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'exemptions_ended')::integer = 1,
        'I: a delivered seven-day warning is what ends the exemption, got ' ||
        (v_sweep ->> 'exemptions_ended');

    select * into t from public.get_organisation_billing_terms(v_soon);
    assert t.billing_exempt = false,     'I: the Organisation is billable from here';
    assert t.billing_start_held = false, 'I: ending the exemption clears the hold';
    assert t.seven_day_warning_state = 'delivered',
        'I: the school must see WHY it is now being billed, got ' || t.seven_day_warning_state;

    --    THE SCHOOL CAN READ THIS ONE. Its own free period ending is the largest commercial
    --    event its Organisation has had.
    select count(*) into v_n from public.list_organisation_audit_log(v_soon) l
     where l.action = 'organisation.billing_started';
    assert v_n = 1,
        'I: the billing-start row must be audience organisation and visible to the school, got ' || v_n;

    -- ==================================================================
    -- J. A BOUNCE HOLDS, AND SAYS SO.
    -- ==================================================================
    perform public.set_organisation_billing_terms(v_far, true, current_date + 7);
    v_sweep := public._sweep_organisation_billing_deadlines();   -- thirty-day
    v_sweep := public._sweep_organisation_billing_deadlines();   -- seven-day
    update public.organisation_billing_notice
       set email_state = 'sent', email_sent_at = now(), bounced_at = now(),
           bounce_detail = 'mailbox does not exist'
     where organisation_id = v_far and notice_kind = 'seven-day';

    update public.organisation      set billing_starts_on = current_date where id = v_far;
    update public.organisation_billing_notice
       set billing_starts_on = current_date where organisation_id = v_far;

    v_sweep := public._sweep_organisation_billing_deadlines();
    assert (v_sweep ->> 'exemptions_ended')::integer = 0,
        'J: a bounced warning must never start billing';
    select * into t from public.get_organisation_billing_terms(v_far);
    assert t.billing_start_held = true, 'J: a bounce holds';
    assert t.billing_start_hold_reason like '%bounced%',
        'J: the hold must name the bounce, got ' || coalesce(t.billing_start_hold_reason, '<null>');
    assert t.seven_day_warning_state = 'bounced',
        'J: a bounce beats sent on the way out, got ' || t.seven_day_warning_state;
    assert t.seven_day_warning_sent_to = 'bursar@rondebosch.test',
        'J: "we could not reach you" is only actionable when it names WHERE we wrote';

    -- ==================================================================
    -- K. MOVING THE DEADLINE RE-ARMS, CLEARS, AND STRANDS THE OLD WARNING.
    -- ==================================================================
    perform public.set_organisation_billing_terms(v_far, true, current_date + 45);

    select * into t from public.get_organisation_billing_terms(v_far);
    assert t.billing_start_held = false,
        'K: an operator who moves the deadline has answered the hold';
    assert t.seven_day_warning_state = 'not-raised',
        'K: the warnings for the OLD date are not this Organisation''s position, got ' ||
        t.seven_day_warning_state;

    --    The old rows are still there. Nothing is rewritten and nothing is deleted.
    select count(*) into v_n from public.organisation_billing_notice n
     where n.organisation_id = v_far and n.billing_starts_on = current_date;
    assert v_n = 2, 'K: the record of what was said about the old date must survive, got ' || v_n;

    --    And a mailer that picks the stale warning up is told not to send it.
    update public.organisation_billing_notice
       set email_state = 'pending', email_available_at = now()
     where organisation_id = v_far and notice_kind = 'seven-day' and billing_starts_on = current_date;

    select cl.undeliverable_reason into v_msg
      from public.claim_organisation_billing_notices(50) cl
     where cl.organisation_id = v_far;
    assert v_msg like '%deadline moved%',
        'K: a warning about a date that has changed must be refused, got ' || coalesce(v_msg, '<null>');

    -- ==================================================================
    -- L. THE MARK CANNOT CERTIFY DELIVERY.
    -- ==================================================================
    v_raised := false;
    begin
        perform public.mark_organisation_billing_notice(
            (select id from public.organisation_billing_notice
              where organisation_id = v_far and notice_kind = 'seven-day'
                and billing_starts_on = current_date),
            'delivered');
    exception when others then v_raised := true;
    end;
    assert v_raised,
        'L: a mailer that can certify its own delivery has proved nothing; ''delivered'' must raise';

    -- ==================================================================
    -- M. THE OPERATOR ROW IS INVISIBLE TO THE SCHOOL.
    -- ==================================================================
    select count(*) into v_n from public.audit_log a
     where a.organisation_id = v_far and a.action = 'organisation.billing_terms_set';
    assert v_n >= 1, 'M: setting terms must be audited at all';

    select count(*) into v_n from public.audit_log a
     where a.organisation_id = v_far
       and a.action   = 'organisation.billing_terms_set'
       and a.audience = 'operator';
    assert v_n >= 1, 'M: setting terms is an OPERATOR-audience row (founder decision 2026-08-19)';

    select count(*) into v_n from public.list_organisation_audit_log(v_far) l
     where l.action = 'organisation.billing_terms_set';
    assert v_n = 0,
        'M: an operator-audience row must not reach the school''s own audit room, got ' || v_n;

    raise notice '0137 organisation proof-of-concept deadline: all assertions passed';
end;
$$;

-- ---------------------------------------------------------------------------
-- THE SEAM, ASSERTED AS A SEAM.
--
-- delivered_at is the only evidence the billing gate accepts, and it is worth having ONLY
-- because nothing in this lane can write it. This asserts that no function shipped by this
-- lane names the column — a mechanical check on the catalogue's own copy of the bodies, so
-- a future edit that adds a self-certifying write is caught here rather than by a school
-- being charged for a warning nobody received.
-- ---------------------------------------------------------------------------
do $$
declare
    v_bad text;
begin
    select string_agg(p.proname, ', ')
      into v_bad
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('set_organisation_billing_terms',
                         '_sweep_organisation_billing_deadlines',
                         'claim_organisation_billing_notices',
                         'mark_organisation_billing_notice',
                         '_organisation_charge_summary',
                         'get_organisation_billing_terms')
       and p.prosrc ~ '(delivered_at|bounced_at|bounce_detail)\s*=';

    assert v_bad is null,
        'SEAM: this lane must never write the delivery evidence its own gate reads -- ' || v_bad;

    raise notice '0137 delivery seam: no function in this lane writes delivered_at';
end;
$$;

rollback;
