-- public.quote_organisation_seat_order
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- quote_organisation_seat_order(organisation, photographer_seats, streaming_seats,
--                               flow_pack_gb) -> EXACTLY ONE ROW for an admin
--
-- "WHAT WOULD THIS COST?" -- the third job of the Licences page
-- (docs/organisation-licences-page-design.md §1): give an easy way to add to what you
-- own, and immediately see what the new commitment would be. BEFORE committing, not
-- after.
--
-- THIS EXISTS BECAUSE THE CONSOLE RENDERS AND MUST NOT COMPUTE. Every other figure on
-- that page is a fact the server already held; the pending total is a HYPOTHETICAL,
-- and nothing in this schema had ever worked one out. The tempting alternative is for
-- the browser to multiply the unit price it already has on screen by the number in
-- the stepper. It gets the right answer at most discounts and the wrong one at some,
-- because _quote_organisation_seat_money's rounding is CHAINED rather than parallel
-- -- and the failure mode is the worst available here: the page quotes one figure,
-- the administrator presses the button, and the order records another, off by a cent,
-- on the one screen in the product built for somebody spending money.
--
-- So it is a round trip per stepper press. That is the cost, it is paid knowingly,
-- and it is what makes the number on the button the number on the invoice.
--
-- IT IS A READ AND IT WRITES NOTHING. Asking what eleven seats would cost provisions
-- nothing, records nothing and audits nothing -- a quote is a question. STABLE says
-- so to the planner and the name says so to a reader.
--
-- NO FLOOR CHECK, DELIBERATELY. Asking what three seats would cost while six are
-- handed out is a perfectly good question, and refusing to answer it would leave the
-- console unable to explain the floor with a figure. The floor is enforced where a
-- seat would actually be taken off somebody -- in place_organisation_seat_order --
-- and the console clamps its steppers to the same quantity so the refusal is a
-- backstop rather than a routine.
--
-- ADMIN-GATED INSIDE THE QUERY, and it returns ZERO ROWS rather than raising, exactly
-- as get_organisation_dashboard, get_organisation_billing and
-- list_organisation_members do. A non-admin, and an admin of a suspended
-- Organisation, get an empty result. The console treats zero rows as the fault it is
-- and says so, rather than painting a screen of zeros.
--
-- IT ECHOES BACK THE COUNTS IT WAS ASKED ABOUT. photographer_seats and
-- streaming_seats on the returned row are what the quote was computed for, clamped at
-- zero. A console that fired several quotes as an administrator pressed a stepper
-- three times has to be able to tell which answer belongs to what is currently on
-- screen; without the echo it would have to trust arrival order, and an out-of-order
-- response would print a total for a basket nobody is looking at.
--
-- STABLE, security definer, empty search_path. Granted to authenticated: it carries
-- this Organisation's negotiated discount, which its admin is entitled to see
-- (ADR-0055 §2.1), and nothing else that is not on the public rate card.
-- ---------------------------------------------------------------------------
create or replace function public.quote_organisation_seat_order(
    p_organisation_id    uuid,
    p_photographer_seats integer,
    p_streaming_seats    integer,
    p_flow_pack_gb       numeric default 0
)
returns table (
    organisation_id             uuid,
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
    select
        o.id,
        q.currency,
        q.vat_treatment,
        q.vat_rate_percent,
        q.discount_percent,
        q.discount_applies,

        q.photographer_unit_ex_vat,
        q.streaming_unit_ex_vat,
        q.flow_gb_unit_ex_vat,

        q.photographer_seats,
        q.streaming_seats,
        q.photographer_monthly_ex_vat,
        q.streaming_monthly_ex_vat,

        q.monthly_subtotal_ex_vat,
        q.monthly_discount_ex_vat,
        q.monthly_net_ex_vat,
        q.monthly_vat_amount,
        q.monthly_total_incl_vat,

        q.pack_gb,
        q.pack_subtotal_ex_vat,
        q.pack_vat_amount,
        q.pack_total_incl_vat,

        q.soft_cap_amount_incl_vat,
        q.exceeds_soft_cap
      from public.organisation o
      cross join lateral public._quote_organisation_seat_money(
          o.id, p_photographer_seats, p_streaming_seats, p_flow_pack_gb) q
     where o.id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id);
$$;

comment on function public.quote_organisation_seat_order(uuid, integer, integer, numeric) is
    'What a seat order WOULD cost, before it is placed -- the third job of the Licences page. Exactly one row for an admin of an ACTIVE Organisation, ZERO for everybody else, admin-gated inside the query rather than by raising. IT EXISTS BECAUSE THE CONSOLE RENDERS AND MUST NOT COMPUTE: the pending total is the only figure on that page nothing in the schema had ever worked out, and a browser that multiplied the unit price by the stepper''s number would get it right at most discounts and wrong at some, because the arithmetic''s rounding is CHAINED -- so the page would quote one figure and the order record another. A round trip per stepper press is the price of the two agreeing. It is a READ: a quote provisions nothing, records nothing and audits nothing. No seat floor, deliberately -- asking what three seats would cost while six are handed out is a good question, and the floor belongs where a seat would actually be taken off somebody. It ECHOES BACK the counts it was asked about, so a console that fired several quotes in a row can tell which answer belongs to what is on screen instead of trusting arrival order. All of the arithmetic is _quote_organisation_seat_money''s; this adds the admin gate and nothing else.';

revoke execute on function public.quote_organisation_seat_order(uuid, integer, integer, numeric) from public, anon;
grant  execute on function public.quote_organisation_seat_order(uuid, integer, integer, numeric)  to authenticated;
