-- 0115_seat_change_requests.test.sql
--
-- The dashboard's buy chrome. IT RECORDS A REQUEST AND IT CHARGES NOBODY: there is
-- no payment rail for an Organisation, no invoice behind the button, and no RPC in
-- this wave mints or retires a seat because of it. The console button therefore
-- reads "Request these changes" and never "Buy".
--
-- Contract under test:
--   A. A request records ABSOLUTE TARGETS and a top-up AMOUNT, and the dashboard
--      surfaces the newest open one so the console can repaint the basket.
--   B. THE FLOOR IS SEATS HANDED OUT, NOT SEATS OWNED, checked PER PRODUCT because
--      photographer and streaming run out separately. The refusal names the number
--      in words, so the administrator knows how many people to take a seat back
--      from first. Asking for fewer seats than there are people holding one is a
--      request nobody could fulfil without choosing whose seat to take, and that
--      is not a stepper's decision.
--   C. THE PACK CANNOT GO DOWN. A negative top-up is refused: a prepaid pack rolls
--      over, so there is nothing a reduction could mean.
--   D. A SECOND REQUEST SUPERSEDES THE FIRST, in the same transaction, so "the
--      newest open request" is unambiguous and neither the dashboard nor an
--      operator ever has to choose between two. The superseded row is MARKED, not
--      deleted: what was asked for and then changed is a real record.
--   E. Withdraw is idempotent and admin-gated, and an unknown id is silent rather
--      than a probe into another Organisation's rows.
--   F. SETTLEMENT IS OPERATOR-ONLY AND THE GATE IS THE ACL. No client role holds
--      EXECUTE, matching credit_organisation_flow_pack.
--   G. The table is deny-all, and IT CARRIES NO MONEY. No price, no currency, no
--      amount, no invoice reference — a schema that implied one would be the first
--      step towards a button that lies to somebody spending money.
--   H. A non-admin can neither request nor withdraw.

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
    v_admin uuid := gen_random_uuid();
    v_m1    uuid := gen_random_uuid();
    v_m2    uuid := gen_random_uuid();
    v_out   uuid := gen_random_uuid();
    v_org   uuid;
    v_tok   text;
    v_req1  uuid;
    v_req2  uuid;
    v_seen  uuid;
    v_p     int;
    v_s     int;
    v_topup numeric;
    v_state text;
    v_note  text;
    v_msg   text;
    v_when  timestamptz;
    v_raised boolean;
    v_n     int;
    v_detail jsonb;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'req-admin@test.local', now()),
        (v_m1,    'req-m1@test.local',    now()),
        (v_m2,    'req-m2@test.local',    now()),
        (v_out,   'req-out@test.local',   now());
    perform pg_temp.become(v_admin); perform public.create_account('req-admin@test.local');
    perform pg_temp.become(v_m1);    perform public.create_account('req-m1@test.local');
    perform pg_temp.become(v_m2);    perform public.create_account('req-m2@test.local');
    perform pg_temp.become(v_out);   perform public.create_account('req-out@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Fernhill School', 'billing@fernhill.test');
    perform public.sync_organisation_subscription(v_org, 'req-001', 4, 3, 'org', null);

    -- A22: cohort mint retired — admit members directly for basket-setup.
    perform pg_temp.admit_org_member(v_org, v_m1);
    perform pg_temp.admit_org_member(v_org, v_m2);
    perform pg_temp.become(v_admin);

    -- ONE photographer seat and TWO streaming seats handed out, out of four and
    -- three owned. The two floors must land on DIFFERENT numbers, and different
    -- from both owned counts: with one of each, a function that checked the
    -- streaming target against the photographer count would be indistinguishable
    -- from a correct one, and every assertion below would pass while guarding
    -- nothing. (That is not hypothetical — this fixture had one of each until a
    -- mutation run showed the streaming floor was unguarded.)
    perform public.set_organisation_member_licence(v_org, v_m1, 'photographer');
    perform public.set_organisation_member_licence(v_org, v_admin, 'streaming');
    perform public.set_organisation_member_licence(v_org, v_m2, 'streaming');

    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is not null;
    assert v_n = 1, 'setup: expected exactly one photographer seat handed out, got ' || v_n;
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is not null;
    assert v_n = 2, 'setup: expected exactly two streaming seats handed out, got ' || v_n;

    -- ==================================================================
    -- A. A request records absolute targets and a top-up amount, and the dashboard
    --    hands the newest open one back for the console to repaint.
    -- ==================================================================
    v_req1 := public.request_organisation_seat_change(v_org, 8, 5, 100, 'more seats for the photo day');
    assert v_req1 is not null, 'A: the request returned no id';

    select d.request_id, d.request_photographer_seats, d.request_streaming_seats,
           d.request_pack_topup_gb, d.request_requested_at
      into v_seen, v_p, v_s, v_topup, v_when
      from public.get_organisation_dashboard(v_org) d;
    assert v_seen = v_req1, 'A: the dashboard did not surface the open request';
    assert v_p = 8, 'A: the dashboard lost the photographer target, got ' || v_p;
    assert v_s = 5, 'A: the dashboard lost the streaming target, got ' || v_s;
    assert v_topup = 100, 'A: the dashboard lost the pack top-up, got ' || v_topup;
    assert v_when is not null, 'A: the dashboard did not say when the request was made';

    --    And it is recorded as OPEN with no settlement, which is what the CHECK on
    --    the table ties together in both directions.
    select r.state, r.settled_at is null into v_state, v_raised
      from public.organisation_seat_change_request r where r.id = v_req1;
    assert v_state = 'open', 'A: a fresh request is not open, got ' || v_state;
    assert v_raised, 'A: a fresh request already carries a settlement instant';

    select a.detail into v_detail from public.audit_log a
     where a.action = 'organisation.seat_change_requested' and a.target_id = v_org;
    assert (v_detail->>'photographer_seats')::int = 8,
        'A: the audit row lost what was actually asked for';

    -- ==================================================================
    -- B. THE FLOOR IS SEATS HANDED OUT, PER PRODUCT. ONE photographer seat and
    --    TWO streaming seats are held, out of four and three owned.
    -- ==================================================================
    --    Down to the number handed out is allowed: the Organisation may shed every
    --    seat nobody is sitting in.
    v_req2 := public.request_organisation_seat_change(v_org, 1, 2, 0);
    assert v_req2 is not null, 'B: a request down to exactly the number handed out was refused';

    --    Below it is not, and the refusal names the number.
    v_raised := false; v_msg := '';
    begin perform public.request_organisation_seat_change(v_org, 0, 2, 0);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'B: a request for fewer photographer seats than are handed out was accepted';
    assert v_msg like '%1 photographer seats are handed out%',
        'B: the refusal does not name how many seats are handed out: ' || v_msg;

    --    THE STREAMING FLOOR IS ITS OWN. Asking for 1 streaming seat is BELOW the
    --    two that are handed out, but at or above the one photographer seat — so a
    --    floor that read the wrong count would let this through.
    v_raised := false; v_msg := '';
    begin perform public.request_organisation_seat_change(v_org, 1, 1, 0);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'B: a request for fewer streaming seats than are handed out was accepted';
    assert v_msg like '%2 streaming seats are handed out%',
        'B: the streaming refusal does not name how many STREAMING seats are handed out: ' || v_msg;

    --    THE TWO FLOORS ARE INDEPENDENT: a request that raises one product while
    --    the other sits on its own floor goes through.
    v_req2 := public.request_organisation_seat_change(v_org, 9, 2, 0);
    assert v_req2 is not null,
        'B: raising the photographer target while streaming sits on its floor was refused';

    --    Negative counts and nulls are refused before any of that.
    v_raised := false;
    begin perform public.request_organisation_seat_change(v_org, -1, 2, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'B: a negative photographer target was recorded';
    v_raised := false;
    begin perform public.request_organisation_seat_change(v_org, null, 2, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'B: a null seat target was recorded, which an operator could not read later';

    -- ==================================================================
    -- C. THE PACK CANNOT GO DOWN.
    -- ==================================================================
    v_raised := false; v_msg := '';
    begin perform public.request_organisation_seat_change(v_org, 4, 3, -10);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'C: a negative Flow pack top-up was recorded';
    assert v_msg like '%cannot be reduced%' or v_msg like '%cannot be negative%',
        'C: the refusal does not explain that a pack rolls over: ' || v_msg;

    -- ==================================================================
    -- D. A SECOND REQUEST SUPERSEDES THE FIRST. Several have been made above; at
    --    most ONE may still be open, and the dashboard must see that one.
    -- ==================================================================
    select count(*) into v_n from public.organisation_seat_change_request r
     where r.organisation_id = v_org and r.state = 'open';
    assert v_n = 1,
        'D: ' || v_n || ' requests are open at once; the dashboard would have to choose between them';

    select r.state, r.settled_note into v_state, v_note
      from public.organisation_seat_change_request r where r.id = v_req1;
    assert v_state = 'withdrawn',
        'D: the superseded request was not marked, got ' || v_state;
    assert v_note = 'superseded',
        'D: the superseded request does not say why it closed, got ' || coalesce(v_note, '<null>');
    assert exists (select 1 from public.organisation_seat_change_request r
                    where r.id = v_req1),
        'D: the superseded request was deleted; what was asked for and then changed is a real record';

    select d.request_id into v_seen from public.get_organisation_dashboard(v_org) d;
    assert v_seen = v_req2, 'D: the dashboard is showing a superseded request';

    -- ==================================================================
    -- E. WITHDRAW IS IDEMPOTENT, and an unknown id is silent.
    -- ==================================================================
    perform public.withdraw_organisation_seat_change_request(v_req2);
    select r.state into v_state from public.organisation_seat_change_request r where r.id = v_req2;
    assert v_state = 'withdrawn', 'E: withdraw did not close the request, got ' || v_state;

    --    Twice is not an error, and does not re-stamp anything.
    perform public.withdraw_organisation_seat_change_request(v_req2);
    select count(*) into v_n from public.organisation_seat_change_request r
     where r.organisation_id = v_org and r.state = 'open';
    assert v_n = 0, 'E: a withdrawn request came back, open = ' || v_n;

    select d.request_id into v_seen from public.get_organisation_dashboard(v_org) d;
    assert v_seen is null, 'E: the dashboard still shows a withdrawn request';

    --    An unknown id returns quietly. Raising "no such request" would let anybody
    --    probe for the existence of another Organisation's rows.
    perform public.withdraw_organisation_seat_change_request(gen_random_uuid());

    -- ==================================================================
    -- F. SETTLEMENT IS OPERATOR-ONLY AND THE GATE IS THE ACL.
    -- ==================================================================
    assert not has_function_privilege('authenticated',
             'public.settle_organisation_seat_change_request(uuid, text)', 'EXECUTE'),
        'F: authenticated can settle a seat-change request';
    assert not has_function_privilege('anon',
             'public.settle_organisation_seat_change_request(uuid, text)', 'EXECUTE'),
        'F: anon can settle a seat-change request';
    assert not has_function_privilege('public',
             'public.settle_organisation_seat_change_request(uuid, text)', 'EXECUTE'),
        'F: PUBLIC can settle a seat-change request';

    --    ...and the two an admin genuinely needs ARE granted, so the block above
    --    cannot pass by everything simply being locked.
    assert has_function_privilege('authenticated',
             'public.request_organisation_seat_change(uuid, integer, integer, numeric, text)', 'EXECUTE'),
        'F: an admin cannot record a seat-change request';
    assert has_function_privilege('authenticated',
             'public.withdraw_organisation_seat_change_request(uuid)', 'EXECUTE'),
        'F: an admin cannot withdraw their own seat-change request';
    assert not has_function_privilege('anon',
             'public.request_organisation_seat_change(uuid, integer, integer, numeric, text)', 'EXECUTE'),
        'F: anon can record a seat-change request';

    -- ==================================================================
    -- G. DENY-ALL, AND NO MONEY ANYWHERE IN THE SHAPE.
    -- ==================================================================
    assert not has_table_privilege('authenticated', 'public.organisation_seat_change_request', 'SELECT'),
        'G: authenticated can read seat-change requests directly';
    assert not has_table_privilege('authenticated', 'public.organisation_seat_change_request', 'INSERT'),
        'G: authenticated can write seat-change requests directly';
    assert not has_table_privilege('anon', 'public.organisation_seat_change_request', 'SELECT'),
        'G: anon can read seat-change requests directly';
    assert (select relrowsecurity from pg_class
             where oid = 'public.organisation_seat_change_request'::regclass),
        'G: row level security is off on the seat-change request table';

    --    THE TABLE CARRIES NO MONEY. This is structural on purpose: the button
    --    over this table says "Request these changes", and a price column is how
    --    that quietly becomes "Buy" in a later wave without anybody deciding to.
    select count(*) into v_n from information_schema.columns c
     where c.table_schema = 'public'
       and c.table_name   = 'organisation_seat_change_request'
       and (c.column_name ~ 'price|amount|currency|cost|invoice|charge|payment'
            and c.column_name <> 'flow_pack_topup_gb');
    assert v_n = 0,
        'G: the seat-change request table grew a money column; there is no payment rail and the schema must not imply one';

    -- ==================================================================
    -- H. A non-admin can neither request nor withdraw.
    -- ==================================================================
    perform pg_temp.become(v_m1);
    v_raised := false;
    begin perform public.request_organisation_seat_change(v_org, 9, 9, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'H: an ordinary member recorded a seat-change request';

    perform pg_temp.become(v_admin);
    v_req1 := public.request_organisation_seat_change(v_org, 6, 4, 50);
    perform pg_temp.become(v_out);
    v_raised := false;
    begin perform public.withdraw_organisation_seat_change_request(v_req1);
    exception when others then v_raised := true; end;
    assert v_raised, 'H: a stranger withdrew an Organisation''s seat-change request';
    perform pg_temp.become(v_admin);
    select r.state into v_state from public.organisation_seat_change_request r where r.id = v_req1;
    assert v_state = 'open', 'H: the refused withdrawal still closed the request, got ' || v_state;

    --    And a stranger sees no dashboard at all, so they cannot read the request
    --    through the front door either.
    perform pg_temp.become(v_out);
    select count(*) into v_n from public.get_organisation_dashboard(v_org);
    assert v_n = 0, 'H: a stranger read the dashboard, and with it the open request';

    raise notice '0115 seat change requests: all assertions passed';
end $$;

rollback;
