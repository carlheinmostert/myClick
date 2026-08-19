-- public._organisation_charge_summary
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_charge_summary(organisation) -> jsonb
--
-- A58. WHAT A PROOF-OF-CONCEPT WARNING SAYS THE ORGANISATION WILL BE CHARGED, frozen
-- into the notice row at the moment the warning is composed.
--
-- IT IS THE SAME ARITHMETIC THE LICENCES PAGE PRINTS, and that is the whole reason it
-- exists rather than the sweep building the object inline. _quote_organisation_seat_money
-- is the one copy of the chained rounding (discount before VAT, each figure derived from
-- the ROUNDED one above it), and get_organisation_billing and quote_organisation_seat_order
-- are already its callers. A warning that quoted a figure the school's own page does not
-- show is the disagreement about money, between two pieces of our own code, that having one
-- copy exists to prevent.
--
-- ---------------------------------------------------------------------------
-- IT COUNTS SEATS ITSELF, AND CANNOT REUSE get_organisation_billing
-- ---------------------------------------------------------------------------
-- The obvious implementation is to call get_organisation_billing and serialise the row.
-- It cannot: that function is ADMIN-GATED INSIDE ITS OWN QUERY on
-- is_organisation_admin(), which reads auth.uid(). The sweep runs under pg_cron with no
-- JWT at all, so auth.uid() is null, so get_organisation_billing returns ZERO ROWS and a
-- naive caller would compose a warning saying nothing is owed.
--
-- So the seat counts are taken here. They are narrower than get_organisation_billing's,
-- deliberately: THE MONEY IS ON WHAT IS OWNED, not on what is handed out, so this counts
-- owned seats per product and does not compute assigned or held at all. Those two exist on
-- the Licences page to answer "can I give somebody a seat", which is not a question a
-- billing warning asks.
--
-- ---------------------------------------------------------------------------
-- ZERO SEATS PRODUCES A REAL SUMMARY, NOT AN ABSENT ONE
-- ---------------------------------------------------------------------------
-- An Organisation on a proof of concept that has bought nothing is a completely ordinary
-- case, and the honest warning for it says the monthly total will be R0.00 rather than
-- saying nothing. count(*) filter over an empty set is 0, not null, so the quote is asked
-- for zero seats and returns zeros the whole way down.
--
-- AN UNKNOWN ORGANISATION RETURNS NULL, and the caller must not store that.
-- _quote_organisation_seat_money reads FROM public.organisation, so an id that matches no
-- row yields no quote row, the lateral join drops the whole result, and this returns SQL
-- NULL. organisation_billing_notice.charge_summary is NOT NULL, so an insert built on that
-- null fails loud rather than storing an empty warning. That is the intended shape: the
-- only caller selects the Organisation out of the same table one statement earlier, so a
-- null here means something raced or was deleted, and a warning about a school that does
-- not exist should not be composable.
--
-- THE PACK ARGUMENT IS ZERO, for get_organisation_billing's reason: a Flow Expansion Pack
-- is a one-off (ADR-0042 2.6) and this is a MONTHLY commitment. Every money key is prefixed
-- monthly_ so a renderer cannot fold a purchase that happened once into an annual figure.
--
-- Internal: granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_charge_summary(p_organisation_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
    with counted as (
        -- Aggregates with no GROUP BY, so this is always exactly one row of honest zeros
        -- for an Organisation that owns nothing.
        select
            count(*) filter (where l.product = 'photographer')::integer as p_owned,
            count(*) filter (where l.product = 'streaming')::integer    as s_owned
          from public.licence l
         where l.organisation_id = p_organisation_id
    )
    select jsonb_build_object(
               'currency',                    q.currency,
               'vat_treatment',               q.vat_treatment,
               'vat_rate_percent',            q.vat_rate_percent,

               'photographer_seats',          q.photographer_seats,
               'photographer_unit_ex_vat',    q.photographer_unit_ex_vat,
               'photographer_monthly_ex_vat', q.photographer_monthly_ex_vat,

               'streaming_seats',             q.streaming_seats,
               'streaming_unit_ex_vat',       q.streaming_unit_ex_vat,
               'streaming_monthly_ex_vat',    q.streaming_monthly_ex_vat,

               'monthly_subtotal_ex_vat',     q.monthly_subtotal_ex_vat,
               'discount_percent',            q.discount_percent,
               'discount_applies',            q.discount_applies,
               'monthly_discount_ex_vat',     q.monthly_discount_ex_vat,
               'monthly_net_ex_vat',          q.monthly_net_ex_vat,
               'monthly_vat_amount',          q.monthly_vat_amount,
               'monthly_total_incl_vat',      q.monthly_total_incl_vat
           )
      from counted c
      cross join lateral public._quote_organisation_seat_money(
                            p_organisation_id, c.p_owned, c.s_owned, 0) q;
$$;

comment on function public._organisation_charge_summary(uuid) is
    'A58 - the monthly charge summary frozen onto a proof-of-concept warning, built from _quote_organisation_seat_money so the figure in the warning and the figure on the school''s own Licences page are the same arithmetic and cannot disagree. It counts OWNED seats itself rather than calling get_organisation_billing, which is admin-gated on auth.uid() inside its own query and returns zero rows to the sweep''s pg_cron session - a caller that did not notice would compose a warning saying nothing is owed. Narrower than that function on purpose: the money is on what is owned, so assigned and held are not computed at all. An Organisation that owns nothing gets a real summary of zeros, not an absent one. An UNKNOWN Organisation returns SQL NULL, which the NOT NULL charge_summary column turns into a loud insert failure rather than an empty warning. The pack argument is zero because a Flow Expansion Pack is a one-off and this is a monthly commitment. Internal: granted to nobody.';

revoke all on function public._organisation_charge_summary(uuid) from public, anon, authenticated;
