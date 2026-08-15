-- public._vat_rate_percent
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _vat_rate_percent() -> the South African standard VAT rate, as a PERCENT
--
-- FIFTEEN. One statutory number, one line, one place.
--
-- WHY THE VAT RATE DOES NOT LIVE IN THE RATE CARD. list_product_prices holds the
-- prices as a VALUES list, and the obvious thing is to put the rate in a column of
-- that list beside each amount. That is wrong, and the reason is what a VAT rate
-- IS: it is not a property of a Photographer seat, or of a 250 GB Flow pack, or of
-- anything myClick decides. It is an act of Parliament with a commencement date,
-- and when it moves it moves for every line on every invoice on the same morning.
-- Written per row, one statutory fact becomes six copies, a rate change has to be
-- right six times, and the failure mode of getting it right five times is a school
-- invoiced at two different rates on one page. Here it is one edit.
--
-- IT IS A PERCENT AND THE NAME SAYS SO. 15, not 0.15. This repo has already paid
-- for a column whose meaning was not in its name (0116: pack_balance_gb carried the
-- period's headroom and the console printed it under the word "bought"), and a bare
-- _vat_rate() is the same trap in miniature -- the one mistake available is
-- multiplying by 15 where 0.15 was meant, which overstates a school's VAT by a
-- hundredfold and reads as a plausible number rather than an obvious one. Every
-- caller divides by 100 in the open, where a reviewer can see it.
--
-- WHAT THIS DELIBERATELY IS NOT: a rate WITH A COMMENCEMENT DATE. The honest
-- long-term shape is a rate that is a function of a date, so an invoice raised
-- before a rate change is re-priced at the rate that applied on its day, and one
-- raised after is not. That is not built here, for one reason: nothing in this
-- schema records an invoice, an order, or a moment at which a price was quoted.
-- The whole slice is a READ that answers "what would this cost today", and today's
-- rate is the only rate a question about today can have. The moment an order
-- entity lands and records what was quoted -- docs/organisation-licences-page-
-- design.md §5, which requires exactly that -- this function grows a date argument
-- and every quoted line is stamped with the rate it was quoted at. That change is
-- a drop-and-create (a signature change), so it restates the grants and asserts
-- them, per the 0018 scar.
--
-- SOUTH AFRICA, STANDARD RATED, 15% since 1 April 2018. myClick's launch
-- jurisdictions are six (CLAUDE.md), and a second jurisdiction is a second rate.
-- That is deliberately NOT anticipated here: a rate keyed by country with no
-- customer outside South Africa would be an abstraction serving nobody, and the
-- registration question (where myClick is VAT-registered, which is not the same as
-- where the school is) has not been answered by anybody who can answer it. When it
-- is, this function takes the jurisdiction as an argument on the same drop-and-
-- create as the date.
--
-- IMMUTABLE, because it is a constant: the planner may fold it once rather than
-- calling it per row. Mirrors _signup_trial_window and
-- _organisation_flow_grace_window exactly -- the house pattern for a number that
-- two or more functions must not be able to disagree about.
--
-- Internal: granted to nobody. No client needs to call it, because
-- list_product_prices returns the rate as a column on every price it publishes, so
-- the console reads the rate from the same row as the amount it applies to.
-- ---------------------------------------------------------------------------
create or replace function public._vat_rate_percent()
returns numeric
language sql
immutable
set search_path = ''
as $$
    select 15::numeric;
$$;

comment on function public._vat_rate_percent() is
    'The South African standard VAT rate as a PERCENT (15, not 0.15) -- one statutory number in one place, the same single-definition pattern as _signup_trial_window and _organisation_flow_grace_window. It is deliberately NOT a column of list_product_prices'' VALUES list: a VAT rate is not a property of a Photographer seat or a Flow pack, it is an act of Parliament that moves for every line at once, and per-row copies mean a rate change that has to be right six times. The unit is in the name because the one available mistake -- 15 where 0.15 was meant -- overstates a school''s VAT a hundredfold and looks plausible. No commencement date and no jurisdiction argument yet, because nothing records an order or a moment at which a price was quoted, so the only question this schema can ask is "what does it cost today"; both arguments arrive on the same drop-and-create when an order entity lands. Internal: granted to nobody -- list_product_prices publishes the rate as a column beside every amount.';

revoke all on function public._vat_rate_percent() from public, anon, authenticated;
