-- public.settle_organisation_seat_order
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- settle_organisation_seat_order(order, state, invoice_number)
-- OPERATOR ONLY -- granted to NOBODY, reachable with the service role and no other
-- way, exactly like settle_organisation_seat_change_request, set_organisation_discount
-- and credit_organisation_flow_pack.
--
-- IT MOVES AN ORDER ALONG ITS INVOICE, AND IT MINTS AND RETIRES NOTHING. The seats
-- went live when the order was placed; this only records that an invoice was raised
-- for it, or that the invoice was paid.
--
-- WHY THE GATE IS THE ACL AND NOT A CHECK IN THE BODY. For the closed beta the
-- invoice itself is produced OUT OF BAND by a human (design decision 5): building
-- invoice generation before a school has paid us anything is the expensive half and
-- the most-likely-wrong half. So the thing that says "this has been invoiced" is a
-- person with the service role, and the ACL is what says so. An admin-gated version
-- of this would let a school mark its own invoice paid, which is the one sentence
-- that makes the whole page worthless.
--
-- THREE STATES, FORWARD ONLY: placed -> invoiced -> paid. Overdue is not among them;
-- it is DERIVED at read time from invoiced_at plus payment_terms_days, because
-- nothing in this schema runs on a clock and a stored flag nobody flips reads "not
-- overdue" forever (list_organisation_seat_orders' header).
--
-- BACKWARDS IS REFUSED. Un-invoicing an order, or un-paying it, is not a correction
-- an operator makes on this row -- it is a credit note, which is a document that does
-- not exist yet. Silently allowing it would let the audit trail of what a school was
-- told disagree with what it was told.
--
-- IDEMPOTENT AT THE SAME STATE, and deliberately: re-marking an invoiced order as
-- invoiced is a replay, not an error, and it does NOT re-stamp invoiced_at -- a
-- re-stamp would move the due date and un-do an overdue that had already arrived,
-- which is the one thing a replay must never change.
--
-- AN UNKNOWN ID IS REFUSED, NOT SILENT, and that is the opposite of
-- withdraw_organisation_seat_change_request. That function is reachable by an admin,
-- so a raise would let anybody probe for the existence of another Organisation's
-- rows. This one is reachable only with the service role, which can already read
-- every row in the database, so there is nothing to leak -- and an operator who typed
-- an id wrong should be told, not left believing an invoice was recorded.
-- ---------------------------------------------------------------------------
create or replace function public.settle_organisation_seat_order(
    p_order_id       uuid,
    p_state          text,
    p_invoice_number text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org      uuid;
    v_current  text;
begin
    if p_state is null or p_state not in ('invoiced', 'paid') then
        raise exception 'settle_organisation_seat_order: state must be invoiced or paid, got %',
            coalesce(p_state, '<null>');
    end if;

    select r.organisation_id, r.state into v_org, v_current
      from public.organisation_seat_order r
     where r.id = p_order_id
       for update;

    if v_org is null then
        raise exception 'settle_organisation_seat_order: no order %', p_order_id;
    end if;

    -- Forward only. 'placed' -> 'invoiced' -> 'paid', and the same state twice is a
    -- replay rather than a mistake.
    if v_current = 'paid' and p_state = 'invoiced' then
        raise exception 'settle_organisation_seat_order: order % is already paid. Un-invoicing it is a credit note, not a state change.',
            p_order_id;
    end if;

    if p_state = 'invoiced' then
        update public.organisation_seat_order
           set state          = 'invoiced',
               -- COALESCE, NOT AN OVERWRITE. A replay must not move the due date and
               -- with it an overdue that has already arrived.
               invoiced_at    = coalesce(invoiced_at, now()),
               invoice_number = coalesce(p_invoice_number, invoice_number)
         where id = p_order_id;
    else
        update public.organisation_seat_order
           set state          = 'paid',
               -- An order paid without ever having been marked invoiced still needs
               -- an invoice instant, because the CHECK ties the two together and
               -- because "paid" with no invoice date is a half-state nobody has copy
               -- for. Stamping now() is the honest reading: it was invoiced and paid
               -- in one operator action.
               invoiced_at    = coalesce(invoiced_at, now()),
               paid_at        = coalesce(paid_at, now()),
               invoice_number = coalesce(p_invoice_number, invoice_number)
         where id = p_order_id;
    end if;

    -- THE INVOICE NUMBER GOES ON THE AUDIT ROW ITSELF, in the column A24 added against
    -- exactly this day with the comment "Null until billing. A basket seat-change request
    -- is an Order and will carry an invoice number when invoices exist." This is when it
    -- exists. A41 moved that column from organisation_audit_log onto audit_log with the
    -- rest of the merge; nothing about its meaning changed.
    --
    -- A41 also collapsed a pair here, and this one was ASYMMETRIC before it: the operator
    -- half carried the invoice number inside detail and the Organisation half carried it in
    -- the column. One row now carries it in the column, which is where a reader can filter
    -- on it, and the duplicate inside detail is dropped rather than kept as a second copy
    -- of a value the row already states.
    perform public._audit_append(
        null, 'organisation.seat_order_settled', 'organisation', v_org,
        jsonb_build_object('order_id', p_order_id, 'state', p_state),
        p_audience        => 'organisation',
        p_organisation_id => v_org,
        p_invoice_number  => p_invoice_number
    );
end;
$$;

comment on function public.settle_organisation_seat_order(uuid, text, text) is
    'The operator''s close-out of a seat order: it records that an invoice was raised, or that it was paid, AND IT MINTS AND RETIRES NOTHING -- the seats went live when the order was placed. Granted to NOBODY; the gate is the ACL, because for the closed beta the invoice is produced out of band by a human (design decision 5) and an admin-gated version would let a school mark its own invoice paid. Forward only: placed to invoiced to paid, with backwards refused because un-paying an order is a credit note and no such document exists. Idempotent at the same state and it does NOT re-stamp invoiced_at, since a re-stamp would move the due date and undo an overdue that had already arrived. An unknown id RAISES rather than passing quietly -- the opposite of withdraw_organisation_seat_change_request, and for a reason: that one is admin-reachable so a raise would let anybody probe another Organisation''s rows, while this is service-role only and an operator who mistyped an id must be told. Fills organisation_audit_log''s invoice_number, the column A24 added against exactly this day.';

revoke all on function public.settle_organisation_seat_order(uuid, text, text) from public, anon, authenticated;
