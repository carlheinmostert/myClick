-- public.list_organisation_seat_orders
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_seat_orders(organisation) -> newest first, empty for anybody else
--
-- WHAT THE SCHOOL HAS BOUGHT AND WHAT IS STILL OWED FOR IT. The Licences page shows
-- the newest one as its placed-order block ("Your new seats are live. Invoice to
-- follow.") and the rest as history; an operator reads the whole list.
--
-- ---------------------------------------------------------------------------
-- OVERDUE IS DERIVED, NEVER STORED, AND THAT IS THE DECISION
-- ---------------------------------------------------------------------------
-- There are THREE states on the row -- placed, invoiced, paid -- and overdue is not
-- one of them. It is computed here from invoiced_at plus payment_terms_days against
-- now().
--
-- A fourth stored state would need something to flip it, and nothing in this schema
-- runs on a clock. There is no scheduler that walks unpaid orders; the crons that
-- exist drain queues and dispatch notices, and none of them is a billing sweep. A
-- stored overdue flag would therefore read "not overdue" forever, which is worse than
-- no flag at all -- it is a wrong answer with the authority of a column. Derived, it
-- is right the instant the day passes, with nothing running.
--
-- days_overdue rides along because the console renders and does not compute. It is
-- zero, not null, when nothing is overdue: a null would have to be branched on in
-- every renderer, and "overdue by 0 days" is never printed because is_overdue gates
-- the sentence.
--
-- NON-PAYMENT DOES NOT SUSPEND, AND THIS FUNCTION IS WHERE THAT IS VISIBLE.
-- organisation.state carries 'suspended' and it is the wrong lever: is_organisation_admin
-- requires state = 'active', so suspending a school blanks its whole console --
-- including this list, which is the invoice being chased. The console shows an
-- overdue order and nothing more. Whatever the eventual refusal is, it is not one
-- that hides the debt from the debtor.
--
-- ---------------------------------------------------------------------------
-- THE SEAT DELTA IS RETURNED, NOT LEFT TO THE RENDERER
-- ---------------------------------------------------------------------------
-- The row stores before and after; photographer_seats_delta and
-- streaming_seats_delta are the subtraction. It is here rather than in JavaScript for
-- the same reason the money is: one definition of what an order did, so the console
-- and an operator's query can never describe the same row differently.
--
-- ADMIN-GATED INSIDE THE QUERY, empty rather than an error, the same posture as every
-- other organisation read. An Organisation that has never ordered returns an EMPTY
-- LIST, and that is a legitimate state rather than a fault -- unlike
-- get_organisation_billing, which must always return exactly one row.
--
-- STABLE, security definer, empty search_path. Granted to authenticated.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_seat_orders(p_organisation_id uuid)
returns table (
    id                          uuid,
    placed_by                   uuid,
    placed_at                   timestamptz,

    photographer_seats_before   integer,
    streaming_seats_before      integer,
    photographer_seats_after    integer,
    streaming_seats_after       integer,
    photographer_seats_delta    integer,
    streaming_seats_delta       integer,
    flow_pack_topup_gb          numeric,

    currency                    text,
    vat_treatment               text,
    vat_rate_percent            numeric,
    discount_percent            numeric,
    photographer_unit_ex_vat    numeric,
    streaming_unit_ex_vat       numeric,
    flow_gb_unit_ex_vat         numeric,

    monthly_subtotal_ex_vat     numeric,
    monthly_discount_ex_vat     numeric,
    monthly_net_ex_vat          numeric,
    monthly_vat_amount          numeric,
    monthly_total_incl_vat      numeric,

    pack_subtotal_ex_vat        numeric,
    pack_vat_amount             numeric,
    pack_total_incl_vat         numeric,

    exceeds_soft_cap            boolean,

    state                       text,
    payment_terms_days          integer,
    invoice_number              text,
    invoiced_at                 timestamptz,
    due_at                      timestamptz,
    paid_at                     timestamptz,
    is_overdue                  boolean,
    days_overdue                integer,
    note                        text
)
language sql
stable
security definer
set search_path = ''
as $$
    select
        r.id,
        r.placed_by,
        r.placed_at,

        r.photographer_seats_before,
        r.streaming_seats_before,
        r.photographer_seats_after,
        r.streaming_seats_after,
        r.photographer_seats_after - r.photographer_seats_before,
        r.streaming_seats_after    - r.streaming_seats_before,
        r.flow_pack_topup_gb,

        r.currency,
        r.vat_treatment,
        r.vat_rate_percent,
        r.discount_percent,
        r.photographer_unit_ex_vat,
        r.streaming_unit_ex_vat,
        r.flow_gb_unit_ex_vat,

        r.monthly_subtotal_ex_vat,
        r.monthly_discount_ex_vat,
        r.monthly_net_ex_vat,
        r.monthly_vat_amount,
        r.monthly_total_incl_vat,

        r.pack_subtotal_ex_vat,
        r.pack_vat_amount,
        r.pack_total_incl_vat,

        r.exceeds_soft_cap,

        r.state,
        r.payment_terms_days,
        r.invoice_number,
        r.invoiced_at,
        -- Null until an invoice exists. A due date on an order nobody has invoiced
        -- would be a promise about a document that has not been written.
        (r.invoiced_at + make_interval(days => r.payment_terms_days)),
        r.paid_at,
        -- DERIVED. Never stored; see the header.
        (r.state <> 'paid'
         and r.invoiced_at is not null
         and now() > r.invoiced_at + make_interval(days => r.payment_terms_days)),
        greatest(
            0,
            case
                when r.state <> 'paid' and r.invoiced_at is not null
                then floor(extract(epoch from
                        (now() - (r.invoiced_at + make_interval(days => r.payment_terms_days))))
                        / 86400)::integer
                else 0
            end
        ),
        r.note
      from public.organisation_seat_order r
     where r.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by r.placed_at desc, r.id desc;
$$;

comment on function public.list_organisation_seat_orders(uuid) is
    'An Organisation''s seat orders, newest first -- what it bought, at what rates, and what is still owed. The Licences page renders the newest as its placed-order block and the rest as history. OVERDUE IS DERIVED FROM invoiced_at PLUS payment_terms_days AND IS NEVER STORED: there are three states (placed, invoiced, paid) and a fourth would need something to flip it, but nothing in this schema runs on a clock -- no cron walks unpaid orders -- so a stored flag would read "not overdue" forever, which is a wrong answer with the authority of a column. days_overdue rides along, zero rather than null, because the console renders and does not compute. NON-PAYMENT DOES NOT SUSPEND: is_organisation_admin requires state = ''active'', so suspending a school would blank the very console showing the invoice being chased -- the page shows an overdue order and nothing more. The seat DELTA is returned rather than subtracted in a renderer, so the console and an operator''s query can never describe the same order differently. Admin-gated inside the query; an Organisation that has never ordered returns an empty list, which is a legitimate state.';

revoke execute on function public.list_organisation_seat_orders(uuid) from public, anon;
grant  execute on function public.list_organisation_seat_orders(uuid)  to authenticated;
