-- public.propose_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0007_clicks_membership_optin.sql.
-- True-latest definition taken from 0007_clicks_membership_optin.sql.

-- ---------------------------------------------------------------------------
-- propose_capture(click_id, account_id, licence_offer?)  [2]
--   Proposes the photographer role — the billing moment (§7.4). Admin-gated.
--   If a licence is offered, it is assigned to the target (the assign half of
--   the bundle). The proposal does NOT flip can_capture on; accept_capture does,
--   and only after the licence rule is satisfied. v1 records the proposal as a
--   validated precondition (no pending-capture column in 2a) plus the optional
--   licence assignment. The target must be a member of the Click.
--
--   ADR-0055 adds the two numbered things below to the bundled assignment. The
--   2026-08-06 founder decision adds the unnumbered third block after them.
--   Nothing else here changes.
--
--   1. A STREAMING SEAT CANNOT BE OFFERED AS A CAPTURE LICENCE. Before the
--      product axis existed every paid seat was a capture seat, so there was
--      nothing to check. Now there is: offering a receive-only R49 seat as the
--      licence half of a photographer proposal is meaningless — accept_capture
--      would refuse it anyway once _licence_applies_to_click requires
--      product = 'photographer' — and silently assigning it burns a seat the
--      organisation is paying to give a parent. Fail loud instead.
--
--   2. THE ENTITLEMENT FOLLOWS THE SEAT. This is one of the eight writers of
--      licence.assignee_id, and it was the one most easily missed: it does not
--      look like a seat function, and the assignment is a three-line side effect
--      of an offer. Its only seat gate is is_licence_owner, which ADR-0055 widens
--      to admit organisation admins. So it locks the offered seat, captures the
--      previous assignee and calls the shared release helper when the assignee
--      actually changes, exactly as assign_licence and transfer_licence do.
--
--      With guard 1 in place the helper is a no-op on every offer this function
--      can now accept — it returns 0 for a photographer seat. That is deliberate
--      defence in depth, not dead weight: it is what keeps this path correct if
--      a third product is ever added, or if guard 1 is ever loosened, and it is
--      what stops the function drifting away from the other five callers.
--
--   AND THE OCCUPIED SLOT WINS HERE TOO (founder decision, 2026-08-06). The
--   decision was taken about assign_licence, and it applies verbatim to this
--   function for one decisive reason: THE BUNDLED OFFER IS THE SAME WRITE. It takes
--   the same lock on the same column and then, before this change, ran the same
--   unconditional UPDATE, so two admins offering the same seat to two different
--   members both got `void` back and only one was telling the truth. Worse, leaving
--   it open would have made the guard on assign_licence cosmetic: an admin who
--   wanted to clobber an occupied seat needed only to call this RPC instead. A
--   refusal that a second RPC defeats is not a refusal.
--
--   So: offering an UNASSIGNED seat is unchanged, offering a seat the target
--   ALREADY holds is still an idempotent no-op, and offering a seat somebody ELSE
--   holds now raises and points at transfer_licence. Moving a staffer's seat to a
--   new photographer is two deliberate calls — transfer_licence, then this one
--   without an offer — rather than one call that silently unseats a colleague.
--
--   A PLAIN raise, not sqlstate 40001: the loser must not auto-retry. See the
--   corresponding block in assign_licence.
-- ---------------------------------------------------------------------------
create or replace function public.propose_capture(
    p_click_id   uuid,
    p_account_id uuid,
    p_licence_offer uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_product  public.licence_product;
    v_kind     public.licence_kind;
    v_org      uuid;
    v_previous uuid;
    v_held     uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'propose_capture: caller is not an admin of %', p_click_id;
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = p_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'propose_capture: target % is not a member of %', p_account_id, p_click_id;
    end if;

    -- Optional bundled licence assignment (assign half). Owner-gated via the
    -- licence's owner; the proposing admin must own the offered seat.
    if p_licence_offer is not null then
        if not public.is_licence_owner(p_licence_offer) then
            raise exception 'propose_capture: caller does not own offered licence %', p_licence_offer;
        end if;

        -- Lock order: LICENCE, then STREAM_ENTITLEMENT inside the helper. The row
        -- is locked by the same statement that reads assignee_id, so the previous
        -- assignee handed to the helper is the one this offer actually displaced.
        select l.product, l.kind, l.organisation_id, l.assignee_id, l.held_for_invitation_id
          into v_product, v_kind, v_org, v_previous, v_held
          from public.licence l
         where l.id = p_licence_offer
           for update;

        if v_product = 'streaming' then
            raise exception 'propose_capture: offered licence % is a streaming seat and confers no capture right; offer a photographer seat', p_licence_offer;
        end if;

        -- THE OCCUPIED SLOT WINS (founder decision, 2026-08-06). The same guard
        -- assign_licence carries, on the same column, for the same reason: the
        -- lock above makes this read authoritative, and this is what stops the
        -- second concurrent offer overwriting the first while both callers are
        -- told it worked. Without it here, the guard over there is defeated by
        -- calling this RPC instead.
        if v_previous is not null and v_previous <> p_account_id then
            raise exception 'propose_capture: offered licence % is already assigned to another account; use transfer_licence to move it deliberately', p_licence_offer;
        end if;

        -- AND A SEAT HELD FOR A LIVE INVITATION IS REFUSED (0117), for the reason
        -- the guard above exists: without it here, the defence in assign_licence is
        -- defeated by calling this RPC instead. An organisation admin is a licence
        -- owner (is_licence_owner), so an organisation seat -- the only kind that
        -- can carry a reservation -- is reachable through this offer. A LAPSED
        -- reservation is not defended, and its dead pointer is cleared below.
        if v_held is not null and public._organisation_invitation_is_live(v_held) then
            raise exception 'propose_capture: offered licence % is being held for somebody who has been invited but has not joined yet; release that reservation first', p_licence_offer
                using errcode = 'insufficient_privilege';
        end if;

        -- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision
        -- 2026-08-09; docs/data-model.md §7.8), here for the reason the two guards
        -- above are here: without it, the refusal in assign_licence is defeated by
        -- offering the seat through this RPC instead. 0119's partial unique index
        -- would catch it either way, as a 23505 naming an index; this is the sentence
        -- in front of it, and it never names the other Organisation.
        --
        -- Offering a seat the target ALREADY holds stays an idempotent no-op, which
        -- `l.id <> p_licence_offer` is what preserves.
        if v_kind = 'paid'
           and exists (select 1 from public.licence l
                        where l.assignee_id = p_account_id
                          and l.kind        = 'paid'
                          and l.product     = v_product
                          and l.id         <> p_licence_offer) then
            raise exception 'propose_capture: account % already holds a % licence, so the offered seat cannot be assigned to them',
                p_account_id, v_product
                using errcode = 'insufficient_privilege';
        end if;

        -- A21: an Organisation photographer seat includes streaming. Drop
        -- Organisation streaming seats before the assign so 0124's index is not
        -- the first thing the caller sees. Personal photographer seats are outside
        -- that rule (Organisation seats only).
        if v_org is not null and v_kind = 'paid' and v_product = 'photographer' then
            perform public._drop_organisation_streaming_for_photographer(p_account_id);
        end if;

        -- held_for_invitation_id is nulled in the SAME statement that sets the
        -- assignee: licence_assignee_or_reservation (0117) forbids both being set,
        -- so offering a seat whose reservation has lapsed would otherwise throw a
        -- constraint violation instead of working.
        update public.licence
           set assignee_id            = p_account_id,
               held_for_invitation_id = null
         where id = p_licence_offer;

        if v_previous is distinct from p_account_id then
            perform public._release_sponsored_receive(p_licence_offer, v_previous);
        end if;
    end if;

    -- Proposal intent recorded; accept_capture flips can_capture after the
    -- licence rule check. (No durable pending-capture column in 2a.)
    return;
end;
$$;

comment on function public.propose_capture(uuid, uuid, uuid) is
    'data-model.md §7.4 [2] / ADR-0055 — proposes the photographer role (billing moment); optionally assigns a licence seat. is_admin-gated. Refuses a streaming seat as the offered licence. REFUSES an offered seat already assigned to a DIFFERENT account (founder decision, 2026-08-06), the same guard assign_licence carries and for the same reason — without it here, that guard is defeated by offering the seat through this RPC instead; offering a seat the target already holds stays an idempotent no-op, and deliberately moving an occupied seat is transfer_licence''s job. ALSO REFUSES an offer to somebody who already holds a PAID seat of that product (founder decision 2026-08-09, docs/data-model.md §7.8), for the same defeat-the-other-guard reason, worded so it never names the other Organisation. Still routes through the shared release helper when the assignee changes, which the refusal reduces to defence in depth.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.propose_capture(uuid, uuid, uuid)            from public, anon;
grant execute on function public.propose_capture(uuid, uuid, uuid)             to authenticated;
