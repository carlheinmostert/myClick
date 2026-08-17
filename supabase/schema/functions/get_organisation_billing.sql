-- public.get_organisation_billing
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_billing(organisation) -> EXACTLY ONE ROW
--
-- THE LICENCES PAGE'S MONEY. It answers the second of that page's three jobs --
-- "show what their current financial commitment is, one number a bursar can put in a
-- budget" (docs/organisation-licences-page-design.md §1) -- and it answers it with
-- the arithmetic done HERE, so that no part of the sum a school is asked to pay is
-- computed in a browser.
--
-- A NEW FUNCTION RATHER THAN A WIDER get_organisation_dashboard, deliberately.
-- Adding these columns to the dashboard is a RETURNS TABLE change; `create or
-- replace` refuses one, so it would be a drop-and-recreate -- and a DROP inside a
-- canonical file is refused outright by scripts/sql_functions.py's lint, which
-- quotes the 0018 failure in its own error string. 0018 is the scar: create_account
-- sat anon-executable for fourteen migrations after a recreate reset its ACL to the
-- PostgreSQL default. A NEW function has no ACL to lose, and its grants are asserted
-- below. The duplication of the seat counts against the dashboard is the price of
-- that, paid knowingly: both read the same three predicates off public.licence, and
-- the test asserts the two functions agree.
--
-- ALWAYS EXACTLY ONE ROW for an admin of an ACTIVE organisation, and ZERO for
-- anybody else, admin-gated INSIDE the query exactly as get_organisation_dashboard,
-- list_organisation_members and list_organisation_seats are -- a non-admin, and an
-- admin of a suspended organisation, get an empty result rather than an error. A
-- school that has bought nothing must still see honest zeros rather than a blank
-- screen, so this reads FROM the organisation and derives everything else by
-- scalar subquery.
--
-- ---------------------------------------------------------------------------
-- AVAILABLE IS OWNED MINUS ASSIGNED MINUS HELD, AND THAT IS THE POINT OF IT
-- ---------------------------------------------------------------------------
-- The tempting definition is owned minus assigned, and it is wrong. Since 0117 a
-- seat can be HELD for somebody who has been invited and has not arrived, and it
-- leaves the pool the instant it is reserved. A page whose "Available" column
-- counted only assignees would offer the administrator a seat it cannot hand to
-- anybody -- they would press assign, and the seat would already be spoken for.
-- request_organisation_seat_change floors on the same wider quantity and says so in
-- capitals in its own header; this column is the read-side half of that rule, and
-- the design document records it as the correction the page had to take from the
-- code (§11.1).
--
-- HELD APPLIES THE LIVENESS PREDICATE, exactly as the dashboard does and
-- deliberately unlike list_organisation_seats. A reservation against an invitation
-- that has been cancelled, has expired, or has been redeemed leaves
-- held_for_invitation_id set on the row while the seat is genuinely spare again
-- (_seat_is_spare, 0117). This function is doing POOL ARITHMETIC, so it asks
-- _organisation_invitation_is_live; list_organisation_seats is an INVENTORY of what
-- is written on each row and returns the raw pointer. Both are right for their job
-- and they are not interchangeable.
--
-- ---------------------------------------------------------------------------
-- THE MONEY IS ON WHAT IS OWNED, NOT ON WHAT IS HANDED OUT
-- ---------------------------------------------------------------------------
-- An organisation pays for the seat it bought whether or not a person is sitting in
-- it. That is what makes "Available: 2" a number worth showing rather than a
-- curiosity, and it is why the line total multiplies OWNED. Billing on assigned
-- seats would mean a school's invoice fell when a teacher left, which is not what
-- was agreed and not what any seat-based licensing anywhere does.
--
-- ---------------------------------------------------------------------------
-- THE ADMIN SEES THE DISCOUNT AND CANNOT SET IT (new decision, 2026-08-14)
-- ---------------------------------------------------------------------------
-- discount_percent has been on public.organisation since 0104 and until now no
-- granted function returned it: set_organisation_discount is granted to NOBODY, and
-- the string "discount" appeared nowhere in web/console/. ADR-0055 §3 is what put it
-- behind an operator, and reading §3 carefully is the whole of this decision -- it
-- constrains who may SET the discount and is SILENT on who may SEE it. Those are
-- different questions and only the first was answered.
--
-- So this returns it, and the reasoning is that a negotiated discount the customer
-- cannot see is not a discount, it is a secret. A school that agreed 10% off with a
-- salesperson has to be able to check that 10% off is what it is being charged;
-- withholding it means the only way to verify the invoice is to ask us, which turns
-- an arithmetic question into a support ticket. The page shows it in the invoice
-- idiom -- list prices, then a discount line, then the total -- which is the shape
-- every person who has read an invoice already knows, and which keeps the number
-- visible without implying it is a control (design §4.2). The hint beside it says
-- where it came from and that this console cannot change it.
--
-- Nothing about ADR-0055 §3 is weakened: set_organisation_discount is untouched and
-- still granted to nobody, and the test below asserts that authenticated cannot call
-- it. Seeing a number and being able to write it are separate grants and this wave
-- adds only the first.
--
-- discount_applies IS A COLUMN BECAUSE THE PAGE NEEDS THE QUESTION ANSWERED, NOT THE
-- NUMBER INSPECTED. Design §4.2: when there is no discount, the discount line is not
-- rendered at all -- a row reading "Discount R0.00" invites "how do I get one?",
-- which is a sales conversation rather than a console. The console could test
-- discount_percent > 0 itself; making it a column means the rule is decided once, on
-- the server, rather than in whichever renderers grow later.
--
-- WHAT THIS COLUMN CANNOT TELL YOU, STATED PLAINLY. organisation.discount_percent is
-- `numeric(5,2) NOT NULL DEFAULT 0` and set_organisation_discount stamps no
-- set-at time and writes no organisation audit row. There is therefore NO state in
-- this schema that distinguishes "a discount was never negotiated" from "a discount
-- was negotiated and agreed at zero". Both are 0, both read discount_applies =
-- false, and this function deliberately does not invent a difference -- returning
-- NULL for one of them would be a distinction with no fact behind it, and a console
-- rendering "—" against "0%" would be reporting a state the database has never held.
-- If that difference is ever wanted commercially it is a real schema change: a
-- discount_set_at column, stamped by set_organisation_discount. The test below
-- asserts the two cases are identical, so this paragraph cannot quietly stop being
-- true.
--
-- ---------------------------------------------------------------------------
-- VAT IS EXCLUSIVE, AND THE LINES ADD UP EXACTLY
-- ---------------------------------------------------------------------------
-- Every figure named _ex_vat excludes VAT; monthly_total_incl_vat is the only column
-- on this row that is a total in the sense a bursar means, and it is the only one
-- whose name says "incl". There is no column called `total`.
--
-- THE ARITHMETIC IS NO LONGER HERE. It moved, verbatim, into
-- _quote_organisation_seat_money, which this function now calls with the seat counts
-- it has just counted. That is not tidying: the Licences page also has to print what
-- the Organisation WOULD pay if a pending order were placed, and nothing in this
-- schema had ever computed a hypothetical. Two functions each holding this rounding
-- is a page that quotes one figure while the order records another -- the exact
-- disagreement about money, between two pieces of code, that the paragraph below
-- exists to prevent. There is now one copy, and every reader of it is a caller.
--
-- What that shared function does, restated here because it is the property this
-- header has always been about. The order is DISCOUNT FIRST, THEN VAT ON THE
-- DISCOUNTED AMOUNT: VAT is charged on the consideration actually payable, so a 10%
-- discount reduces the VAT with it, and taxing the list price then discounting the
-- tax-inclusive figure gives a different, wrong number quietly. And the rounding is
-- CHAINED, NOT PARALLEL -- each figure derived from the ROUNDED figure above it:
--
--     subtotal = photographer_line + streaming_line        (exact; seats x 2dp price)
--     discount = round(subtotal x discount_percent / 100, 2)
--     net      = subtotal - discount                       (exact, by subtraction)
--     vat      = round(net x vat_rate_percent / 100, 2)
--     total    = net + vat                                 (exact, by addition)
--
-- so subtotal - discount = net and net + vat = total hold EXACTLY at two decimals,
-- which is the property that makes the printed page add up. The naive version
-- computes each figure independently from the subtotal at full precision and rounds
-- them all at the end; that version produces invoices whose columns are each
-- individually correct and which are out by a cent when a human adds them, and the
-- human is always right in that argument. The test asserts both identities, and
-- asserts that this function and the quote agree at the current counts.
--
-- THE PACK ARGUMENT IS ZERO, DELIBERATELY. A Flow Expansion Pack is a one-off and
-- this row is a monthly commitment; passing anything else would put a purchase that
-- happens once into a figure a bursar puts in an annual budget.
--
-- ONE-OFF PURCHASES ARE NOT ON THIS ROW. A Flow Expansion Pack is a consumable
-- charged once (ADR-0042 §2.6); the monthly commitment is seats and nothing else.
-- Every money column here is prefixed `monthly_` for exactly that reason -- a pack
-- silently folded into a figure a bursar puts in an annual budget would overstate
-- the year by eleven months of a purchase that happened once. Pack prices are on
-- list_product_prices, where the page reads them for its top-up buttons.
--
-- STABLE, security definer, empty search_path, admin-gated in the query -- the same
-- posture as every other organisation read.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_billing(p_organisation_id uuid)
returns table (
    organisation_id              uuid,
    name                         text,
    state                        public.organisation_state,
    currency                     text,
    vat_treatment                text,
    vat_rate_percent             numeric,

    photographer_unit_ex_vat     numeric,
    photographer_seats_owned     integer,
    photographer_seats_assigned  integer,
    photographer_seats_held      integer,
    photographer_seats_available integer,
    photographer_monthly_ex_vat  numeric,

    streaming_unit_ex_vat        numeric,
    streaming_seats_owned        integer,
    streaming_seats_assigned     integer,
    streaming_seats_held         integer,
    streaming_seats_available    integer,
    streaming_monthly_ex_vat     numeric,

    monthly_subtotal_ex_vat      numeric,
    discount_percent             numeric,
    discount_applies             boolean,
    monthly_discount_ex_vat      numeric,
    monthly_net_ex_vat           numeric,
    monthly_vat_amount           numeric,
    monthly_total_incl_vat       numeric
)
language sql
stable
security definer
set search_path = ''
as $$
    with org as (
        -- The discount is deliberately NOT read here any more: the quote reads it,
        -- once, from the same row, so there is no second place it could be applied.
        select o.id, o.name, o.state
          from public.organisation o
         where o.id = p_organisation_id
           and public.is_organisation_admin(p_organisation_id)
    ),
    -- The three seat facts per product, counted off public.licence with the SAME
    -- predicates get_organisation_dashboard uses. Held applies the liveness
    -- predicate because this is pool arithmetic; see the header.
    seats as (
        select
            l.product,
            count(*)::integer as owned,
            count(*) filter (where l.assignee_id is not null)::integer as assigned,
            count(*) filter (
                where l.held_for_invitation_id is not null
                  and public._organisation_invitation_is_live(l.held_for_invitation_id)
            )::integer as held
          from public.licence l
         where l.organisation_id = p_organisation_id
         group by l.product
    ),
    -- LEFT JOINed and coalesced below, so a product with no seats at all reads
    -- three honest zeros rather than dropping its row out of the arithmetic and
    -- taking the subtotal with it.
    counted as (
        select
            coalesce((select s.owned    from seats s where s.product = 'photographer'), 0) as p_owned,
            coalesce((select s.assigned from seats s where s.product = 'photographer'), 0) as p_assigned,
            coalesce((select s.held     from seats s where s.product = 'photographer'), 0) as p_held,
            coalesce((select s.owned    from seats s where s.product = 'streaming'), 0)    as s_owned,
            coalesce((select s.assigned from seats s where s.product = 'streaming'), 0)    as s_assigned,
            coalesce((select s.held     from seats s where s.product = 'streaming'), 0)    as s_held
    )
    select
        o.id,
        o.name,
        o.state,
        q.currency,
        -- The posture, restated on the organisation's own row rather than left to be
        -- looked up on the rate card. A screen that renders this row and never calls
        -- list_product_prices must still be unable to print an ex-VAT figure as a
        -- total by accident.
        q.vat_treatment,
        q.vat_rate_percent,

        q.photographer_unit_ex_vat,
        c.p_owned,
        c.p_assigned,
        c.p_held,
        -- Available is owned minus assigned minus HELD. greatest(...,0) is a floor
        -- against a state that should be impossible rather than a fudge over one: a
        -- seat is either assigned or held, never both (0117's
        -- licence_assignee_or_reservation), so the three can only sum past owned if
        -- that constraint has been defeated. A negative "Available" on a screen is
        -- worse than a zero, and the honest zero is what the seat-change floor also
        -- reads.
        greatest(c.p_owned - c.p_assigned - c.p_held, 0),
        -- THE LINE IS ON OWNED SEATS: a school pays for the seat it bought whether or
        -- not somebody is sitting in it. That is what the quote was handed.
        q.photographer_monthly_ex_vat,

        q.streaming_unit_ex_vat,
        c.s_owned,
        c.s_assigned,
        c.s_held,
        greatest(c.s_owned - c.s_assigned - c.s_held, 0),
        q.streaming_monthly_ex_vat,

        q.monthly_subtotal_ex_vat,
        q.discount_percent,
        -- The page renders no discount line at all when this is false (design §4.2).
        -- Decided in the quote, once, rather than in whichever renderers grow later.
        q.discount_applies,
        q.monthly_discount_ex_vat,
        q.monthly_net_ex_vat,
        q.monthly_vat_amount,
        q.monthly_total_incl_vat
      from org o
      cross join counted c
      -- ONE COPY OF THE ARITHMETIC. The pack argument is zero: this row is a MONTHLY
      -- commitment and a Flow Expansion Pack is a one-off.
      cross join lateral public._quote_organisation_seat_money(o.id, c.p_owned, c.s_owned, 0) q;
$$;

comment on function public.get_organisation_billing(uuid) is
    'The Licences page''s money read: what an Organisation owns per product, how much of it is genuinely spare, and what it costs a month. EXACTLY ONE row for an admin of an ACTIVE Organisation including before anything has been bought, ZERO for everybody else, admin-gated inside the query rather than by raising. A NEW function rather than a widened get_organisation_dashboard: widening is a RETURNS TABLE change, which is a drop-and-recreate, which scripts/sql_functions.py refuses inside a canonical file quoting the 0018 ACL scar -- a new function has no ACL to lose. AVAILABLE IS OWNED MINUS ASSIGNED MINUS HELD (0117): a seat reserved for somebody invited is out of the pool exactly as an assigned one is, so counting only assignees would offer a seat that cannot be handed to anybody; held applies the liveness predicate, unlike list_organisation_seats, because this is pool arithmetic and that is an inventory. THE MONEY IS ON WHAT IS OWNED, not what is handed out -- a school pays for the seat it bought whether or not somebody sits in it. THE ADMIN SEES THE DISCOUNT AND CANNOT SET IT (new decision 2026-08-14): ADR-0055 §3 constrains who may SET discount_percent and is silent on who may SEE it, and a negotiated discount the customer cannot see is a secret rather than a discount; set_organisation_discount stays granted to nobody. Because the column is NOT NULL DEFAULT 0 with no set-at stamp, "never negotiated" and "agreed at zero" are ONE state and this function does not invent a second. VAT IS EXCLUSIVE, discount is applied BEFORE VAT (tax falls on the consideration actually payable), and the rounding is CHAINED -- each figure derives from the rounded one above it -- so subtotal minus discount equals net and net plus VAT equals total exactly at two decimals, which is what makes the printed page add up. THE ARITHMETIC ITSELF LIVES IN _quote_organisation_seat_money, which this function calls with the seat counts it has just counted: the page also has to print what the Organisation WOULD pay under a pending order, and two copies of that chained rounding is a page quoting one figure while the order records another. Every money column is prefixed monthly_ because a Flow Expansion Pack is a one-off and must never enter a figure a bursar puts in an annual budget; pack prices are on list_product_prices.';

revoke execute on function public.get_organisation_billing(uuid) from public, anon;
grant  execute on function public.get_organisation_billing(uuid)  to authenticated;
