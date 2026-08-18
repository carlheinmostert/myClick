-- public.place_organisation_seat_order
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- place_organisation_seat_order(organisation,
--                               photographer_seats, streaming_seats,
--                               expected_photographer_owned, expected_streaming_owned,
--                               flow_pack_topup_gb, note) -> the order id
--
-- THE LICENCES PAGE'S BUTTON. IT PROVISIONS, AND IT INVOICES AFTERWARDS.
--
-- Seats are live the moment this returns. There is no payment step, no receipt and no
-- hold; the invoice follows out of band and is payable on terms. That is a change of
-- trust model and not merely a change of copy, so it is set out in full in migration
-- 0129's header and summarised here: schools do not pay by card. They pay on invoice,
-- through a finance office, on a cycle we cannot speed up. An administrator who adds
-- a Photographer seat on Friday because a teacher is shooting the gala on Monday
-- cannot wait for Thursday's payment batch, and making them wait is a latency the
-- customer experiences as the product being broken
-- (docs/organisation-licences-page-design.md §5).
--
-- WHAT THIS REPLACES, AND WHY THE COPY AND THE CODE HAD TO SHIP TOGETHER.
-- request_organisation_seat_change records an intention and mints nothing, and its
-- header used to instruct the console to read "Request these changes" and never Buy,
-- Pay, Purchase or Checkout -- because a button that says Buy over a function that
-- records an intention is a lie told to somebody spending money. That instruction was
-- exactly right for that function and is what made this one necessary: the new copy
-- ("Update licences. Seats go live at once.") could not ship over the old function
-- without becoming precisely the lie the comment named. So the provisioning arrived
-- in the same commit as the words.
--
-- IT DOES NOT AND MUST NOT GRANT sync_organisation_subscription. That function's ACL
-- is untouched. Its own header explains why it is granted to nobody -- it "VERIFIES NO
-- RECEIPT", takes an external reference on the caller's word, and would let any
-- signed-in person who can create an Organisation mint themselves unlimited seats
-- straight over PostgREST. What is safe here and unsafe there is that this function
-- mints against an ORDER: a durable, immutable, priced row naming who placed it, at
-- what rates, and what it left the school committed to a month. Seats and a record of
-- what is owed for them arrive in one transaction or neither does.
--
-- ---------------------------------------------------------------------------
-- IT PROVISIONS ORGANISATION-SCOPED, NOT SUBSCRIPTION-SCOPED
-- ---------------------------------------------------------------------------
-- sync_organisation_subscription counts and reconciles the seats of ONE SUBSCRIPTION.
-- Every read behind this page -- get_organisation_dashboard, get_organisation_billing,
-- list_organisation_member_rows -- counts `where l.organisation_id = ...`, across
-- every subscription. So "8 seats" on the screen and "8 seats" on that function are
-- not guaranteed to be the same eight, and an order that provisioned by the second
-- definition while the page displayed the first would eventually retire a seat the
-- administrator could see and did not mean to touch. This function therefore counts
-- and reconciles exactly what the page counts.
--
-- THE FUNDING SUBSCRIPTION, AND THE ONE CASE THAT RAISES. A paid licence must name a
-- subscription (licence_paid_has_subscription, 0004), so minting needs one. If the
-- Organisation has exactly one, it is used; if it has none, one is created. If it has
-- MORE THAN ONE, this raises rather than guessing -- picking one and moving its
-- paid_seat_count while seats hang off another is the sort of quiet wrongness that
-- shows up months later on an invoice nobody can reconcile. No silent fallback.
--
-- ---------------------------------------------------------------------------
-- THE CONCURRENCY GUARD IS REQUIRED, NOT OPTIONAL
-- ---------------------------------------------------------------------------
-- The seat figures are ABSOLUTE TARGETS -- 0115's reasoning, kept: a delta recorded
-- against a moving inventory goes stale, and an operator reading the row a week later
-- could not tell what it meant. The design document names the consequence and left it
-- open (§12 question 4): an order placed from a stale page overwrites whatever
-- happened in between.
--
-- While the button merely RECORDED a request that was worth an open question. Now the
-- same absolute target PROVISIONS IMMEDIATELY and the order is IMMUTABLE, so a stale
-- page silently retires seats a colleague bought ten minutes ago and there is nothing
-- to withdraw afterwards. So the caller must send the counts the page was showing,
-- and this refuses -- loudly, with errcode 40001, which the console already
-- understands as "nothing was written, read again and retry" -- if the inventory
-- moved underneath it.
--
-- THEY HAVE NO DEFAULT ON PURPOSE. A caller that could omit them is a caller that can
-- overwrite blind, and a required argument is the only version of this guard that
-- cannot be forgotten by the next screen that calls this.
--
-- ---------------------------------------------------------------------------
-- THE FLOOR, THE LOCK AND THE PACK
-- ---------------------------------------------------------------------------
-- THE FLOOR IS SEATS OUT OF THE POOL, NOT SEATS ASSIGNED (0117). A seat HELD for
-- somebody who has been invited is out of the pool exactly as an assigned one is, so
-- it raises the floor too -- otherwise an order could retire a reservation and the
-- invitee would arrive to a seat that no longer exists. _seat_is_spare is the ONE
-- definition of "still in the pool", so this floor and the surplus pick can never
-- drift apart. Choosing WHOSE seat to take away is not a stepper's decision, and the
-- refusal names the number so the administrator knows where to go.
--
-- THE ORGANISATION ROW IS LOCKED FIRST, THEN ITS SEATS, in the order the hierarchy
-- names and the same order sync_organisation_subscription uses. Unlocked, an
-- assignment committing between the count and the surplus DELETE would make the
-- delete under-run: fewer rows removed than the order says were removed, with the
-- order row already written. The DELETE checks its own row count anyway, which is
-- what makes that failure LOUD rather than silent if the lock is ever removed,
-- reordered or defeated by a path nobody anticipated.
--
-- THE PACK IS CREDITED IN THE SAME TRANSACTION, through credit_organisation_flow_pack
-- rather than by touching organisation_flow_pack here. That function is the ONLY
-- writer of the pack and carries the settle-and-re-anchor arithmetic that decides how
-- much a school got for its money; a second writer would be a second answer. It also
-- lifts any paused photographer the new headroom reaches, and appends the audit row
-- the top-up history is read from.
--
-- ANY OPEN SEAT-CHANGE REQUEST IS SUPERSEDED. A school that asked for seats under the
-- old framing and then bought them must not be left with the console still saying "we
-- have not come back to you yet" about the thing it is now holding.
--
-- security definer, empty search_path, admin-gated by RAISING rather than by
-- returning nothing -- this is a write, and a write that silently does nothing is the
-- worst answer available.
-- ---------------------------------------------------------------------------
create or replace function public.place_organisation_seat_order(
    p_organisation_id                   uuid,
    p_photographer_seats                integer,
    p_streaming_seats                   integer,
    p_expected_photographer_seats_owned integer,
    p_expected_streaming_seats_owned    integer,
    p_flow_pack_topup_gb                numeric default 0,
    p_note                              text    default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_topup       numeric := coalesce(p_flow_pack_topup_gb, 0);
    v_p_owned     integer;
    v_s_owned     integer;
    v_p_out       integer;
    v_s_out       integer;
    v_sub_count   integer;
    v_sub_id      uuid;
    v_have        integer;
    v_deleted     integer;
    v_product     public.licence_product;
    v_want        integer;
    q             record;
    v_order_id    uuid;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'place_organisation_seat_order: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_photographer_seats is null or p_streaming_seats is null then
        raise exception 'place_organisation_seat_order: both seat counts must be given as totals, not left null';
    end if;
    if p_photographer_seats < 0 or p_streaming_seats < 0 then
        raise exception 'place_organisation_seat_order: a seat count cannot be negative';
    end if;
    if v_topup < 0 then
        raise exception 'place_organisation_seat_order: a Flow pack top-up cannot be negative. A pack rolls over and cannot be reduced.';
    end if;
    -- THE GUARD IS NOT SKIPPABLE. Nulls here would mean "provision blind", which is
    -- the exact act this argument exists to prevent.
    if p_expected_photographer_seats_owned is null or p_expected_streaming_seats_owned is null then
        raise exception 'place_organisation_seat_order: an order must carry the seat counts the page was showing, so a stale page cannot retire seats somebody else has just bought';
    end if;

    -- LOCK ORDER STEP 1 -- ORGANISATION. Serialises this against the governance trio,
    -- against remove_organisation_member's seat sweep and against a second order, so
    -- the counts below cannot move under the checks.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    -- LOCK ORDER STEP 2 -- LICENCE. Every one of this Organisation's seats, in a
    -- stable id order so two orders can never take them in opposite orders, held from
    -- before the count until the transaction ends.
    perform 1 from public.licence l
      where l.organisation_id = p_organisation_id
      order by l.id
        for update;

    -- WHAT IS OWNED, AND WHAT IS OUT OF THE POOL. Organisation-scoped, exactly as
    -- every read behind the page is.
    select count(*) filter (where l.product = 'photographer'),
           count(*) filter (where l.product = 'streaming'),
           count(*) filter (where l.product = 'photographer'
                              and not public._seat_is_spare(l.assignee_id, l.held_for_invitation_id)),
           count(*) filter (where l.product = 'streaming'
                              and not public._seat_is_spare(l.assignee_id, l.held_for_invitation_id))
      into v_p_owned, v_s_owned, v_p_out, v_s_out
      from public.licence l
     where l.organisation_id = p_organisation_id;

    -- THE CONCURRENCY GUARD. 40001 is a serialisation failure and the console already
    -- reads it as "nothing was written, read again and try again", which is exactly
    -- the remedy: re-read the page and re-decide against what is actually there.
    if v_p_owned <> p_expected_photographer_seats_owned
       or v_s_owned <> p_expected_streaming_seats_owned then
        raise exception 'place_organisation_seat_order: this Organisation now holds % photographer and % streaming seats, not the % and % this page was showing. Somebody changed the licensing while you were deciding. Nothing has been ordered — the page will refresh, and you can look again.',
            v_p_owned, v_s_owned,
            p_expected_photographer_seats_owned, p_expected_streaming_seats_owned
            using errcode = '40001';
    end if;

    -- THE FLOOR IS SEATS OUT OF THE POOL, NOT SEATS ASSIGNED (0117).
    if p_photographer_seats < v_p_out then
        raise exception 'place_organisation_seat_order: % photographer seats are handed out or held for somebody who has been invited, so an order cannot leave you with fewer than %. Take a seat back from somebody first, or cancel a reservation.',
            v_p_out, v_p_out;
    end if;
    if p_streaming_seats < v_s_out then
        raise exception 'place_organisation_seat_order: % streaming seats are handed out or held for somebody who has been invited, so an order cannot leave you with fewer than %. Take a seat back from somebody first, or cancel a reservation.',
            v_s_out, v_s_out;
    end if;

    -- AN ORDER THAT BUYS NOTHING IS NOT AN ORDER. The console disables its button
    -- until something has changed; this is what stops a direct caller writing a row
    -- that means nothing and an audit entry that says nothing happened.
    if p_photographer_seats = v_p_owned
       and p_streaming_seats = v_s_owned
       and v_topup = 0 then
        raise exception 'place_organisation_seat_order: nothing on this order changes anything. Adjust the seats or add a Flow pack first.';
    end if;

    -- THE FUNDING SUBSCRIPTION. A paid licence must name one.
    select count(*)::integer into v_sub_count
      from public.subscription s where s.organisation_id = p_organisation_id;

    if v_sub_count > 1 then
        raise exception 'place_organisation_seat_order: this Organisation''s seats are funded by % subscriptions, and an order cannot decide which one to change. Talk to us before ordering.',
            v_sub_count;
    elsif v_sub_count = 1 then
        select s.id into v_sub_id
          from public.subscription s where s.organisation_id = p_organisation_id;
    else
        -- The first order a school ever places. A deterministic external_ref keyed on
        -- the Organisation, so a replay finds the same row rather than minting a
        -- second one and splitting the inventory in half.
        insert into public.subscription
            (organisation_id, owner_id, provider, external_ref, paid_seat_count, tier)
        values
            (p_organisation_id, null, 'web', 'org-order:' || p_organisation_id::text,
             p_photographer_seats + p_streaming_seats, 'org')
        returning id into v_sub_id;
    end if;

    -- MINT AND RETIRE, PER PRODUCT, ORGANISATION-SCOPED.
    foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
    loop
        v_want := case when v_product = 'photographer'
                       then p_photographer_seats else p_streaming_seats end;
        v_have := case when v_product = 'photographer' then v_p_owned else v_s_owned end;

        if v_have < v_want then
            insert into public.licence
                (kind, owner_id, organisation_id, assignee_id, subscription_id, product)
            select 'paid', null, p_organisation_id, null, v_sub_id, v_product
              from generate_series(1, v_want - v_have);
        elsif v_have > v_want then
            -- ONLY SPARE SEATS ARE EVER RETIRED, and spare is _seat_is_spare's
            -- definition: unassigned AND not held for a LIVE invitation. Deleting a
            -- held seat succeeds -- it just eats the wrong row -- so the row-count
            -- check below would not catch it and the invitee would arrive to a seat
            -- that no longer exists. The floor above is what makes the spare surplus
            -- large enough; this predicate is what makes it the right rows.
            delete from public.licence
             where id in (
                 select l.id from public.licence l
                  where l.organisation_id = p_organisation_id
                    and l.product = v_product
                    and public._seat_is_spare(l.assignee_id, l.held_for_invitation_id)
                  limit v_have - v_want
             );
            get diagnostics v_deleted = row_count;
            if v_deleted <> v_have - v_want then
                raise exception 'place_organisation_seat_order: could not retire % surplus % seats (only % were spare); a seat was taken concurrently — nothing has been ordered, try again',
                    v_have - v_want, v_product, v_deleted
                    using errcode = '40001';
            end if;
        end if;
    end loop;

    -- Keep the subscription's own count honest. It is not what any read behind this
    -- page counts, but a figure that silently disagrees with the seats hanging off it
    -- is a figure an operator will one day believe.
    update public.subscription
       set paid_seat_count = p_photographer_seats + p_streaming_seats
     where id = v_sub_id;

    -- WHAT THIS WAS QUOTED AT. Computed AFTER the provisioning above, on the counts
    -- the Organisation now holds, by the one function that works money out. Nothing
    -- the browser posted reaches this.
    select * into q
      from public._quote_organisation_seat_money(
               p_organisation_id, p_photographer_seats, p_streaming_seats, v_topup);
    -- `not found` rather than `q is null`: a record variable tests null only when
    -- EVERY field is null, which would silently accept a half-populated row.
    if not found then
        raise exception 'place_organisation_seat_order: could not price this order for organisation %', p_organisation_id;
    end if;

    -- THE PACK, THROUGH ITS ONE WRITER. It settles the old pack, re-anchors the
    -- runway, lifts whoever the new headroom reaches back out of pause, and writes
    -- the audit row the top-up history is read from.
    if v_topup > 0 then
        perform public.credit_organisation_flow_pack(p_organisation_id, v_topup);
    end if;

    insert into public.organisation_seat_order (
        organisation_id, placed_by,
        photographer_seats_before, streaming_seats_before,
        photographer_seats_after,  streaming_seats_after,
        flow_pack_topup_gb,
        currency, vat_treatment, vat_rate_percent, discount_percent,
        photographer_unit_ex_vat, streaming_unit_ex_vat, flow_gb_unit_ex_vat,
        monthly_subtotal_ex_vat, monthly_discount_ex_vat, monthly_net_ex_vat,
        monthly_vat_amount, monthly_total_incl_vat,
        pack_subtotal_ex_vat, pack_vat_amount, pack_total_incl_vat,
        soft_cap_amount_incl_vat, exceeds_soft_cap,
        note
    ) values (
        p_organisation_id, auth.uid(),
        v_p_owned, v_s_owned,
        p_photographer_seats, p_streaming_seats,
        v_topup,
        q.currency, q.vat_treatment, q.vat_rate_percent, q.discount_percent,
        q.photographer_unit_ex_vat, q.streaming_unit_ex_vat, q.flow_gb_unit_ex_vat,
        q.monthly_subtotal_ex_vat, q.monthly_discount_ex_vat, q.monthly_net_ex_vat,
        q.monthly_vat_amount, q.monthly_total_incl_vat,
        q.pack_subtotal_ex_vat, q.pack_vat_amount, q.pack_total_incl_vat,
        q.soft_cap_amount_incl_vat, q.exceeds_soft_cap,
        p_note
    )
    returning id into v_order_id;

    -- A school that asked under the old framing and has now bought must not be left
    -- with the console still saying "we have not come back to you yet".
    update public.organisation_seat_change_request
       set state        = 'withdrawn',
           settled_at   = now(),
           settled_note = 'superseded by an order'
     where organisation_id = p_organisation_id
       and state = 'open';

    -- A41: ONE row, and this pair was ASYMMETRIC, so the collapse had a choice to make.
    -- The operator half carried the BEFORE counts; the Organisation half did not. The
    -- surviving row carries them, because they are the school's own inventory a moment
    -- before its own order and reading "eight photographer seats became twelve" is the
    -- whole point of auditing a target-count order — an order that states only the target
    -- cannot be checked against what it replaced. Nothing withheld from a Seat-Admin was
    -- withheld for a privacy reason; the asymmetry was an artefact of writing the same
    -- event twice by hand.
    --
    -- invoice_number is null and stays null on this row. _audit_append takes it at INSERT
    -- and the log is append-only, so an invoice raised later arrives on a LATER row --
    -- settle_organisation_seat_order's -- rather than being back-filled onto this one.
    perform public._audit_append(
        null, 'organisation.seat_order_placed', 'organisation', p_organisation_id,
        jsonb_build_object('order_id', v_order_id,
                           'photographer_seats_before', v_p_owned,
                           'streaming_seats_before', v_s_owned,
                           'photographer_seats_after', p_photographer_seats,
                           'streaming_seats_after', p_streaming_seats,
                           'flow_pack_topup_gb', v_topup,
                           'monthly_total_incl_vat', q.monthly_total_incl_vat),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );

    -- THE SOFT CAP IS AN ALERT, NOT A BRAKE. The order above has already provisioned;
    -- this is the row an operator finds. It is a SEPARATE action rather than a field
    -- on the one above, so a query for "which schools crossed the cap" is a filter on
    -- action rather than a search inside a jsonb blob.
    if q.exceeds_soft_cap then
        -- A41: one log, one row. Same detail as the pair it replaces.
        perform public._audit_append(
            null, 'organisation.seat_order_over_soft_cap', 'organisation', p_organisation_id,
            jsonb_build_object('order_id', v_order_id,
                               'monthly_total_incl_vat', q.monthly_total_incl_vat,
                               'soft_cap_amount_incl_vat', q.soft_cap_amount_incl_vat),
            p_audience => 'organisation', p_organisation_id => p_organisation_id
        );
    end if;

    return v_order_id;
end;
$$;

comment on function public.place_organisation_seat_order(uuid, integer, integer, integer, integer, numeric, text) is
    'THE LICENCES PAGE''S BUTTON: it PROVISIONS the seats and records an order to be invoiced on terms. Seats are live the moment it returns -- a change of trust model from receipt-verified to credit-extended, because schools pay on invoice through a finance office on a cycle we cannot speed up, and a teacher shooting Monday''s gala cannot wait for Thursday''s batch (design §5). It does NOT grant sync_organisation_subscription, whose ACL is untouched: what is safe here and unsafe there is that this mints against a durable, immutable, priced ORDER naming who placed it and at what rates, so seats and a record of what is owed for them arrive in one transaction or neither does. It provisions ORGANISATION-scoped, not subscription-scoped, because every read behind the page counts organisation-scoped and an order that reconciled the other definition would eventually retire a seat the administrator could see and did not mean to touch; an Organisation funded by more than one subscription RAISES rather than guessing which to change. THE CONCURRENCY GUARD IS REQUIRED AND HAS NO DEFAULT: the caller sends the counts the page was showing and this refuses with 40001 if the inventory moved, because an absolute target that now provisions immediately and cannot be withdrawn would otherwise let a stale page silently retire seats a colleague just bought. The floor is seats OUT OF THE POOL (0117) -- assigned or held for somebody invited -- and it raises naming the number. Locks the organisation row and then its seats; only SPARE seats are retired and the DELETE checks its own row count. A Flow pack goes through credit_organisation_flow_pack, the one writer of the pack. The soft cap is an ALERT, not a brake: an over-cap order still provisions and appends its own audit action for an operator to find.';

revoke execute on function public.place_organisation_seat_order(uuid, integer, integer, integer, integer, numeric, text) from public, anon;
grant  execute on function public.place_organisation_seat_order(uuid, integer, integer, integer, integer, numeric, text)  to authenticated;
