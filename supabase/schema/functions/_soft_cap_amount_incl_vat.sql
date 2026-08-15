-- public._soft_cap_amount_incl_vat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _soft_cap_amount_incl_vat() -> the monthly GROSS figure above which an order is
-- flagged to an operator
--
-- FIVE THOUSAND RAND. One number, one line, one place -- the same shape as
-- _vat_rate_percent and _organisation_flow_grace_window, and for the same reason: two
-- functions that could disagree about a threshold is a threshold that means nothing.
--
-- IT IS AN ALERT, NOT A BRAKE, AND THE NAME OF THIS FILE DOES NOT SAY SO -- so it is
-- said here, in the one place a reader who is about to use it will look. An order
-- over this figure STILL PROVISIONS. place_organisation_seat_order records that it
-- crossed and appends an audit row an operator can find; it does not refuse.
--
-- The reason is the whole design of the Licences page. Seats go live at once
-- (docs/organisation-licences-page-design.md §5) because a school's finance office
-- pays on a cycle we cannot speed up, and a teacher shooting Monday's gala cannot
-- wait for Thursday's batch. A cap that BLOCKED would break that promise in exactly
-- the case where the money is largest and the customer is most valuable -- the school
-- adding forty seats before a photo day. What a large order genuinely needs is a
-- human looking at it, which is what the flag is.
--
-- IT IS MEASURED ON THE GROSS, AND THE NAME SAYS SO. The cap is a commercial
-- judgement about credit exposure, and exposure is what the school is invoiced --
-- which is the VAT-inclusive figure. Measuring it on the net would silently raise the
-- real cap by the tax, and a threshold that is 15% higher than the number written in
-- the decision is the kind of wrong nobody notices until an operator asks why the
-- flag never fires.
--
-- IT IS MONTHLY, AND A FLOW PACK IS NOT IN IT. A pack is a one-off (ADR-0042 §2.6);
-- folding it into a figure compared against a monthly cap would trip the alert on a
-- single purchase that recurs never.
--
-- NO PER-ORGANISATION CAP, DELIBERATELY. A negotiated cap is a real thing a
-- salesperson might want and it is not this: it would be a column on
-- public.organisation with a setter, an audit trail and an operator surface, which is
-- four things nobody has asked for. One figure, until a second is needed.
--
-- IMMUTABLE, because it is a constant: the planner may fold it once rather than
-- calling it per row.
--
-- Internal: granted to nobody. No client decides whether an order is large.
-- ---------------------------------------------------------------------------
create or replace function public._soft_cap_amount_incl_vat()
returns numeric
language sql
immutable
set search_path = ''
as $$
    select 5000.00::numeric;
$$;

comment on function public._soft_cap_amount_incl_vat() is
    'The monthly VAT-INCLUSIVE figure above which a seat order is flagged to an operator -- R5 000, one number in one place, the same single-definition pattern as _vat_rate_percent. IT IS AN ALERT, NOT A BRAKE: an order over it still provisions, because the Licences page promises seats go live at once and a cap that blocked would break that promise in exactly the case where the money is largest. Measured on the GROSS because credit exposure is what the school is invoiced, and monthly because a Flow Expansion Pack is a one-off that must never be compared against a recurring threshold. Internal: granted to nobody.';

revoke all on function public._soft_cap_amount_incl_vat() from public, anon, authenticated;
