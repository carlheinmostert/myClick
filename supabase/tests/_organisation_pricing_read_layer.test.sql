-- _organisation_pricing_read_layer.test.sql
--
-- No ordinal: this change adds reads over existing tables and therefore needs no
-- migration (ADR-0050), so there is no ordinal to match. Follows the existing
-- precedent of _list_my_organisations.test.sql and
-- _stream_blob_deliverable_to_recipient_principal.test.sql.
--
-- THE READ LAYER BEHIND THE LICENCES PAGE'S MONEY LINES. Until this wave nothing in
-- the database knew what a Photographer seat costs: there is no price, product,
-- plan, tariff or invoice table in 126 migrations, and accrue_organisation_commission
-- takes p_net_revenue as an operator-typed parameter precisely because revenue could
-- not be derived. These four functions are the first figures the server owns.
--
-- Contract under test:
--   A. THE RATE CARD RETURNS EVERY PRODUCT. Every value of public.licence_product has
--      exactly one seat price, the four Flow packs and the flat per-GB rate are all
--      present, and every amount is ADR-0042's.
--   B. NO VOLUME DISCOUNT, PROVED BY DIVISION. Every pack's price divided by its size
--      is the flat rate exactly. ADR-0042 §3 refuses a volume curve in as many words,
--      so four literals that happen to agree are not enough -- this is the assertion
--      that would catch somebody "rounding" 1 TB to R480, and the one that pins 1 TB
--      at one THOUSAND GB (1024 at R500 is R0.488/GB, which IS the refused discount).
--   C. VAT IS EXPRESSED UNAMBIGUOUSLY. The posture is a VALUE on every row and not
--      only a naming convention; the rate is a PERCENT and not a fraction; ex + VAT =
--      incl on every row; one rate governs the whole card; and there is no column
--      called `amount`, `price` or `total` for a renderer to mistake for a total.
--   D. THE MONEY MATHS IS RIGHT WITHOUT A DISCOUNT.
--   E. THE MONEY MATHS IS RIGHT WITH ONE, discount applied BEFORE VAT -- tax falls on
--      the consideration actually payable, and taxing the list price then discounting
--      the tax-inclusive figure gives a different, quieter, wrong number.
--   F. THE PRINTED LINES ADD UP EXACTLY, at a discount chosen to force rounding at
--      every step: subtotal - discount = net, net + VAT = total, and every money
--      column carries at most two decimals. This is the property the naive
--      implementation fails -- it computes each figure independently at full
--      precision, so each column is individually right and the page is out by a cent
--      when a human adds it up, and the human is always right in that argument.
--   G. NO DISCOUNT AND A ZERO DISCOUNT ARE ONE STATE, AND THE READ DOES NOT INVENT A
--      SECOND. organisation.discount_percent is NOT NULL DEFAULT 0 and
--      set_organisation_discount stamps no set-at time and writes no audit row, so
--      the schema holds no fact that separates "never negotiated" from "agreed at
--      zero". Both must read as a non-null 0 with discount_applies false -- never as
--      NULL for one of them, which would be a distinction with nothing behind it.
--      What IS distinguishable, and is the boundary that matters commercially, is a
--      zero discount from the smallest non-zero one.
--   H. AVAILABLE IS OWNED MINUS ASSIGNED MINUS HELD (0117). A seat reserved for
--      somebody who has been invited is out of the pool exactly as an assigned one
--      is, so an Available that counted only assignees would offer a seat that cannot
--      be handed to anybody. And cancelling the invitation returns it, with nothing
--      running.
--   I. THE GATES. Exactly one row for an admin of an ACTIVE Organisation, including
--      one that has bought nothing; zero rows for an ordinary member, for a stranger,
--      and for an admin of a SUSPENDED Organisation -- empty, never an error.
--   J. THE GRANTS, FROM pg_proc. proacl is not null, no PUBLIC grantee, anon refused,
--      authenticated admitted on the two client reads and refused on the two internal
--      helpers. This repo's scar is 0018, where create_account sat anon-executable for
--      fourteen migrations after a recreate reset its ACL to the PostgreSQL default.
--   K. ADR-0055 §3 IS NOT WEAKENED. The admin now SEES the discount; nobody has gained
--      the ability to SET it. set_organisation_discount stays granted to nobody.
--   L. THE TWO READS AGREE ABOUT THE SEATS. get_organisation_billing counts owned,
--      assigned and held with the same predicates as get_organisation_dashboard, and
--      two functions counting the same rows must never disagree.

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

-- ======================================================================
-- PART 1 -- THE RATE CARD. No fixtures: it is the same card for everybody.
-- ======================================================================
do $$
declare
    v_n        int;
    v_rate     numeric;
    v_gb       numeric;
    v_bool     boolean;
    v_names    text[];
    r          record;
begin
    -- ==================================================================
    -- A. THE RATE CARD RETURNS EVERY PRODUCT.
    -- ==================================================================
    select count(*)::int into v_n from public.list_product_prices();
    assert v_n = 7,
        'A: the rate card should carry two seats, the flat Flow rate and four packs, got ' || v_n;

    --    EVERY licence_product ENUM VALUE HAS EXACTLY ONE SEAT PRICE. This is the
    --    assertion that fails the day somebody adds a third product to the enum and
    --    forgets to price it -- at which point a school could be sold a seat the
    --    console cannot put a number against.
    for r in select unnest(enum_range(null::public.licence_product)) as p loop
        select count(*)::int into v_n
          from public.list_product_prices() c where c.product = r.p;
        assert v_n = 1,
            'A: licence_product ' || r.p::text || ' has ' || v_n || ' prices on the rate card, want exactly 1';
    end loop;

    --    AND EVERY SEAT PRICE NAMES A REAL PRODUCT. The reverse direction: the
    --    `product` column is typed to the enum, so this cannot be violated by a
    --    typo, but it CAN be violated by a pack row leaving product non-null.
    select count(*)::int into v_n
      from public.list_product_prices() c
     where c.product is not null and c.charge_period <> 'month';
    assert v_n = 0,
        'A: a row names a licence_product but is not charged monthly -- a pack is not a seat';

    --    THE FIGURES, ADR-0042 §2.3 and §2.6.
    assert public._list_price('photographer')   =  99.00, 'A: photographer is not R99';
    assert public._list_price('streaming')      =  49.00, 'A: streaming is not R49';
    assert public._list_price('flow_gb')        =   0.50, 'A: the flat Flow rate is not R0.50/GB';
    assert public._list_price('flow_pack_100')  =  50.00, 'A: the 100 GB pack is not R50';
    assert public._list_price('flow_pack_250')  = 125.00, 'A: the 250 GB pack is not R125';
    assert public._list_price('flow_pack_500')  = 250.00, 'A: the 500 GB pack is not R250';
    assert public._list_price('flow_pack_1000') = 500.00, 'A: the 1 TB pack is not R500';

    --    A PHOTOGRAPHER SEAT CARRIES 200 GB AND A STREAMING SEAT CARRIES NULL, NOT
    --    ZERO. A receiver is never Flow-metered at all (ADR-0042 §2.4); zero would
    --    say "you have an allowance of nothing", which invites a screen rendering a
    --    full bar against a denominator that does not exist.
    select c.bundled_flow_gb into v_gb
      from public.list_product_prices() c where c.code = 'photographer';
    assert v_gb = 200, 'A: a photographer seat should bundle 200 GB, got ' || coalesce(v_gb::text, '<null>');
    select c.bundled_flow_gb into v_gb
      from public.list_product_prices() c where c.code = 'streaming';
    assert v_gb is null,
        'A: a streaming seat should bundle NULL Flow (never metered), not ' || coalesce(v_gb::text, '<null>');

    --    R99 INCLUDES R49 (ADR-0042 §2.3). On the card because it is the one fact
    --    that stops a school buying both seats for the same teacher.
    select c.includes_streaming into v_bool
      from public.list_product_prices() c where c.code = 'photographer';
    assert v_bool, 'A: the photographer price does not declare that it includes streaming';
    select c.includes_streaming into v_bool
      from public.list_product_prices() c where c.code = 'streaming';
    assert not v_bool, 'A: the streaming price claims to include streaming twice over';

    --    THE ACCESSOR FAILS LOUD ON A CODE THAT IS NOT ON THE CARD. NULL would make
    --    every downstream total blank and 0 would invoice somebody nothing, and both
    --    look like legitimate answers.
    declare v_raised boolean := false; v_msg text := '';
    begin
        begin perform public._list_price('photographer_pro');
        exception when others then v_raised := true; v_msg := sqlerrm; end;
        assert v_raised, 'A: _list_price returned quietly for a code that is not on the rate card';
        assert v_msg like '%rate card%',
            'A: the unknown-code refusal does not name the rate card: ' || v_msg;
    end;

    -- ==================================================================
    -- B. NO VOLUME DISCOUNT, PROVED BY DIVISION.
    -- ==================================================================
    v_rate := public._list_price('flow_gb');
    for r in select c.code, c.pack_gb, c.amount_ex_vat
               from public.list_product_prices() c
              where c.code like 'flow_pack_%' loop
        assert r.amount_ex_vat = r.pack_gb * v_rate,
            'B: ' || r.code || ' is priced at ' || r.amount_ex_vat ||
            ' but ' || r.pack_gb || ' GB at the flat rate is ' || (r.pack_gb * v_rate) ||
            ' -- ADR-0042 §3 refuses a volume discount';
    end loop;

    --    AND ONE TERABYTE IS ONE THOUSAND GIGABYTES. Forced, not chosen: 1024 GB at
    --    R500 is R0.488/GB, which is the discount the loop above refuses.
    select c.pack_gb into v_gb
      from public.list_product_prices() c where c.code = 'flow_pack_1000';
    assert v_gb = 1000,
        'B: the 1 TB pack should be 1000 GB for the flat rate to hold, got ' || v_gb;

    -- ==================================================================
    -- C. VAT IS EXPRESSED UNAMBIGUOUSLY.
    -- ==================================================================
    --    THE POSTURE IS A VALUE, not only a naming convention. A name is something a
    --    reader has to know; this is something a reader can assert on.
    select count(*)::int into v_n
      from public.list_product_prices() c where c.vat_treatment <> 'exclusive';
    assert v_n = 0, 'C: ' || v_n || ' rate-card rows do not declare VAT exclusive';

    --    THE RATE IS A PERCENT, NOT A FRACTION. The one available mistake is 15 where
    --    0.15 was meant, which overstates a school''s VAT a hundredfold and looks
    --    entirely plausible on a screen.
    select distinct c.vat_rate_percent into v_rate from public.list_product_prices() c;
    assert v_rate > 1,
        'C: vat_rate_percent reads ' || v_rate || ' -- that is a fraction, and every caller divides by 100';
    assert v_rate = 15, 'C: the South African standard rate should be 15, got ' || v_rate;

    --    ONE RATE GOVERNS THE WHOLE CARD. Written per row rather than joined, a rate
    --    change lands on five rows out of seven and a school is invoiced at two
    --    different rates on one page.
    select count(distinct c.vat_rate_percent)::int into v_n from public.list_product_prices() c;
    assert v_n = 1, 'C: the rate card carries ' || v_n || ' different VAT rates';

    --    EX + VAT = INCL, EXACTLY, ON EVERY ROW, and every figure is money-shaped.
    for r in select * from public.list_product_prices() loop
        assert r.amount_ex_vat + r.vat_amount = r.amount_incl_vat,
            'C: ' || r.code || ' does not add up: ' || r.amount_ex_vat || ' + ' ||
            r.vat_amount || ' <> ' || r.amount_incl_vat;
        assert r.vat_amount = round(r.amount_ex_vat * r.vat_rate_percent / 100, 2),
            'C: ' || r.code || ' VAT is not the rate applied to the ex-VAT amount';
        assert r.amount_ex_vat   = round(r.amount_ex_vat, 2)
           and r.vat_amount      = round(r.vat_amount, 2)
           and r.amount_incl_vat = round(r.amount_incl_vat, 2),
            'C: ' || r.code || ' carries a money figure with more than two decimals';
        assert r.currency = 'ZAR', 'C: ' || r.code || ' is not priced in ZAR';
    end loop;

    --    AND THERE IS NO COLUMN A RENDERER COULD MISTAKE FOR A TOTAL. The absence is
    --    the design: `amount_ex_vat` and `amount_incl_vat` both exist and neither can
    --    be reached by typing `amount`.
    select p.proargnames into v_names
      from pg_proc p where p.oid = 'public.list_product_prices()'::regprocedure;
    assert v_names @> array['amount_ex_vat','vat_amount','amount_incl_vat','vat_treatment','vat_rate_percent'],
        'C: the rate card has lost one of the columns that carry the VAT posture';
    assert not (v_names && array['amount','price','total','cost']),
        'C: the rate card has grown a VAT-silent money column a renderer could print as a total';
end $$;

-- ======================================================================
-- PART 2 -- THE ORGANISATION'S MONEY, THE SEAT POOL AND THE GATES.
-- ======================================================================
do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_member  uuid := gen_random_uuid();   -- an ordinary member (I)
    v_seated  uuid := gen_random_uuid();   -- holds an assigned seat (H)
    v_invitee uuid := gen_random_uuid();   -- invited, holds a reservation (H)
    v_stranger uuid := gen_random_uuid();  -- never a member (I)
    v_admin2  uuid := gen_random_uuid();   -- admin of the zero-discount org (G)
    v_admin3  uuid := gen_random_uuid();   -- admin of the empty org (I)
    v_admin4  uuid := gen_random_uuid();   -- admin of the suspended org (I)
    v_org     uuid;
    v_org0    uuid;   -- explicitly set to a ZERO discount (G)
    v_empty   uuid;   -- owns nothing (I)
    v_susp    uuid;   -- suspended (I)
    v_inv     uuid;
    v_names   text[];
    v_n       int;
    b         record;
    d         record;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'prl-admin@test.local',    now()),
        (v_member,   'prl-member@test.local',   now()),
        (v_seated,   'prl-seated@test.local',   now()),
        (v_invitee,  'prl-invitee@test.local',  now()),
        (v_stranger, 'prl-stranger@test.local', now()),
        (v_admin2,   'prl-admin2@test.local',   now()),
        (v_admin3,   'prl-admin3@test.local',   now()),
        (v_admin4,   'prl-admin4@test.local',   now());
    perform pg_temp.become(v_admin);    perform public.create_account('prl-admin@test.local');
    perform pg_temp.become(v_member);   perform public.create_account('prl-member@test.local');
    perform pg_temp.become(v_seated);   perform public.create_account('prl-seated@test.local');
    perform pg_temp.become(v_invitee);  perform public.create_account('prl-invitee@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('prl-stranger@test.local');
    perform pg_temp.become(v_admin2);   perform public.create_account('prl-admin2@test.local');
    perform pg_temp.become(v_admin3);   perform public.create_account('prl-admin3@test.local');
    perform pg_temp.become(v_admin4);   perform public.create_account('prl-admin4@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Pinelands High', 'bursar@pinelands.test');

    -- EIGHT photographer seats and TWENTY streaming seats: the worked example in
    -- docs/organisation-licences-page-design.md §4.1 and §4.2, so this test and that
    -- document can be read against each other.
    perform public.sync_organisation_subscription(v_org, 'prl-001', 8, 20, 'org', null);

    perform pg_temp.admit_org_member(v_org, v_member);
    perform pg_temp.admit_org_member(v_org, v_seated);

    -- ==================================================================
    -- D. THE MONEY MATHS IS RIGHT WITHOUT A DISCOUNT.
    -- ==================================================================
    select * into b from public.get_organisation_billing(v_org);
    assert b.organisation_id = v_org, 'D: no billing row for the admin of an active organisation';

    assert b.photographer_unit_ex_vat = 99.00, 'D: the photographer unit price is not R99';
    assert b.streaming_unit_ex_vat    = 49.00, 'D: the streaming unit price is not R49';
    assert b.photographer_seats_owned = 8 and b.streaming_seats_owned = 20,
        'D: the seat counts are wrong before anything has been handed out';

    --    THE LINE IS ON WHAT IS OWNED, not what is handed out. Nothing is assigned
    --    yet and the school still owes for eight seats.
    assert b.photographer_monthly_ex_vat = 792.00,
        'D: 8 photographer seats at R99 is R792.00, got ' || b.photographer_monthly_ex_vat;
    assert b.streaming_monthly_ex_vat = 980.00,
        'D: 20 streaming seats at R49 is R980.00, got ' || b.streaming_monthly_ex_vat;
    assert b.monthly_subtotal_ex_vat = 1772.00,
        'D: the subtotal should be R1772.00, got ' || b.monthly_subtotal_ex_vat;

    assert b.monthly_discount_ex_vat = 0.00, 'D: an undiscounted organisation was discounted';
    assert b.monthly_net_ex_vat = 1772.00, 'D: the net should equal the subtotal with no discount';
    assert b.monthly_vat_amount = 265.80,
        'D: VAT at 15% on R1772.00 is R265.80, got ' || b.monthly_vat_amount;
    assert b.monthly_total_incl_vat = 2037.80,
        'D: the VAT-inclusive total should be R2037.80, got ' || b.monthly_total_incl_vat;
    assert b.vat_treatment = 'exclusive' and b.currency = 'ZAR',
        'D: the organisation row does not restate the currency and the VAT posture';

    -- ==================================================================
    -- E. THE MONEY MATHS IS RIGHT WITH A DISCOUNT, AND VAT FOLLOWS IT DOWN.
    --    The worked example in the design document §4.2.
    -- ==================================================================
    perform public.set_organisation_discount(v_org, 10);
    select * into b from public.get_organisation_billing(v_org);

    assert b.discount_percent = 10, 'E: the negotiated discount is not visible to the admin';
    assert b.discount_applies, 'E: a 10% discount does not set discount_applies';
    assert b.monthly_subtotal_ex_vat = 1772.00, 'E: the discount moved the subtotal, which is a list figure';
    assert b.monthly_discount_ex_vat = 177.20,
        'E: 10% of R1772.00 is R177.20, got ' || b.monthly_discount_ex_vat;
    assert b.monthly_net_ex_vat = 1594.80,
        'E: the discounted monthly figure should be R1594.80, got ' || b.monthly_net_ex_vat;

    --    VAT ON THE DISCOUNTED AMOUNT, NOT ON THE LIST PRICE. Tax falls on the
    --    consideration actually payable. The wrong answer here -- 15% of R1772.00 --
    --    is R265.80, and it is wrong quietly.
    assert b.monthly_vat_amount = 239.22,
        'E: VAT should be 15% of the DISCOUNTED R1594.80 = R239.22, got ' || b.monthly_vat_amount;
    assert b.monthly_vat_amount <> 265.80,
        'E: VAT was charged on the list price rather than on what is payable';
    assert b.monthly_total_incl_vat = 1834.02,
        'E: the discounted VAT-inclusive total should be R1834.02, got ' || b.monthly_total_incl_vat;

    -- ==================================================================
    -- F. THE PRINTED LINES ADD UP EXACTLY, at a discount that forces rounding.
    --    7.77% of R1772.00 is R137.6844 -- a figure with four decimals, which is
    --    exactly the case a naive implementation gets individually right and
    --    collectively wrong.
    -- ==================================================================
    perform public.set_organisation_discount(v_org, 7.77);
    select * into b from public.get_organisation_billing(v_org);

    assert b.monthly_discount_ex_vat = 137.68,
        'F: 7.77% of R1772.00 rounds to R137.68, got ' || b.monthly_discount_ex_vat;
    assert b.monthly_net_ex_vat = 1634.32,
        'F: the net should be R1634.32, got ' || b.monthly_net_ex_vat;
    assert b.monthly_vat_amount = 245.15,
        'F: VAT on R1634.32 rounds to R245.15, got ' || b.monthly_vat_amount;
    assert b.monthly_total_incl_vat = 1879.47,
        'F: the total should be R1879.47, got ' || b.monthly_total_incl_vat;

    --    THE TWO IDENTITIES A HUMAN CHECKS WITH A PEN. These are the assertions that
    --    matter, because the literals above only pin one arithmetic path and these
    --    pin the SHAPE: whatever the figures, the page must add up.
    assert b.monthly_subtotal_ex_vat - b.monthly_discount_ex_vat = b.monthly_net_ex_vat,
        'F: subtotal minus discount does not equal the net -- the printed page will not add up';
    assert b.monthly_net_ex_vat + b.monthly_vat_amount = b.monthly_total_incl_vat,
        'F: net plus VAT does not equal the total -- the printed page will not add up';

    --    AND NO MONEY COLUMN CARRIES MORE THAN TWO DECIMALS. This is what the naive
    --    implementation fails: it derives every figure independently from the
    --    subtotal at full precision, leaving a net of R1634.3156 that a screen
    --    renders as R1634.32 while the total is computed from the other one.
    assert b.photographer_monthly_ex_vat = round(b.photographer_monthly_ex_vat, 2)
       and b.streaming_monthly_ex_vat    = round(b.streaming_monthly_ex_vat, 2)
       and b.monthly_subtotal_ex_vat     = round(b.monthly_subtotal_ex_vat, 2)
       and b.monthly_discount_ex_vat     = round(b.monthly_discount_ex_vat, 2)
       and b.monthly_net_ex_vat          = round(b.monthly_net_ex_vat, 2)
       and b.monthly_vat_amount          = round(b.monthly_vat_amount, 2)
       and b.monthly_total_incl_vat      = round(b.monthly_total_incl_vat, 2),
        'F: a money column carries more than two decimals, so a rendered figure and a computed one differ';

    --    AND THERE IS NO VAT-SILENT MONEY COLUMN HERE EITHER.
    select p.proargnames into v_names
      from pg_proc p where p.oid = 'public.get_organisation_billing(uuid)'::regprocedure;
    assert v_names @> array['monthly_subtotal_ex_vat','monthly_vat_amount','monthly_total_incl_vat','vat_treatment'],
        'F: the billing read has lost one of the columns that carry the VAT posture';
    assert not (v_names && array['amount','price','total','subtotal','monthly_total']),
        'F: the billing read has grown a VAT-silent money column a renderer could print as a total';

    -- ==================================================================
    -- G. NO DISCOUNT AND A ZERO DISCOUNT ARE ONE STATE.
    -- ==================================================================
    perform pg_temp.become(v_admin2);
    v_org0 := public.create_organisation('Zero Bay Prep', 'bursar@zerobay.test');
    perform pg_temp.become(v_admin2);
    perform public.sync_organisation_subscription(v_org0, 'prl-002', 8, 20, 'org', null);

    --    NEVER TOUCHED. The column is NOT NULL DEFAULT 0, so the read must return a
    --    non-null zero -- never NULL, which a console would render as "—" and which
    --    would claim the database holds a state it has never held.
    select * into b from public.get_organisation_billing(v_org0);
    assert b.discount_percent is not null,
        'G: an organisation with no discount returned NULL -- 0% must be expressed as 0%, not as absence';
    assert b.discount_percent = 0, 'G: an untouched organisation is not at zero';
    assert not b.discount_applies,
        'G: an untouched organisation renders a discount line, which invites "how do I get one?"';
    assert b.monthly_discount_ex_vat = 0.00 and b.monthly_net_ex_vat = b.monthly_subtotal_ex_vat,
        'G: an untouched organisation was discounted';

    --    EXPLICITLY SET TO ZERO. Identical, and that identity is a SCHEMA fact, not a
    --    choice this function made: discount_percent is NOT NULL DEFAULT 0 and
    --    set_organisation_discount stamps no set-at time and writes no audit row, so
    --    there is nothing in this database that separates "never negotiated" from
    --    "negotiated and agreed at zero". The read deliberately does not invent a
    --    difference. If that difference is ever wanted it is a discount_set_at
    --    column, stamped by the setter -- a real schema change, not a read-layer one.
    perform public.set_organisation_discount(v_org0, 0);
    select * into d from public.get_organisation_billing(v_org0);
    assert d.discount_percent = b.discount_percent
       and d.discount_applies = b.discount_applies
       and d.monthly_discount_ex_vat = b.monthly_discount_ex_vat
       and d.monthly_net_ex_vat = b.monthly_net_ex_vat
       and d.monthly_total_incl_vat = b.monthly_total_incl_vat,
        'G: an explicit zero discount reads differently from no discount -- the read has invented a state the schema does not hold';

    --    WHAT IS GENUINELY DISTINGUISHABLE, AND IS THE BOUNDARY THAT MATTERS: a zero
    --    discount from the smallest non-zero one the column can hold. discount_applies
    --    flips, and real money moves.
    perform public.set_organisation_discount(v_org0, 0.01);
    select * into d from public.get_organisation_billing(v_org0);
    assert d.discount_applies,
        'G: the smallest non-zero discount does not switch the discount line on';
    assert d.monthly_discount_ex_vat > 0,
        'G: the smallest non-zero discount moved no money, got ' || d.monthly_discount_ex_vat;
    assert d.monthly_net_ex_vat < b.monthly_net_ex_vat,
        'G: a discounted organisation pays the same as an undiscounted one';

    -- ==================================================================
    -- H. AVAILABLE IS OWNED MINUS ASSIGNED MINUS HELD (0117).
    -- ==================================================================
    perform pg_temp.become(v_admin);

    --    Nothing handed out yet: all eight are genuinely spare.
    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_available = 8,
        'H: eight owned and none handed out should be eight available, got ' || b.photographer_seats_available;

    --    ONE ASSIGNED.
    perform public.set_organisation_member_licence(v_org, v_seated, 'photographer');
    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_assigned = 1 and b.photographer_seats_available = 7,
        'H: after one assignment the counts should read assigned 1 / available 7, got ' ||
        b.photographer_seats_assigned || ' / ' || b.photographer_seats_available;

    --    ONE HELD FOR SOMEBODY WHO HAS BEEN INVITED AND HAS NOT ARRIVED. This is the
    --    assertion the whole column exists for: an Available of 7 here would offer a
    --    seat that cannot be handed to anybody, and the admin would press assign and
    --    find it already spoken for.
    select i.invitation_id into v_inv
      from public.invite_organisation_members_by_email(v_org, array['prl-invitee@test.local']) i;
    assert v_inv is not null, 'H: precondition -- the invitation should have been minted';
    perform public.set_organisation_invitation_licence(v_org, v_inv, 'photographer');

    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_held = 1,
        'H: the reservation is not counted as held, got ' || b.photographer_seats_held;
    assert b.photographer_seats_assigned = 1,
        'H: a held seat was counted as ASSIGNED -- that describes a person who has not arrived';
    assert b.photographer_seats_available = 6,
        'H: available should be owned minus assigned minus HELD = 6, got ' || b.photographer_seats_available;

    --    THE MONEY DOES NOT MOVE. A school pays for the seat it bought whether it is
    --    assigned, held or idle.
    assert b.photographer_monthly_ex_vat = 792.00,
        'H: handing seats out changed the bill -- billing follows OWNED, not assigned';

    --    CANCELLING THE INVITATION RETURNS THE SEAT, WITH NOTHING RUNNING. Nothing in
    --    this schema fires at an invitation's expiry; the release is derived at read
    --    time by _organisation_invitation_is_live going false (0117).
    update public.organisation_invitation set revoked_at = now() where id = v_inv;
    select * into b from public.get_organisation_billing(v_org);
    assert b.photographer_seats_held = 0,
        'H: a cancelled invitation still holds its seat, got held ' || b.photographer_seats_held;
    assert b.photographer_seats_available = 7,
        'H: the cancelled reservation did not return its seat to the pool, got ' || b.photographer_seats_available;

    -- ==================================================================
    -- L. THE TWO READS AGREE ABOUT THE SEATS.
    -- ==================================================================
    select * into b from public.get_organisation_billing(v_org);
    select * into d from public.get_organisation_dashboard(v_org);
    assert b.photographer_seats_owned    = d.photographer_seats_owned
       and b.photographer_seats_assigned = d.photographer_seats_assigned
       and b.photographer_seats_held     = d.photographer_seats_held
       and b.streaming_seats_owned       = d.streaming_seats_owned
       and b.streaming_seats_assigned    = d.streaming_seats_assigned
       and b.streaming_seats_held        = d.streaming_seats_held,
        'L: get_organisation_billing and get_organisation_dashboard disagree about the same seats';

    -- ==================================================================
    -- I. THE GATES.
    -- ==================================================================
    --    AN ADMIN OF AN ORGANISATION THAT OWNS NOTHING GETS ONE ROW OF HONEST ZEROS,
    --    not an empty screen. A school that has just signed up must see a page.
    perform pg_temp.become(v_admin3);
    v_empty := public.create_organisation('Nothing Yet Academy', 'bursar@nothingyet.test');
    select count(*)::int into v_n from public.get_organisation_billing(v_empty);
    assert v_n = 1, 'I: an organisation that owns nothing returned ' || v_n || ' rows, want exactly 1';
    select * into b from public.get_organisation_billing(v_empty);
    assert b.photographer_seats_owned = 0 and b.streaming_seats_owned = 0
       and b.photographer_seats_available = 0
       and b.monthly_subtotal_ex_vat = 0 and b.monthly_total_incl_vat = 0,
        'I: an organisation that owns nothing does not read as honest zeros';
    --    The unit prices are still there, because the page has to say what a seat
    --    WOULD cost in order to sell one.
    assert b.photographer_unit_ex_vat = 99.00,
        'I: an empty organisation cannot see what a seat costs, so it cannot buy one';

    --    AN ORDINARY MEMBER SEES NOTHING. Empty, never an error -- the same posture
    --    as get_organisation_dashboard and list_organisation_seats.
    perform pg_temp.become(v_member);
    select count(*)::int into v_n from public.get_organisation_billing(v_org);
    assert v_n = 0, 'I: an ordinary member can read the organisation''s money, got ' || v_n || ' rows';

    --    A STRANGER SEES NOTHING.
    perform pg_temp.become(v_stranger);
    select count(*)::int into v_n from public.get_organisation_billing(v_org);
    assert v_n = 0, 'I: a stranger can read the organisation''s money, got ' || v_n || ' rows';

    --    AND AN ADMIN OF A SUSPENDED ORGANISATION SEES NOTHING, because
    --    is_organisation_admin folds the organisation's own state into the gate
    --    (founder decision D7).
    perform pg_temp.become(v_admin4);
    v_susp := public.create_organisation('Lapsed College', 'bursar@lapsed.test');
    perform pg_temp.become(v_admin4);
    perform public.sync_organisation_subscription(v_susp, 'prl-003', 2, 0, 'org', null);
    update public.organisation set state = 'suspended' where id = v_susp;
    select count(*)::int into v_n from public.get_organisation_billing(v_susp);
    assert v_n = 0,
        'I: an admin of a SUSPENDED organisation still reads its money, got ' || v_n || ' rows';
end $$;

-- ======================================================================
-- PART 3 -- THE GRANTS, ASKED OF pg_proc RATHER THAN OF THE MIGRATION TEXT.
--
-- 0089's header is the argument for asking the catalog: a revoke statement can be
-- syntactically valid, execute without error, and change nothing observable, and two
-- migrations in this repo contain exactly that. So this enumerates OUTCOMES.
-- ======================================================================
do $$
declare
    v_acl    aclitem[];
    v_public boolean;
    r        record;
begin
    -- ==================================================================
    -- J. THE TWO CLIENT READS: proacl set, no PUBLIC grantee, anon refused,
    --    authenticated admitted.
    -- ==================================================================
    for r in select unnest(array[
                 'public.list_product_prices()',
                 'public.get_organisation_billing(uuid)'
             ]) as sig loop

        --  proacl NOT NULL. A null proacl means "the PostgreSQL default", which for a
        --  function in `public` on Supabase is EXECUTE to PUBLIC -- the exact 0018
        --  shape, where create_account sat anon-executable for fourteen migrations
        --  because a recreate reset the ACL and nobody restated it.
        select p.proacl into v_acl from pg_proc p where p.oid = r.sig::regprocedure;
        assert v_acl is not null,
            'J: ' || r.sig || ' has a NULL proacl -- it is running on the PostgreSQL default (the 0018 shape)';

        --  NO PUBLIC GRANTEE. grantee = 0 is PUBLIC in an aclitem.
        select bool_or(a.grantee = 0) into v_public
          from pg_proc p cross join lateral aclexplode(p.proacl) a
         where p.oid = r.sig::regprocedure;
        assert not coalesce(v_public, false),
            'J: ' || r.sig || ' carries a grant to PUBLIC';

        --  anon REFUSED. Checked separately from PUBLIC because they are independent
        --  routes and each has failed alone in this repo: anon inherits via PUBLIC,
        --  and Supabase's default privileges also grant it EXECUTE directly.
        assert not has_function_privilege('anon', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is executable by anon';
        assert not has_function_privilege('public', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is executable by PUBLIC';

        --  authenticated ADMITTED. The console cannot render a rate card or a money
        --  line it may not call, so this half is a live-feature assertion and not
        --  only hygiene.
        assert has_function_privilege('authenticated', r.sig, 'EXECUTE'),
            'J: ' || r.sig || ' is NOT executable by authenticated -- the console cannot call it';
    end loop;

    -- ==================================================================
    --    THE TWO INTERNAL HELPERS ARE REACHABLE BY NOBODY. They are called from
    --    inside SECURITY DEFINER bodies, which run as the owner, so no client needs
    --    EXECUTE -- and _list_price in particular must stay internal, because it is
    --    the accessor an order RPC will read a recorded price from.
    -- ==================================================================
    for r in select unnest(array[
                 'public._vat_rate_percent()',
                 'public._list_price(text)'
             ]) as sig loop
        select p.proacl into v_acl from pg_proc p where p.oid = r.sig::regprocedure;
        assert v_acl is not null,
            'J: ' || r.sig || ' has a NULL proacl -- it is running on the PostgreSQL default';
        select bool_or(a.grantee = 0) into v_public
          from pg_proc p cross join lateral aclexplode(p.proacl) a
         where p.oid = r.sig::regprocedure;
        assert not coalesce(v_public, false), 'J: ' || r.sig || ' carries a grant to PUBLIC';
        assert not has_function_privilege('anon',          r.sig, 'EXECUTE'),
            'J: internal helper ' || r.sig || ' is executable by anon';
        assert not has_function_privilege('authenticated', r.sig, 'EXECUTE'),
            'J: internal helper ' || r.sig || ' is executable by authenticated';
    end loop;

    -- ==================================================================
    -- K. ADR-0055 §3 IS NOT WEAKENED. The admin has gained the ability to SEE the
    --    discount and nobody has gained the ability to SET it. Those are separate
    --    grants and this wave adds only the first.
    -- ==================================================================
    assert not has_function_privilege('authenticated', 'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'K: authenticated can now SET the discount -- ADR-0055 §3 has been weakened by a read-layer change';
    assert not has_function_privilege('anon', 'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'K: anon can set the discount';
end $$;

rollback;
