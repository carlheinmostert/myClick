-- public._quote_organisation_seat_money
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _quote_organisation_seat_money(organisation, photographer_seats, streaming_seats,
--                                flow_pack_gb) -> EXACTLY ONE ROW
--
-- THE ONE PLACE THE MONEY IS WORKED OUT. Every rand figure the Licences page shows
-- comes out of this function, and there is deliberately no second copy of the
-- arithmetic anywhere -- not in get_organisation_billing, which now delegates to it,
-- not in place_organisation_seat_order, which calls it to record what was quoted, and
-- above all not in the browser.
--
-- WHY THAT MATTERS MORE THAN IT LOOKS. The page has to print two totals side by side:
-- what the Organisation pays today, and what it would pay if this order were placed.
-- The first was already a server figure. The second is a HYPOTHETICAL -- nothing in
-- the schema had ever computed one -- and the obvious shortcut is to let the console
-- multiply seats by the unit price it already has on screen. That shortcut is wrong
-- for a reason that only shows up at some discounts: the rounding here is CHAINED,
-- not parallel (see below), so a JavaScript reimplementation gets each line
-- individually right and the total out by a cent. The page would then quote one
-- figure and the order would record another, on the one screen in the product built
-- for somebody spending money. get_organisation_billing's own header forbids exactly
-- that. So the console renders and never computes, and this is what it renders.
--
-- IT TAKES SEAT COUNTS RATHER THAN READING THEM, and that is the whole reason it can
-- answer a hypothetical. get_organisation_billing passes what the Organisation owns
-- TODAY; quote_organisation_seat_order passes what a stepper is currently showing;
-- place_organisation_seat_order passes the targets it is about to provision. Same
-- arithmetic, three questions, one answer shape.
--
-- IT READS THE DISCOUNT AND THE PRICES, DELIBERATELY. Those are not parameters,
-- because a caller that could supply them could supply the wrong ones -- and the one
-- caller reachable from a browser would then be a caller that dictates what a school
-- is charged. The prices come off the rate card through _list_price, the rate off
-- _vat_rate_percent, the discount off public.organisation. Nothing here takes money
-- on anybody's word.
--
-- ---------------------------------------------------------------------------
-- THE ROUNDING IS CHAINED, NOT PARALLEL
-- ---------------------------------------------------------------------------
-- Each figure is derived from the ROUNDED figure above it. This is
-- get_organisation_billing's arithmetic, moved here verbatim rather than reimplemented
-- -- the two cannot drift because there is now only one of them:
--
--     subtotal = photographer_line + streaming_line        (exact; seats x 2dp price)
--     discount = round(subtotal x discount_percent / 100, 2)
--     net      = subtotal - discount                       (exact, by subtraction)
--     vat      = round(net x vat_rate_percent / 100, 2)
--     total    = net + vat                                 (exact, by addition)
--
-- so subtotal - discount = net and net + vat = total hold EXACTLY at two decimals,
-- which is the property that makes the printed page add up when a human adds it with
-- a pen. The naive version computes each figure independently from the subtotal at
-- full precision and rounds at the end; that version produces invoices whose columns
-- are each individually correct and which are out by a cent when they are summed, and
-- the human is always right in that argument.
--
-- DISCOUNT BEFORE VAT. Tax falls on the consideration actually payable, so a 10%
-- discount reduces the VAT with it. Taxing the list price and then discounting the
-- tax-inclusive figure gives a different, wrong number, and gives it quietly.
--
-- ---------------------------------------------------------------------------
-- THE DISCOUNT IS SEATS ONLY (founder decision, 2026-08-15)
-- ---------------------------------------------------------------------------
-- This settles docs/organisation-licences-page-design.md §12 question 7, which was
-- genuinely open: does a negotiated discount reach a Flow top-up, or only the seats?
-- The answer is seats only. A pack is priced flat and strictly proportional at
-- R0.50/GB with no volume curve (ADR-0042 §2.6 and §3, which refuse a regressive
-- per-GB rate in as many words), and a pack line is therefore size times rate and
-- nothing else. That is why there is no pack_discount column on the return and none
-- on organisation_seat_order: a column that is always zero is a question, and the
-- answer to the question is no.
--
-- It is also what keeps the top-up history honest. The design's §4.3 prints a "Paid"
-- column against each past top-up, and with a flat rate that figure is exactly
-- gb x 0.50 -- derivable from the audit row that already exists, with no stored
-- amount and no schema change. A discount that reached packs would have made it
-- non-derivable and forced a second thing to store.
--
-- ---------------------------------------------------------------------------
-- THE SOFT CAP RIDES ALONG, BECAUSE IT IS A FACT ABOUT THE SAME ARITHMETIC
-- ---------------------------------------------------------------------------
-- exceeds_soft_cap is measured on monthly_total_incl_vat -- the GROSS, monthly, after
-- this order. It is returned rather than left to the order RPC so that the console
-- can warn BEFORE the press rather than after it, and so that "would this trip the
-- cap" and "did this trip the cap" can never be two different calculations. The cap
-- is an alert and not a brake; see _soft_cap_amount_incl_vat.
--
-- ---------------------------------------------------------------------------
-- WHAT IT DOES NOT DO
-- ---------------------------------------------------------------------------
-- NO ADMIN GATE, AND THAT IS CORRECT FOR AN INTERNAL. Gating belongs to the callers,
-- every one of which does it: get_organisation_billing and quote_organisation_seat_order
-- gate inside their queries, place_organisation_seat_order raises. A gate here would
-- be a fourth copy of the same check and would make the function useless to a future
-- operator-side caller that legitimately has no auth.uid().
--
-- NO FLOOR CHECK. Asking what 3 seats would cost when 6 are handed out is a perfectly
-- good question; refusing to answer it is not this function's job. The floor lives in
-- place_organisation_seat_order, where a seat would actually be taken away from
-- somebody.
--
-- NO ROW FOR AN ORGANISATION THAT DOES NOT EXIST. It reads FROM public.organisation,
-- so an unknown id returns zero rows rather than a row of zeros -- and every caller
-- treats an empty result as the failure it is.
--
-- STABLE, security definer, empty search_path. Internal: granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._quote_organisation_seat_money(
    p_organisation_id    uuid,
    p_photographer_seats integer,
    p_streaming_seats    integer,
    p_flow_pack_gb       numeric default 0
)
returns table (
    currency                    text,
    vat_treatment               text,
    vat_rate_percent            numeric,
    discount_percent            numeric,
    discount_applies            boolean,

    photographer_unit_ex_vat    numeric,
    streaming_unit_ex_vat       numeric,
    flow_gb_unit_ex_vat         numeric,

    photographer_seats          integer,
    streaming_seats             integer,
    photographer_monthly_ex_vat numeric,
    streaming_monthly_ex_vat    numeric,

    monthly_subtotal_ex_vat     numeric,
    monthly_discount_ex_vat     numeric,
    monthly_net_ex_vat          numeric,
    monthly_vat_amount          numeric,
    monthly_total_incl_vat      numeric,

    pack_gb                     numeric,
    pack_subtotal_ex_vat        numeric,
    pack_vat_amount             numeric,
    pack_total_incl_vat         numeric,

    soft_cap_amount_incl_vat    numeric,
    exceeds_soft_cap            boolean
)
language sql
stable
security definer
set search_path = ''
as $$
    with asked as (
        select
            o.discount_percent                          as discount_percent,
            greatest(coalesce(p_photographer_seats, 0), 0) as p_seats,
            greatest(coalesce(p_streaming_seats, 0), 0)    as s_seats,
            greatest(coalesce(p_flow_pack_gb, 0), 0)       as pack_gb,
            public._list_price('photographer')          as p_unit,
            public._list_price('streaming')             as s_unit,
            public._list_price('flow_gb')               as f_unit,
            public._vat_rate_percent()                  as vat_rate,
            public._soft_cap_amount_incl_vat()          as soft_cap
          from public.organisation o
         where o.id = p_organisation_id
    ),
    -- Line totals. Seats x a two-decimal price is exact; the pack is rounded because
    -- a fractional gigabyte at R0.50 can land on a half cent.
    lines as (
        select a.*,
               a.p_seats * a.p_unit                as p_line,
               a.s_seats * a.s_unit                as s_line,
               round(a.pack_gb * a.f_unit, 2)      as pack_line
          from asked a
    ),
    -- The chained rounding. Each figure derives from the ROUNDED one above it.
    money as (
        select l.*,
               (l.p_line + l.s_line)                                        as subtotal,
               round((l.p_line + l.s_line) * l.discount_percent / 100, 2)   as discount
          from lines l
    ),
    netted as (
        select m.*, m.subtotal - m.discount as net from money m
    ),
    taxed as (
        select n.*,
               round(n.net * n.vat_rate / 100, 2)       as vat,
               -- THE PACK IS TAXED AND NOT DISCOUNTED. Seats only; see the header.
               round(n.pack_line * n.vat_rate / 100, 2) as pack_vat
          from netted n
    )
    select
        'ZAR'::text,
        -- The posture as a VALUE, restated on every row this schema hands out, so a
        -- screen that renders a quote and never calls list_product_prices still
        -- cannot print an ex-VAT figure under the word "total".
        'exclusive'::text,
        t.vat_rate,
        t.discount_percent,
        -- The page renders NO discount line at all when this is false: a row reading
        -- "Discount R0.00" invites "how do I get one?", which is a sales conversation
        -- rather than a console. `> 0` and not `is not null`, because the column is
        -- NOT NULL DEFAULT 0 and "never negotiated" and "agreed at zero" are one
        -- state that this schema holds no fact to separate.
        (t.discount_percent > 0),

        t.p_unit,
        t.s_unit,
        t.f_unit,

        t.p_seats::integer,
        t.s_seats::integer,
        t.p_line,
        t.s_line,

        t.subtotal,
        t.discount,
        t.net,
        t.vat,
        t.net + t.vat,

        t.pack_gb,
        t.pack_line,
        t.pack_vat,
        t.pack_line + t.pack_vat,

        t.soft_cap,
        -- Measured on the GROSS, monthly, after this order. A one-off pack is
        -- deliberately outside it: a threshold about a recurring commitment that a
        -- single purchase could trip would fire on the wrong thing.
        ((t.net + t.vat) > t.soft_cap)
      from taxed t;
$$;

comment on function public._quote_organisation_seat_money(uuid, integer, integer, numeric) is
    'THE ONE PLACE THE LICENCES PAGE''S MONEY IS WORKED OUT, for any seat counts and any Flow pack size -- what the Organisation owns today, what a stepper is currently showing, or what an order is about to provision. get_organisation_billing delegates to it, quote_organisation_seat_order publishes it, and place_organisation_seat_order records what it returned, so there is exactly one copy of the arithmetic and none of it in a browser. That matters because the rounding is CHAINED rather than parallel -- each figure derives from the ROUNDED one above it, so subtotal minus discount equals net and net plus VAT equals total exactly at two decimals -- and a JavaScript reimplementation gets each line individually right and the total out by a cent at some discounts, quoting one figure while the order records another. Discount is applied BEFORE VAT, because tax falls on the consideration actually payable. THE DISCOUNT IS SEATS ONLY (founder decision 2026-08-15, settling the design''s §12 question 7): pack pricing is flat and strictly proportional at R0.50/GB, so a pack line is size times rate and there is no pack discount column -- a column that is always zero is a question whose answer is no, and a flat rate is what keeps the top-up history''s Paid figure derivable with nothing stored. It takes seat counts but READS the prices, the VAT rate and the discount, so no caller can dictate what a school is charged. exceeds_soft_cap rides along, measured on the monthly GROSS, so "would this trip the cap" and "did this trip the cap" can never be two different calculations. No admin gate and no seat floor: both belong to the callers, and every one of them has them. Internal: granted to nobody.';

revoke all on function public._quote_organisation_seat_money(uuid, integer, integer, numeric)
    from public, anon, authenticated;
