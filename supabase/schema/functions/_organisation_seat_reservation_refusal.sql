-- public._organisation_seat_reservation_refusal
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_seat_reservation_refusal(address, product)
--   -> NULL when a seat may be held for that address, otherwise the sentence saying
--      why it may not
--
-- WHY A SEAT IS SOMETIMES NOT HELD FOR SOMEBODY WHO HAS BEEN INVITED, IN ONE PLACE.
-- Both rules below were written inline in set_organisation_invitation_licence, which
-- was the only control that could reserve against an invitation. A28 gave
-- invite_organisation_members_by_email the same power, so the rules now have two
-- callers — and they must not drift, because a rule enforced at one door and not the
-- other is a seat taken out of the pool for an arrival that cannot take it, which is
-- exactly the pool leak the reservable seat exists to prevent.
--
-- IT RETURNS A SENTENCE RATHER THAN RAISING, and the two callers do different things
-- with it, which is the whole reason it is a value:
--
--   set_organisation_invitation_licence         raises it. An administrator pressed a
--                                               control that cannot do what it says.
--   invite_organisation_members_by_email        records it on the row and holds the
--                                               email. A four-hundred-line paste must
--                                               not roll back on one address, so every
--                                               per-address refusal there is a
--                                               returned row, never a raise.
--
-- RULE ONE — AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision
-- 2026-08-09; docs/data-model.md §7.8). If the person at this address already holds a
-- paid seat of this product, the reservation could never bind: accept_organisation_
-- invitation would hand it straight back and they would join seatless. Reserving it
-- anyway takes a seat OUT OF THE POOL for an arrival that cannot take it.
--
-- RULE TWO — A PAID PHOTOGRAPHER SEAT ALREADY INCLUDES STREAMING (A21). Holding a
-- streaming seat for somebody who holds photographer could never bind usefully
-- (0124 + sponsor_stream_seat refuse it), so it is refused at reservation time with
-- the A12 wording — sending and receiving rights, and never naming the other
-- Organisation (ADR-0055 §2.1, the same constraint assign_licence's refusal carries).
--
-- NO ACCOUNT BEHIND THE ADDRESS MEANS NOTHING TO CHECK, NOT A REFUSAL. A20 invites
-- bare addresses on purpose; the address is resolved with the same helper
-- invite_organisation_members_by_email uses, so the two agree about which addresses
-- name an account.
--
-- NO PRODUCT MEANS NOTHING TO REFUSE. Releasing a reservation, or minting an
-- invitation that promises no licence, has no seat to take and so has no rule to
-- break.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_seat_reservation_refusal(
    p_address text,
    p_product public.licence_product
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_account uuid;
begin
    if p_product is null or p_address is null then
        return null;
    end if;

    v_account := public._organisation_account_for_address(p_address);
    if v_account is null then
        return null;
    end if;

    if exists (select 1 from public.licence l
                where l.assignee_id = v_account
                  and l.kind        = 'paid'
                  and l.product     = p_product) then
        return format(
            'the person at that address already holds a %s licence, so a second seat cannot be held for them',
            p_product);
    end if;

    if p_product = 'streaming'
       and exists (select 1 from public.licence l
                    where l.assignee_id = v_account
                      and l.kind        = 'paid'
                      and l.product     = 'photographer') then
        return 'the person at that address already holds sending and receiving rights, so a streaming seat cannot be held for them';
    end if;

    return null;
end;
$$;

comment on function public._organisation_seat_reservation_refusal(text, public.licence_product) is
    'A28 — the ONE place the two reasons a seat may not be held for an invited address are written down: they already hold a PAID licence of that product (docs/data-model.md §7.8), or they hold photographer and streaming was offered (A21 - photographer includes streaming). Returns the sentence, or NULL when the reservation may go ahead. Returns a value rather than raising because its two callers need different things from it: set_organisation_invitation_licence raises it at an administrator who pressed a control, while invite_organisation_members_by_email records it on the row and holds that one invitation''s email, because a four-hundred-line paste must never roll back on one address. Never names the other Organisation (ADR-0055 §2.1). No account behind the address, or no product, means nothing to check - not a refusal. Internal: granted to nobody.';

revoke all on function public._organisation_seat_reservation_refusal(text, public.licence_product) from public, anon, authenticated;
