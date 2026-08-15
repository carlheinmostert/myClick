-- public.list_product_prices
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_product_prices() -> THE RATE CARD. One row per thing myClick sells.
--
-- WHY THIS IS A FUNCTION AND NOT A TABLE (founder decision, 2026-08-14). A price
-- table is the obvious answer and it is the wrong one HERE, for reasons that are
-- about this repository rather than about databases in general.
--
-- A table needs a writer. There is no writer function for prices, no admin surface
-- that could call one, and nothing in the console or the app that would ever be
-- allowed to. So changing R99 to R109 would be done one of two ways: a migration
-- whose only content is an UPDATE of two rows -- which is a data backfill masquerading
-- as a schema change, and which is un-reviewable as a price because git shows the new
-- figure and never the old one -- or an operator with the service role typing an
-- UPDATE into production at half past four on a Friday. Both of those are how a price
-- changes without anybody having agreed to it.
--
-- A canonical function file changes the only way anything in this repository changes:
-- somebody edits this file, git renders the diff with the old figure in red and the
-- new one in green, a human reads it in a pull request, the CI gate replays the whole
-- chain from zero and runs the tests below against the new numbers, and the deploy
-- runner applies it inside one transaction with everything else in the wave. A price
-- is a commercial commitment; a commercial commitment should go through review, not
-- through psql.
--
-- AND THE CLIENT CAN NEVER DICTATE WHAT AN ORDER COSTS. The figures are on the
-- server, in one place, reachable by server-side code through _list_price. When an
-- order entity lands (docs/organisation-licences-page-design.md §5) the RPC that
-- records what was quoted reads the price from here rather than from a number the
-- browser posted, so no amount of tampering with the console changes what a school is
-- charged. A rate card the client merely RENDERS is a different object from a price
-- the client SUPPLIES, and only the first is safe.
--
-- THE COST, STATED. This is a read with no writer, so a price change needs a deploy.
-- That is a real constraint and it is accepted deliberately: myClick has four prices,
-- they are set in an ADR by the founders, and they have moved zero times. If prices
-- ever become something a non-engineer changes weekly, this becomes a table with a
-- writer function and an audit trail, and this header is the record of why it was not
-- one first.
--
-- ---------------------------------------------------------------------------
-- VAT IS EXCLUSIVE, AND THIS CARD SAYS SO TWICE
-- ---------------------------------------------------------------------------
-- R99 and R49 are EX-VAT. ADR-0042 states them as bare rands and is silent on VAT,
-- which is fine for an ADR arguing about pricing strategy and is not fine for an
-- invoice to a South African school. So the posture is carried explicitly, in two
-- independent ways, because either alone is a way to be misread:
--
--   1. IN THE COLUMN NAMES. amount_ex_vat, vat_amount, amount_incl_vat. There is no
--      column called `amount`, and that absence is the point -- a caller cannot
--      accidentally render the wrong one under the word "total", because neither name
--      is available to be mistaken for a total.
--   2. IN A COLUMN OF ITS OWN. vat_treatment reads 'exclusive' on every row. A name
--      is a convention a reader has to know; this is a value a reader can assert on,
--      and the test below does.
--
-- The console can therefore show VAT as its own line, which is what a school's finance
-- office needs in order to reclaim it, and can never print an ex-VAT figure under the
-- word "total".
--
-- The rate itself is NOT in the VALUES list -- see _vat_rate_percent for why a
-- statutory number written six times is a rate change that has to be right six times.
-- It is joined on, so every row carries the same rate by construction rather than by
-- six people typing 15.
--
-- ---------------------------------------------------------------------------
-- WHAT IS ON THE CARD, AND WHY THE COLUMNS ARE SHAPED THIS WAY
-- ---------------------------------------------------------------------------
-- The card spans two genuinely different kinds of thing, and it has to, because the
-- Licences page prices both on one screen: RECURRING SEATS (a Photographer or
-- Streaming licence, charged every month) and ONE-OFF CONSUMABLES (a Flow Expansion
-- Pack, charged once, rolling over -- ADR-0042 §2.6). charge_period says which, in a
-- word, so nothing has to infer recurrence from a code prefix.
--
--   code            the stable machine key. Server code and the console both address
--                   a price by this, never by label and never by row position.
--   product         the public.licence_product enum value for a SEAT, and NULL for a
--                   pack. This is the column that ties the card to the schema: a seat
--                   price that named a product the enum does not have would be a price
--                   for something the database cannot issue, and the test asserts every
--                   enum value has exactly one price and every seat price names a real
--                   enum value. A pack is not a licence and has no enum value; NULL
--                   here means "not a seat", not "unknown".
--   pack_gb         the size of a Flow Expansion Pack. NULL for a seat.
--   bundled_flow_gb what a SEAT carries per calendar month. 200 for Photographer
--                   (ADR-0042 §2.2). NULL -- NOT ZERO -- for Streaming, because a
--                   receiver is never Flow-metered at all (ADR-0042 §2.4); zero would
--                   say "you have an allowance of nothing", which invites a screen
--                   that renders a full progress bar against a denominator that does
--                   not exist. NULL for a pack, whose gigabytes are pack_gb.
--   includes_streaming  R99 includes R49 (ADR-0042 §2.3, enforced in
--                   _stream_entitlement_admits). It is on the card because it is the
--                   single fact that stops a school buying both seats for one teacher,
--                   and a page that prices them side by side without saying it invites
--                   exactly that purchase.
--
-- FLOW PACKS ARE PRICED FROM THE RATE, NOT BESIDE IT. The 'flow_gb' row carries the
-- flat R0.50/GB, and every pack's amount is that rate times its size -- 100/R50,
-- 250/R125, 500/R250, 1000/R500. ADR-0042 §2.6 and §3 refuse a volume discount
-- outright ("a regressive per-GB rate is non-proportional and reads as a telco
-- trick"), so proportionality is not a coincidence of these four figures, it is the
-- decision, and the test asserts it by dividing rather than by comparing four
-- literals. If somebody ever edits a pack price by hand, that test is what says the
-- policy was broken.
--
-- ONE TERABYTE IS ONE THOUSAND GIGABYTES HERE, AND THAT IS FORCED, NOT CHOSEN.
-- ADR-0042 sells "1 TB R500" at a flat R0.50/GB. 1024 GB at R500 is R0.488/GB, which
-- IS a volume discount -- the exact thing the same sentence refuses. So the decimal
-- terabyte is the only reading under which the ADR is self-consistent, the code is
-- 'flow_pack_1000' rather than 'flow_pack_1tb' so nobody has to remember which
-- convention was meant, and the proportionality test is what would catch a future
-- edit to 1024.
--
-- STABLE, not IMMUTABLE, because _vat_rate_percent is called through a join and the
-- honest posture for a card that will one day take a date is not to promise the
-- planner it never changes. It reads no table today.
--
-- GRANTED TO authenticated. A rate card is a published price list -- it is on the
-- marketing site's job description, not the confidential half of the schema. It
-- carries no organisation, no discount and no personal data, and it is the same
-- number for every caller. anon is still refused, in line with every other function
-- in this schema (0089): there is no signed-out surface that needs it.
-- ---------------------------------------------------------------------------
create or replace function public.list_product_prices()
returns table (
    code               text,
    product            public.licence_product,
    label              text,
    charge_period      text,
    pack_gb            numeric,
    bundled_flow_gb    numeric,
    includes_streaming boolean,
    currency           text,
    vat_treatment      text,
    vat_rate_percent   numeric,
    amount_ex_vat      numeric,
    vat_amount         numeric,
    amount_incl_vat    numeric
)
language sql
stable
security definer
set search_path = ''
as $$
    -- THE FIGURES. ADR-0042 §2.3 and §2.6. Everything below this list is arithmetic.
    with card (code, product, label, charge_period, pack_gb, bundled_flow_gb,
               includes_streaming, amount_ex_vat, sort) as (
        values
            -- Recurring seats.
            ('photographer',   'photographer'::public.licence_product, 'Photographer',
                 'month', null::numeric, 200::numeric, true,   99.00::numeric, 1),
            ('streaming',      'streaming'::public.licence_product,    'Streaming',
                 'month', null::numeric, null::numeric, false,  49.00::numeric, 2),
            -- The flat Flow rate. On the card because the page prints "R0.50 a GB,
            -- flat" beside the pack buttons, and that caption must come from the same
            -- place the pack prices do or the two can disagree.
            ('flow_gb',        null::public.licence_product,           'Flow',
                 'once',  1::numeric,    null::numeric, false,   0.50::numeric, 3),
            -- Flow Expansion Packs. Each amount is the rate above times the size; the
            -- test divides to prove it, because "no volume discount" is the decision
            -- and four literals that happen to agree are not a decision.
            ('flow_pack_100',  null::public.licence_product,           'Flow Expansion Pack, 100 GB',
                 'once',  100::numeric,  null::numeric, false,  50.00::numeric, 4),
            ('flow_pack_250',  null::public.licence_product,           'Flow Expansion Pack, 250 GB',
                 'once',  250::numeric,  null::numeric, false, 125.00::numeric, 5),
            ('flow_pack_500',  null::public.licence_product,           'Flow Expansion Pack, 500 GB',
                 'once',  500::numeric,  null::numeric, false, 250.00::numeric, 6),
            -- One decimal terabyte. 1024 GB at R500 would be R0.488/GB, which is the
            -- volume discount ADR-0042 §3 refuses in as many words.
            ('flow_pack_1000', null::public.licence_product,           'Flow Expansion Pack, 1 TB',
                 'once',  1000::numeric, null::numeric, false, 500.00::numeric, 7)
    )
    select
        c.code,
        c.product,
        c.label,
        c.charge_period,
        c.pack_gb,
        c.bundled_flow_gb,
        c.includes_streaming,
        -- One currency, stated rather than assumed. A bare "99.00" on a wire is a
        -- number; "99.00 ZAR" is a price.
        'ZAR'::text,
        -- The posture as a VALUE, not only as a naming convention (see the header).
        'exclusive'::text,
        v.rate,
        c.amount_ex_vat,
        round(c.amount_ex_vat * v.rate / 100, 2),
        c.amount_ex_vat + round(c.amount_ex_vat * v.rate / 100, 2)
      from card c
      -- ONE rate for the whole card, by construction. Joined rather than repeated in
      -- the VALUES list so that a rate change is one edit in _vat_rate_percent and
      -- cannot land on five rows out of seven.
      cross join lateral (select public._vat_rate_percent() as rate) v
     order by c.sort;
$$;

comment on function public.list_product_prices() is
    'ADR-0042 §2.3 / §2.6 -- THE RATE CARD: one row per thing myClick sells, seats and Flow packs together, because the Licences page prices both on one screen. A FUNCTION AND NOT A TABLE (founder decision 2026-08-14): a price table has no writer function and no admin UI, so changing a price would mean either a migration that is really a data backfill, or an operator hand-editing production; a canonical file goes through a pull request, the CI gate and the single-transaction deploy runner, and server-side code reads the price from here rather than from a figure the browser posted, so the client can never dictate what an order costs. VAT IS EXCLUSIVE and the card says so twice -- in the column names (amount_ex_vat / vat_amount / amount_incl_vat, with no column called `amount` for a caller to mistake for a total) and in vat_treatment, which reads ''exclusive'' on every row so the posture can be asserted rather than assumed. The rate itself is joined from _vat_rate_percent rather than written per row: it is a statutory number, and per-row copies mean a rate change that has to be right seven times. bundled_flow_gb is NULL and not zero for Streaming, because a receiver is never Flow-metered at all. Pack amounts are the flat R0.50/GB times the size -- ADR-0042 §3 refuses a volume discount, so 1 TB is one THOUSAND GB (1024 at R500 would be R0.488/GB, which is that discount). Granted to authenticated: a published price list carries no organisation, no discount and no personal data, and is the same for every caller.';

revoke execute on function public.list_product_prices() from public, anon;
grant  execute on function public.list_product_prices()  to authenticated;
