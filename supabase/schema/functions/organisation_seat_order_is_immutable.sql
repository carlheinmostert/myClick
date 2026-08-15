-- public.organisation_seat_order_is_immutable
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- organisation_seat_order_is_immutable() -> trigger
--
-- AN ORDER IS IMMUTABLE ONCE PLACED, ENFORCED ON THE TABLE.
--
-- Founder decision: reducing seats is a separate act under the same floor rules, not
-- an edit of what was already bought. So the only thing an UPDATE may move on this
-- row is the progress of its invoice -- state, invoice_number, invoiced_at, paid_at
-- -- and a DELETE is refused outright.
--
-- WHY ON THE TABLE AND NOT ONLY IN THE FUNCTIONS. A rule that lives in a function is
-- a rule the next function forgets. Exactly one function may settle an order today
-- and it is granted to nobody, but the guarantee this row carries is a commercial one
-- -- "this is what the school agreed to pay, on that day, at those rates" -- and it
-- has to survive an operator with a psql prompt as well as a future RPC nobody has
-- written yet. 0112's recorded-address ratchet is the same shape and the same reason.
--
-- THE DELETE REFUSAL IS THE STRONGER HALF. An order edited leaves a diff somebody can
-- argue about; an order deleted leaves nothing, and what it deletes is the record of
-- seats that are still live and still being paid for. Cancelling a purchase is a
-- corrective order, which is a new row.
--
-- The cascade from organisation is deliberately NOT caught here: deleting an
-- Organisation row is not a path anything in this schema takes -- closure is
-- organisation.state = 'closed' -- and a trigger that refused the cascade would only
-- make a delete nobody performs fail in a more confusing place.
--
-- IT IS DEFINED IN 0129 AS WELL AS HERE, byte for byte, and that is the house pattern
-- rather than drift. A migration's CREATE TRIGGER needs the function to exist at the
-- moment it runs, and the deploy applies every migration before the first canonical
-- function -- so a from-zero apply would fail if this lived only here. 0112 does the
-- identical thing for organisation_membership_contact_email_ratchet. Every future
-- edit lands in THIS file; the migration's copy is history.
--
-- Granted to nobody: a trigger function is invoked by the table, never called.
-- ---------------------------------------------------------------------------
create or replace function public.organisation_seat_order_is_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' then
        raise exception 'organisation_seat_order: an order cannot be deleted. It is the record of what an Organisation agreed to pay, and a purchase that was made to disappear is the worst failure this table has available.'
            using errcode = 'restrict_violation';
    end if;

    if new.id                        is distinct from old.id
       or new.organisation_id        is distinct from old.organisation_id
       or new.placed_at              is distinct from old.placed_at
       or new.photographer_seats_before is distinct from old.photographer_seats_before
       or new.streaming_seats_before    is distinct from old.streaming_seats_before
       or new.photographer_seats_after  is distinct from old.photographer_seats_after
       or new.streaming_seats_after     is distinct from old.streaming_seats_after
       or new.flow_pack_topup_gb     is distinct from old.flow_pack_topup_gb
       or new.currency               is distinct from old.currency
       or new.vat_treatment          is distinct from old.vat_treatment
       or new.vat_rate_percent       is distinct from old.vat_rate_percent
       or new.discount_percent       is distinct from old.discount_percent
       or new.photographer_unit_ex_vat is distinct from old.photographer_unit_ex_vat
       or new.streaming_unit_ex_vat    is distinct from old.streaming_unit_ex_vat
       or new.flow_gb_unit_ex_vat      is distinct from old.flow_gb_unit_ex_vat
       or new.monthly_subtotal_ex_vat  is distinct from old.monthly_subtotal_ex_vat
       or new.monthly_discount_ex_vat  is distinct from old.monthly_discount_ex_vat
       or new.monthly_net_ex_vat       is distinct from old.monthly_net_ex_vat
       or new.monthly_vat_amount       is distinct from old.monthly_vat_amount
       or new.monthly_total_incl_vat   is distinct from old.monthly_total_incl_vat
       or new.pack_subtotal_ex_vat     is distinct from old.pack_subtotal_ex_vat
       or new.pack_vat_amount          is distinct from old.pack_vat_amount
       or new.pack_total_incl_vat      is distinct from old.pack_total_incl_vat
       or new.soft_cap_amount_incl_vat is distinct from old.soft_cap_amount_incl_vat
       or new.exceeds_soft_cap         is distinct from old.exceeds_soft_cap
       or new.note                     is distinct from old.note
       or new.payment_terms_days       is distinct from old.payment_terms_days
    then
        raise exception 'organisation_seat_order: an order is immutable once placed. Only its invoice state may move. Reducing seats is a separate act under the same floor rules, not an edit of what was already bought.'
            using errcode = 'restrict_violation';
    end if;

    return new;
end;
$$;

comment on function public.organisation_seat_order_is_immutable() is
    'The immutability ratchet on organisation_seat_order, enforced on the TABLE so no function can forget it. An order is immutable once placed: only state, invoice_number, invoiced_at and paid_at may move, and a DELETE is refused outright -- an order deleted takes with it the record of seats that are still live and still being paid for. Reducing seats is a corrective ORDER under the same floor rules, never an edit of one already placed. Also defined verbatim in migration 0129, because a CREATE TRIGGER in a migration needs its function to exist before the canonical apply runs; every future edit lands here.';

revoke execute on function public.organisation_seat_order_is_immutable() from public, anon, authenticated;
