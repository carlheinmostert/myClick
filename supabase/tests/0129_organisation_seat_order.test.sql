-- 0129_organisation_seat_order.test.sql
--
-- THE ORDER. The Licences page's button provisions the seats and records a priced,
-- immutable row to be invoiced on terms. This is the first thing in the schema that
-- mints a seat for a signed-in administrator with no receipt anywhere, so most of
-- what is asserted below is about the guarantees that make that safe.
--
-- Contract under test:
--   A. ONE COPY OF THE ARITHMETIC. _quote_organisation_seat_money reproduces
--      get_organisation_billing EXACTLY at the current counts -- every money column,
--      not a total -- because the page prints both side by side and a cent of
--      disagreement is the failure this whole shape exists to prevent. And the two
--      identities a human checks with a pen hold at a discount chosen to force
--      rounding at every step.
--   B. THE QUOTE ANSWERS A HYPOTHETICAL and moves no money: seats, pack and balance
--      are all untouched afterwards. It echoes back the counts it was asked about.
--   C. AN ORDER PROVISIONS IMMEDIATELY. Seats exist the moment it returns, the
--      billing read agrees, and the order row carries the QUOTED rates -- not merely
--      the totals -- so it can still be explained after a rate change.
--   D. THE CONCURRENCY GUARD. An order carrying stale seat counts is refused with
--      40001 and writes NOTHING; the guard cannot be skipped by omitting it.
--   E. THE FLOOR IS SEATS OUT OF THE POOL (0117), per product, and a held seat is
--      never the one retired.
--   F. THE SOFT CAP IS AN ALERT, NOT A BRAKE. An over-cap order still provisions, is
--      flagged on the row, and appends its own audit action for an operator.
--   G. AN ORDER IS IMMUTABLE ONCE PLACED, enforced on the TABLE: the quoted money
--      cannot be edited and the row cannot be deleted, even with the service role.
--   H. THREE STATES AND OVERDUE IS DERIVED. placed -> invoiced -> paid; overdue
--      appears from the invoice date with nothing running; a replay does not
--      re-stamp the invoice date and therefore cannot undo an overdue.
--   I. THE PACK GOES THROUGH ITS ONE WRITER, and the top-up history reads back with
--      Paid derived at gb x the flat rate and no amount stored anywhere.
--   J. THE GRANTS, FROM pg_proc. The 0018 scar: a NULL proacl is the PostgreSQL
--      default, which for a function in `public` on Supabase is EXECUTE to PUBLIC.
--      sync_organisation_subscription is STILL granted to nobody -- this wave adds a
--      minting path and must not have opened that one.
--   K. THE TABLE IS DENY-ALL and an open seat-change REQUEST is superseded by an
--      order, so the console never chases a request for seats already held.
--   L. NON-ADMINS SEE AND DO NOTHING.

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
    v_admin    uuid := gen_random_uuid();
    v_member   uuid := gen_random_uuid();
    v_seated   uuid := gen_random_uuid();
    v_invitee  uuid := gen_random_uuid();
    v_stranger uuid := gen_random_uuid();
    v_org      uuid;
    v_inv      uuid;
    v_order    uuid;
    v_order2   uuid;
    v_big      uuid;
    b          record;
    q          record;
    o          record;
    t          record;
    v_n        int;
    v_gb       numeric;
    v_when     timestamptz;
    v_raised   boolean;
    v_msg      text;
    v_code     text;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'ord-admin@test.local',    now()),
        (v_member,   'ord-member@test.local',   now()),
        (v_seated,   'ord-seated@test.local',   now()),
        (v_invitee,  'ord-invitee@test.local',  now()),
        (v_stranger, 'ord-stranger@test.local', now());
    perform pg_temp.become(v_admin);    perform public.create_account('ord-admin@test.local');
    perform pg_temp.become(v_member);   perform public.create_account('ord-member@test.local');
    perform pg_temp.become(v_seated);   perform public.create_account('ord-seated@test.local');
    perform pg_temp.become(v_invitee);  perform public.create_account('ord-invitee@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('ord-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Pinelands High', 'bursar@pinelands.test');
    -- EIGHT and TWENTY: the worked example in the design document §4.1 and §4.2, so
    -- this test and that document can be read against each other.
    perform public.sync_organisation_subscription(v_org, 'ord-001', 8, 20, 'org', null);
    perform pg_temp.admit_org_member(v_org, v_member);
    perform pg_temp.admit_org_member(v_org, v_seated);
    perform pg_temp.become(v_admin);

    -- ==================================================================
    -- A. ONE COPY OF THE ARITHMETIC.
    -- ==================================================================
    --    7.77% is chosen to force rounding at every step: 7.77% of R1772.00 is
    --    R137.6844, four decimals, which is exactly the case a parallel-rounding
    --    implementation gets individually right and collectively wrong.
    perform public.set_organisation_discount(v_org, 7.77);

    select * into b from public.get_organisation_billing(v_org);
    select * into q from public._quote_organisation_seat_money(v_org, 8, 20, 0);

    assert q.monthly_subtotal_ex_vat = b.monthly_subtotal_ex_vat
       and q.monthly_discount_ex_vat = b.monthly_discount_ex_vat
       and q.monthly_net_ex_vat      = b.monthly_net_ex_vat
       and q.monthly_vat_amount      = b.monthly_vat_amount
       and q.monthly_total_incl_vat  = b.monthly_total_incl_vat,
        'A: the quote and the billing read disagree about the money at the SAME counts -- ' ||
        q.monthly_total_incl_vat || ' against ' || b.monthly_total_incl_vat;
    assert q.photographer_monthly_ex_vat = b.photographer_monthly_ex_vat
       and q.streaming_monthly_ex_vat    = b.streaming_monthly_ex_vat
       and q.photographer_unit_ex_vat    = b.photographer_unit_ex_vat
       and q.streaming_unit_ex_vat       = b.streaming_unit_ex_vat
       and q.discount_percent            = b.discount_percent
       and q.discount_applies            = b.discount_applies
       and q.vat_rate_percent            = b.vat_rate_percent,
        'A: the quote and the billing read disagree about a line, a unit price or a rate';

    --    The literals, so the shape above cannot pass by both being wrong together.
    assert b.monthly_subtotal_ex_vat = 1772.00, 'A: the subtotal should be R1772.00, got ' || b.monthly_subtotal_ex_vat;
    assert b.monthly_discount_ex_vat = 137.68,  'A: 7.77% of R1772.00 rounds to R137.68, got ' || b.monthly_discount_ex_vat;
    assert b.monthly_net_ex_vat      = 1634.32, 'A: the net should be R1634.32, got ' || b.monthly_net_ex_vat;
    assert b.monthly_vat_amount      = 245.15,  'A: VAT on R1634.32 rounds to R245.15, got ' || b.monthly_vat_amount;
    assert b.monthly_total_incl_vat  = 1879.47, 'A: the total should be R1879.47, got ' || b.monthly_total_incl_vat;

    --    THE TWO IDENTITIES A HUMAN CHECKS WITH A PEN, on the HYPOTHETICAL as well.
    select * into q from public._quote_organisation_seat_money(v_org, 11, 20, 250);
    assert q.monthly_subtotal_ex_vat - q.monthly_discount_ex_vat = q.monthly_net_ex_vat,
        'A: subtotal minus discount does not equal the net on a quote -- the pending line will not add up';
    assert q.monthly_net_ex_vat + q.monthly_vat_amount = q.monthly_total_incl_vat,
        'A: net plus VAT does not equal the total on a quote';
    assert q.pack_subtotal_ex_vat + q.pack_vat_amount = q.pack_total_incl_vat,
        'A: the pack lines do not add up';

    --    THE DISCOUNT IS SEATS ONLY (founder decision, settling design §12 q7). 250 GB
    --    at the flat R0.50 is R125.00 net, and the 7.77% never touches it.
    assert q.pack_subtotal_ex_vat = 125.00,
        'A: 250 GB at the flat R0.50/GB is R125.00 -- the discount reached a Flow pack, got ' || q.pack_subtotal_ex_vat;

    --    AND NO MONEY FIGURE CARRIES MORE THAN TWO DECIMALS.
    assert q.monthly_subtotal_ex_vat = round(q.monthly_subtotal_ex_vat, 2)
       and q.monthly_discount_ex_vat = round(q.monthly_discount_ex_vat, 2)
       and q.monthly_net_ex_vat      = round(q.monthly_net_ex_vat, 2)
       and q.monthly_vat_amount      = round(q.monthly_vat_amount, 2)
       and q.monthly_total_incl_vat  = round(q.monthly_total_incl_vat, 2)
       and q.pack_subtotal_ex_vat    = round(q.pack_subtotal_ex_vat, 2)
       and q.pack_total_incl_vat     = round(q.pack_total_incl_vat, 2),
        'A: a quoted money figure carries more than two decimals, so a rendered figure and a computed one differ';

    -- ==================================================================
    -- B. THE QUOTE ANSWERS A HYPOTHETICAL AND MOVES NOTHING.
    -- ==================================================================
    select * into q from public.quote_organisation_seat_order(v_org, 11, 20, 250);
    assert q.organisation_id = v_org, 'B: no quote row for the admin of an active organisation';
    --    IT ECHOES BACK WHAT IT WAS ASKED, so a console that fired several quotes can
    --    tell which answer belongs to what is on screen rather than trusting order.
    assert q.photographer_seats = 11 and q.streaming_seats = 20 and q.pack_gb = 250,
        'B: the quote does not echo the counts it was asked about';

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 8 and b.streaming_seats_owned = 20,
        'B: asking what eleven seats would cost changed how many seats exist';
    assert b.monthly_total_incl_vat = 1879.47,
        'B: a quote moved the standing monthly commitment';

    -- ==================================================================
    -- C. AN ORDER PROVISIONS IMMEDIATELY, AND RECORDS THE RATES IT WAS QUOTED AT.
    -- ==================================================================
    v_order := public.place_organisation_seat_order(v_org, 11, 20, 8, 20, 0, 'photo day');
    assert v_order is not null, 'C: the order returned no id';

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 11,
        'C: the seats are not live -- an order that provisions immediately left ' ||
        b.photographer_seats_owned || ' photographer seats';
    assert b.photographer_seats_available = 11,
        'C: the three new seats are not in the pool, available reads ' || b.photographer_seats_available;

    select * into o from public.list_organisation_seat_orders(v_org) limit 1;
    assert o.id = v_order, 'C: the order does not read back';
    assert o.photographer_seats_before = 8 and o.photographer_seats_after = 11,
        'C: the order lost either end of what it did';
    assert o.photographer_seats_delta = 3,
        'C: the delta is not derived from the two ends, got ' || o.photographer_seats_delta;
    assert o.streaming_seats_delta = 0, 'C: a product nobody changed shows a delta';
    assert o.state = 'placed', 'C: a fresh order is not placed, got ' || o.state;
    assert o.invoiced_at is null and o.paid_at is null and o.invoice_number is null,
        'C: a fresh order already carries an invoice';
    assert not o.is_overdue, 'C: an order nobody has invoiced is overdue';

    --    THE RATES, NOT ONLY THE TOTALS. _vat_rate_percent() is a bare constant with
    --    no date argument, so a stored rate is the only thing that lets this row be
    --    explained line by line after the statutory rate moves.
    assert o.vat_rate_percent = 15 and o.discount_percent = 7.77,
        'C: the order did not store the rates it was quoted at';
    assert o.photographer_unit_ex_vat = 99.00 and o.streaming_unit_ex_vat = 49.00
       and o.flow_gb_unit_ex_vat = 0.50,
        'C: the order did not store the unit prices it was quoted at';
    assert o.monthly_subtotal_ex_vat - o.monthly_discount_ex_vat = o.monthly_net_ex_vat
       and o.monthly_net_ex_vat + o.monthly_vat_amount = o.monthly_total_incl_vat,
        'C: the stored order lines do not add up';
    assert o.monthly_total_incl_vat = b.monthly_total_incl_vat,
        'C: the order recorded a monthly total the billing read disagrees with -- ' ||
        o.monthly_total_incl_vat || ' against ' || b.monthly_total_incl_vat;

    --    A LATER DISCOUNT CHANGE DOES NOT RESTATE A PLACED ORDER. Same discipline as
    --    commission_accrual: the row is a fact about a past moment.
    perform public.set_organisation_discount(v_org, 50);
    select * into o from public.list_organisation_seat_orders(v_org) limit 1;
    assert o.discount_percent = 7.77,
        'C: changing the discount rewrote an order already placed, got ' || o.discount_percent;
    perform public.set_organisation_discount(v_org, 7.77);

    --    AN ORDER THAT BUYS NOTHING IS REFUSED.
    v_raised := false;
    begin perform public.place_organisation_seat_order(v_org, 11, 20, 11, 20, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'C: an order that changes nothing was recorded';

    -- ==================================================================
    -- D. THE CONCURRENCY GUARD.
    -- ==================================================================
    --    The page was showing 8 owned; 11 are owned now. This is the stale-page case,
    --    and it matters more than it did under the request framing: the same absolute
    --    target now provisions immediately and the order cannot be withdrawn, so
    --    accepting it would silently retire seats a colleague had just bought.
    v_raised := false; v_msg := ''; v_code := '';
    begin perform public.place_organisation_seat_order(v_org, 9, 20, 8, 20, 0);
    exception when others then
        v_raised := true; v_msg := sqlerrm; v_code := sqlstate;
    end;
    assert v_raised, 'D: an order carrying stale seat counts was accepted';
    assert v_code = '40001',
        'D: the stale-page refusal is not a serialisation failure, so the console cannot tell it from a real refusal: ' || v_code;
    assert v_msg like '%11 photographer%' and v_msg like '%8 and 20 this page was showing%',
        'D: the refusal does not name both what is true and what the page believed: ' || v_msg;

    --    AND IT WROTE NOTHING.
    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 11,
        'D: the refused order still moved the seats, leaving ' || b.photographer_seats_owned;
    select count(*)::int into v_n from public.organisation_seat_order r where r.organisation_id = v_org;
    assert v_n = 1, 'D: the refused order still wrote a row, orders = ' || v_n;

    --    THE GUARD CANNOT BE SKIPPED. Nulls mean "provision blind", which is the act
    --    the argument exists to prevent, so they are refused rather than defaulted.
    v_raised := false; v_msg := '';
    begin perform public.place_organisation_seat_order(v_org, 12, 20, null, 20, 0);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'D: an order with no expected counts provisioned blind';
    assert v_msg like '%the page was showing%',
        'D: the refusal does not explain why the counts are required: ' || v_msg;

    -- ==================================================================
    -- E. THE FLOOR IS SEATS OUT OF THE POOL (0117), PER PRODUCT.
    -- ==================================================================
    --    ONE photographer seat assigned and ONE held for somebody invited. The two
    --    halves must both raise the floor, and they must raise it to TWO -- a floor
    --    that counted only the assignee would let an order retire the reservation and
    --    the invitee would arrive to a seat that no longer exists.
    perform public.set_organisation_member_licence(v_org, v_seated, 'photographer');
    select i.invitation_id into v_inv
      from public.invite_organisation_members_by_email(v_org, array['ord-invitee@test.local']) i;
    assert v_inv is not null, 'E: precondition -- the invitation should have been minted';
    perform public.set_organisation_invitation_licence(v_org, v_inv, 'photographer');

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_assigned = 1 and b.photographer_seats_held = 1
       and b.photographer_seats_available = 9,
        'E: precondition -- expected 1 assigned, 1 held, 9 available out of 11';

    --    Down to exactly the floor is allowed: every seat nobody is holding may go.
    v_order2 := public.place_organisation_seat_order(v_org, 2, 20, 11, 20, 0);
    assert v_order2 is not null, 'E: an order down to exactly the seats out of the pool was refused';

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 2,
        'E: the retirement did not happen, owned reads ' || b.photographer_seats_owned;
    --    AND THE TWO THAT SURVIVED ARE THE RIGHT TWO. Deleting a held seat SUCCEEDS,
    --    it just eats the wrong row, so a row-count check would not catch it.
    assert b.photographer_seats_assigned = 1 and b.photographer_seats_held = 1,
        'E: the surplus retirement ate an assigned or a held seat -- assigned ' ||
        b.photographer_seats_assigned || ', held ' || b.photographer_seats_held;

    --    Below the floor is refused, and the refusal names the number.
    v_raised := false; v_msg := '';
    begin perform public.place_organisation_seat_order(v_org, 1, 20, 2, 20, 0);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'E: an order below the seats out of the pool was accepted';
    assert v_msg like '%2 photographer seats are handed out or held%',
        'E: the refusal does not name how many seats are out of the pool: ' || v_msg;

    --    THE TWO PRODUCTS FLOOR INDEPENDENTLY. Streaming has none out of the pool, so
    --    it may go to zero while photographer sits on a floor of two.
    v_order2 := public.place_organisation_seat_order(v_org, 2, 0, 2, 20, 0);
    select * into b from public.get_organisation_billing(v_org);
    assert b.streaming_seats_owned = 0 and b.photographer_seats_owned = 2,
        'E: the two products did not floor independently';
    assert b.monthly_subtotal_ex_vat = 198.00,
        'E: 2 photographer seats at R99 and no streaming is R198.00, got ' || b.monthly_subtotal_ex_vat;

    -- ==================================================================
    -- F. THE SOFT CAP IS AN ALERT, NOT A BRAKE.
    -- ==================================================================
    --    60 photographer seats at R99 is R5940 net; at 7.77% off and 15% VAT that is
    --    well past R5 000 gross. The order must still go through.
    v_big := public.place_organisation_seat_order(v_org, 60, 0, 2, 0, 0);
    assert v_big is not null, 'F: an over-cap order was refused -- the cap is an alert, not a brake';

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 60,
        'F: the over-cap order did not provision, owned reads ' || b.photographer_seats_owned;

    select * into o from public.list_organisation_seat_orders(v_org) limit 1;
    assert o.id = v_big, 'F: the newest order is not the one just placed';
    assert o.exceeds_soft_cap,
        'F: an order taking the monthly gross past the cap is not flagged, total ' ||
        o.monthly_total_incl_vat;
    assert o.monthly_total_incl_vat > 5000,
        'F: the fixture does not actually cross the cap, total ' || o.monthly_total_incl_vat;

    --    AND THE OPERATOR HAS SOMETHING TO FIND. A separate ACTION rather than a
    --    field inside a jsonb blob, so "which schools crossed the cap" is a filter.
    --    A41: ONE row now, where this used to assert one in each of two logs. The two
    --    assertions are kept and re-aimed rather than collapsed into one, because they
    --    were never the same claim: the first is that the flag EXISTS as its own action,
    --    the second is that the Organisation can SEE it. A single row satisfying both is
    --    the merge working; a single row satisfying only the first would be the flag going
    --    operator-only without anybody noticing.
    select count(*)::int into v_n from public.audit_log a
     where a.action = 'organisation.seat_order_over_soft_cap' and a.target_id = v_org;
    assert v_n = 1, 'F: the over-cap order raised no operator flag, rows = ' || v_n;
    select count(*)::int into v_n from public.audit_log a
     where a.action = 'organisation.seat_order_over_soft_cap'
       and a.organisation_id = v_org and a.audience = 'organisation';
    assert v_n = 1, 'F: the over-cap flag is invisible to the Organisation, rows = ' || v_n;

    --    An order INSIDE the cap is not flagged, so the assertion above is not passing
    --    for a flag that is simply always on.
    select * into o from public.list_organisation_seat_orders(v_org) offset 1 limit 1;
    assert not o.exceeds_soft_cap, 'F: an order well inside the cap was flagged too';

    -- ==================================================================
    -- G. AN ORDER IS IMMUTABLE ONCE PLACED, ENFORCED ON THE TABLE.
    -- ==================================================================
    --    This block runs as the OWNER (the test session), not through an RPC. That is
    --    the point: the guarantee has to survive an operator with a psql prompt, not
    --    only a function that chooses to behave.
    v_raised := false; v_msg := '';
    begin
        update public.organisation_seat_order set monthly_total_incl_vat = 1.00 where id = v_order;
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'G: the quoted money on a placed order was edited';
    assert v_msg like '%immutable once placed%',
        'G: the refusal does not say what rule was broken: ' || v_msg;

    v_raised := false;
    begin
        update public.organisation_seat_order set photographer_seats_after = 99 where id = v_order;
    exception when others then v_raised := true; end;
    assert v_raised, 'G: what an order bought was edited after it was placed';

    v_raised := false; v_msg := '';
    begin delete from public.organisation_seat_order where id = v_order;
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'G: an order was deleted -- it is the record of seats that are still live';
    assert v_msg like '%cannot be deleted%',
        'G: the delete refusal does not explain itself: ' || v_msg;

    --    THE LINES ADD UP BY CONSTRAINT, not merely because the writer got it right.
    v_raised := false;
    begin
        insert into public.organisation_seat_order (
            organisation_id, photographer_seats_before, streaming_seats_before,
            photographer_seats_after, streaming_seats_after,
            vat_rate_percent, discount_percent,
            photographer_unit_ex_vat, streaming_unit_ex_vat, flow_gb_unit_ex_vat,
            monthly_subtotal_ex_vat, monthly_discount_ex_vat, monthly_net_ex_vat,
            monthly_vat_amount, monthly_total_incl_vat, soft_cap_amount_incl_vat)
        values (v_org, 0, 0, 1, 0, 15, 0, 99, 49, 0.5,
                99.00, 0.00, 99.00, 14.85, 200.00, 5000.00);
    exception when others then v_raised := true; end;
    assert v_raised, 'G: an order whose printed lines do not add up was accepted';

    --    AND NEITHER DOES AN INVOICED ROW WITH NO INVOICE DATE, which would be
    --    permanently and silently not overdue.
    v_raised := false;
    begin
        update public.organisation_seat_order set state = 'invoiced' where id = v_order;
    exception when others then v_raised := true; end;
    assert v_raised, 'G: an order was marked invoiced with no invoice instant';

    -- ==================================================================
    -- H. THREE STATES, AND OVERDUE IS DERIVED.
    -- ==================================================================
    perform public.settle_organisation_seat_order(v_order, 'invoiced', 'INV-0001');
    select * into o from public.list_organisation_seat_orders(v_org) where id = v_order;
    assert o.state = 'invoiced' and o.invoice_number = 'INV-0001',
        'H: the invoice was not recorded, state ' || o.state;
    assert o.invoiced_at is not null and o.due_at is not null,
        'H: an invoiced order carries no invoice instant or due date';
    assert not o.is_overdue, 'H: an order invoiced a moment ago is already overdue';

    --    OVERDUE ARRIVES FROM THE DATE, WITH NOTHING RUNNING. No cron walks unpaid
    --    orders; a stored flag would read "not overdue" forever.
    update public.organisation_seat_order
       set invoiced_at = now() - interval '45 days' where id = v_order;
    select * into o from public.list_organisation_seat_orders(v_org) where id = v_order;
    assert o.is_overdue, 'H: an invoice 45 days old on 30-day terms is not overdue';
    assert o.days_overdue between 14 and 16,
        'H: 45 days on 30-day terms is about 15 days overdue, got ' || o.days_overdue;

    --    A REPLAY DOES NOT RE-STAMP, so it cannot undo an overdue that has arrived.
    -- Aliased `x` rather than `o`: `o` is a record VARIABLE in this block, and a
    -- table alias of the same name makes every column reference ambiguous.
    select x.invoiced_at into v_when from public.list_organisation_seat_orders(v_org) x where x.id = v_order;
    perform public.settle_organisation_seat_order(v_order, 'invoiced', null);
    select * into o from public.list_organisation_seat_orders(v_org) where id = v_order;
    assert o.invoiced_at = v_when,
        'H: re-marking an order invoiced moved its invoice date and undid the overdue';
    assert o.invoice_number = 'INV-0001',
        'H: a replay with no invoice number erased the one already recorded';
    assert o.is_overdue, 'H: the replay cleared the overdue';

    perform public.settle_organisation_seat_order(v_order, 'paid', null);
    select * into o from public.list_organisation_seat_orders(v_org) where id = v_order;
    assert o.state = 'paid' and o.paid_at is not null, 'H: the order was not marked paid';
    assert not o.is_overdue, 'H: a paid order is still overdue';

    --    BACKWARDS IS REFUSED. Un-paying an order is a credit note, and no such
    --    document exists.
    v_raised := false;
    begin perform public.settle_organisation_seat_order(v_order, 'invoiced', null);
    exception when others then v_raised := true; end;
    assert v_raised, 'H: a paid order was walked back to invoiced';

    --    An unknown id RAISES here, unlike the admin-reachable withdraw path: this is
    --    service-role only, so there is nothing to probe for, and an operator who
    --    mistyped an id must not be left believing an invoice was recorded.
    v_raised := false;
    begin perform public.settle_organisation_seat_order(gen_random_uuid(), 'paid', null);
    exception when others then v_raised := true; end;
    assert v_raised, 'H: settling an unknown order passed quietly';

    -- ==================================================================
    -- I. THE PACK GOES THROUGH ITS ONE WRITER, AND "PAID" IS DERIVED.
    -- ==================================================================
    select coalesce(k.balance_gb, 0) into v_gb
      from public.organisation_flow_pack k where k.organisation_id = v_org;
    assert coalesce(v_gb, 0) = 0, 'I: precondition -- the pack should be empty';

    v_order2 := public.place_organisation_seat_order(v_org, 60, 0, 60, 0, 250, null);
    select k.balance_gb into v_gb
      from public.organisation_flow_pack k where k.organisation_id = v_org;
    assert v_gb = 250, 'I: the order did not credit the pack, balance ' || coalesce(v_gb::text, '<null>');

    select * into t from public.list_organisation_flow_topups(v_org) limit 1;
    assert t.gb = 250, 'I: the top-up history lost the size, got ' || coalesce(t.gb::text, '<null>');
    --    PAID IS gb x THE FLAT RATE, computed from the rate card, stored nowhere.
    assert t.amount_ex_vat = 125.00,
        'I: 250 GB at the flat R0.50/GB is R125.00, got ' || t.amount_ex_vat;
    assert t.vat_amount = 18.75 and t.amount_incl_vat = 143.75,
        'I: the top-up VAT lines are wrong -- ' || t.vat_amount || ' / ' || t.amount_incl_vat;
    assert t.expires_at is not null,
        'I: the history does not carry the runway this credit set, which is the reason it exists';
    assert t.balance_after_gb = 250,
        'I: the history lost the balance the credit settled to';

    --    AND NOTHING ON THE CREDIT PATH STORES AN AMOUNT. The Paid column is derived
    --    precisely because the discount is seats only and the rate is flat.
    select count(*)::int into v_n from information_schema.columns c
     where c.table_schema = 'public'
       and c.table_name   = 'organisation_flow_pack'
       -- charged_from is excluded by name, exactly as 0115 excludes
       -- flow_pack_topup_gb from its own guard: it is a PERIOD ANCHOR, the lower
       -- bound of the window the available helper sums overflow across, and it
       -- carries no money at all.
       and c.column_name ~ 'price|amount|currency|cost|charge|payment'
       and c.column_name <> 'charged_from';
    assert v_n = 0,
        'I: the flow pack grew a money column; the top-up price is derivable and must stay derived';

    -- ==================================================================
    -- K. DENY-ALL, AND AN OPEN REQUEST IS SUPERSEDED BY AN ORDER.
    -- ==================================================================
    assert not has_table_privilege('authenticated', 'public.organisation_seat_order', 'SELECT'),
        'K: authenticated can read seat orders directly';
    assert not has_table_privilege('authenticated', 'public.organisation_seat_order', 'INSERT'),
        'K: authenticated can write seat orders directly';
    assert not has_table_privilege('authenticated', 'public.organisation_seat_order', 'UPDATE'),
        'K: authenticated can edit seat orders directly';
    assert not has_table_privilege('anon', 'public.organisation_seat_order', 'SELECT'),
        'K: anon can read seat orders';
    assert (select relrowsecurity from pg_class
             where oid = 'public.organisation_seat_order'::regclass),
        'K: row level security is off on the seat order table';

    perform pg_temp.become(v_admin);
    perform public.request_organisation_seat_change(v_org, 70, 0, 0, 'the old way');
    select count(*)::int into v_n from public.organisation_seat_change_request r
     where r.organisation_id = v_org and r.state = 'open';
    assert v_n = 1, 'K: precondition -- one open request';

    perform public.place_organisation_seat_order(v_org, 61, 0, 60, 0, 0, null);
    select count(*)::int into v_n from public.organisation_seat_change_request r
     where r.organisation_id = v_org and r.state = 'open';
    assert v_n = 0,
        'K: an order left an open request behind, so the console would still say "we have not come back to you yet" about seats the school is holding';

    -- ==================================================================
    -- L. NON-ADMINS SEE AND DO NOTHING.
    -- ==================================================================
    perform pg_temp.become(v_member);
    select count(*)::int into v_n from public.list_organisation_seat_orders(v_org);
    assert v_n = 0, 'L: an ordinary member read the Organisation''s orders, got ' || v_n || ' rows';
    select count(*)::int into v_n from public.quote_organisation_seat_order(v_org, 99, 99, 0);
    assert v_n = 0, 'L: an ordinary member priced an order, got ' || v_n || ' rows';
    select count(*)::int into v_n from public.list_organisation_flow_topups(v_org);
    assert v_n = 0, 'L: an ordinary member read the top-up history, got ' || v_n || ' rows';

    v_raised := false;
    begin perform public.place_organisation_seat_order(v_org, 99, 0, 61, 0, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'L: an ordinary member placed an order and minted seats';

    perform pg_temp.become(v_stranger);
    select count(*)::int into v_n from public.list_organisation_seat_orders(v_org);
    assert v_n = 0, 'L: a stranger read the Organisation''s orders';
    v_raised := false;
    begin perform public.place_organisation_seat_order(v_org, 99, 0, 61, 0, 0);
    exception when others then v_raised := true; end;
    assert v_raised, 'L: a stranger placed an order';

    perform pg_temp.become(v_admin);
    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_owned = 61,
        'L: a refused order still moved the seats, owned reads ' || b.photographer_seats_owned;

    raise notice '0129 organisation seat order: all assertions passed';
end $$;

-- ======================================================================
-- J. THE GRANTS, ASKED OF pg_proc RATHER THAN OF THE MIGRATION TEXT.
--
-- 0089's argument: a revoke statement can be syntactically valid, execute without
-- error, and change nothing observable. So this enumerates OUTCOMES.
-- ======================================================================
do $$
declare
    v_acl    aclitem[];
    v_public boolean;
    r        record;
begin
    -- The three client-facing reads and the one client-facing write.
    for r in select unnest(array[
                 'public.quote_organisation_seat_order(uuid, integer, integer, numeric)',
                 'public.list_organisation_seat_orders(uuid)',
                 'public.list_organisation_flow_topups(uuid)',
                 'public.place_organisation_seat_order(uuid, integer, integer, integer, integer, numeric, text)'
             ]) as sig loop

        --  proacl NOT NULL. A null proacl is the PostgreSQL default, which for a
        --  function in `public` on Supabase is EXECUTE to PUBLIC -- the 0018 shape,
        --  where create_account sat anon-executable for fourteen migrations.
        select p.proacl into v_acl from pg_proc p where p.oid = r.sig::regprocedure;
        assert v_acl is not null,
            'J: ' || r.sig || ' has a NULL proacl -- it is running on the PostgreSQL default (the 0018 shape)';

        select bool_or(a.grantee = 0) into v_public
          from pg_proc p cross join lateral aclexplode(p.proacl) a
         where p.oid = r.sig::regprocedure;
        assert not coalesce(v_public, false), 'J: ' || r.sig || ' carries a grant to PUBLIC';

        assert not has_function_privilege('anon', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is executable by anon';
        assert not has_function_privilege('public', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is executable by PUBLIC';
        assert has_function_privilege('authenticated', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is NOT executable by authenticated -- the console cannot call it';
    end loop;

    -- The internals and the operator close-out are reachable by nobody.
    for r in select unnest(array[
                 'public._quote_organisation_seat_money(uuid, integer, integer, numeric)',
                 'public._soft_cap_amount_incl_vat()',
                 'public.organisation_seat_order_is_immutable()',
                 'public.settle_organisation_seat_order(uuid, text, text)'
             ]) as sig loop
        select p.proacl into v_acl from pg_proc p where p.oid = r.sig::regprocedure;
        assert v_acl is not null,
            'J: ' || r.sig || ' has a NULL proacl -- it is running on the PostgreSQL default';
        select bool_or(a.grantee = 0) into v_public
          from pg_proc p cross join lateral aclexplode(p.proacl) a
         where p.oid = r.sig::regprocedure;
        assert not coalesce(v_public, false), 'J: ' || r.sig || ' carries a grant to PUBLIC';
        assert not has_function_privilege('anon',          r.sig, 'EXECUTE'),
            'J: internal ' || r.sig || ' is executable by anon';
        assert not has_function_privilege('authenticated', r.sig, 'EXECUTE'),
            'J: internal ' || r.sig || ' is executable by authenticated';
    end loop;

    -- ==================================================================
    --    AND THE MINTING FUNCTION THIS WAVE DID NOT OPEN. place_organisation_seat_order
    --    is the first path that mints a seat for a signed-in administrator, and the
    --    tempting shortcut was to grant sync_organisation_subscription instead -- which
    --    VERIFIES NO RECEIPT and would let anybody who can create an Organisation mint
    --    themselves unlimited seats over PostgREST. This is the assertion that says the
    --    shortcut was not taken.
    -- ==================================================================
    assert not has_function_privilege('authenticated',
             'public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)', 'EXECUTE'),
        'J: authenticated can call sync_organisation_subscription -- the receipt-free minting path is open';
    assert not has_function_privilege('anon',
             'public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)', 'EXECUTE'),
        'J: anon can call sync_organisation_subscription';
    --    ADR-0055 §3 is not weakened either: an admin still cannot set their discount.
    assert not has_function_privilege('authenticated',
             'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'J: authenticated can set its own discount';

    raise notice '0129 grants: all assertions passed';
end $$;

rollback;
