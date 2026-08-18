-- public.assign_licence
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0010_licences_billing.sql.
-- True-latest definition taken from 0010_licences_billing.sql.

-- ---------------------------------------------------------------------------
-- assign_licence(licence_id, assignee_account_id)
--   Assigns a seat (§7.8; usually bundled into propose_capture's offer).
--   Owner-gated. Sets assignee_id. Idempotent. The two-sided accept half is
--   accept_licence. The target account must exist.
--
--   ADR-0055 adds the three things numbered below. The 2026-08-06 founder decision
--   adds the unnumbered fourth block after them. Nothing else here changes.
--
--   1. AN ORGANISATION STREAMING SEAT CANNOT BE HANDED OUT THROUGH THIS FUNCTION,
--      for the reason spelled out in transfer_licence: this function writes
--      licence.assignee_id and nothing else, so it would produce a billed seat
--      that funds no entitlement, which D4 then refuses to let the organisation
--      cancel and which nothing anywhere reconciles. sponsor_stream_seat assigns
--      the seat and lights the entitlement in one call and is the only path that
--      may assign one.
--
--   2. THE ORGANISATION ARM REQUIRES AN ACTIVE ORGANISATION MEMBERSHIP (founder
--      decision D8, 2026-07-28). An organisation seat only ever reaches somebody
--      the organisation has actually admitted, which is what makes D1's removal
--      sweep an invariant rather than a one-shot: a removed member cannot be
--      re-seated until an admin invites them back in by name (A29: removal deletes
--      the membership row, so "back in" is an ordinary invitation). THE PERSONAL ARM IS
--      UNTOUCHED — a personally-owned or free_personal seat has organisation_id
--      null, so this branch cannot fire and that path behaves exactly as before.
--
--      THAT GUARD TAKES THE ORGANISATION LOCK, AND ONLY ON THIS ARM. It reads
--      organisation_membership and then writes licence.assignee_id — rows read are
--      not rows written — while remove_organisation_member, the function that
--      changes the answer, locks the organisation row and then only the seats
--      ALREADY assigned to the account it removes. An unassigned seat is outside
--      that lock set, so without this level the two lock sets are disjoint and a
--      removed staffer can be handed a capture seat concurrently with their own
--      removal: a seat that keeps contributing 200 GB to the organisation's Flow
--      bundle and keeps redirecting their publishes onto its pool. The PERSONAL arm
--      takes no organisation lock at all, because there is no organisation to lock.
--
--   3. THE ENTITLEMENT FOLLOWS THE SEAT. The shared release helper is called
--      whenever the assignee actually changes. With the refusal below in place the
--      only change this function can now make is null -> somebody, so the helper
--      returns 0 on its first line every time it is reached. That is deliberate
--      defence in depth and not dead weight, exactly as in transfer_licence and
--      propose_capture: it keeps this path correct if the refusal is ever loosened
--      or a third product is added, and it keeps the six-caller enumeration in
--      _release_sponsored_receive true rather than making this function the one
--      seat writer that quietly stopped participating.
--
--   AND AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision,
--   2026-08-09; docs/data-model.md §7.8). A second photographer seat, or a second
--   streaming seat, from any combination of Organisations, is refused. The refusal
--   here is the readable half; 0119's partial unique index is the enforcement, and
--   §7.8 asks for both because a rule living in a function body is one a second write
--   path walks around. The message never names the other Organisation.
--
--   AND THE OCCUPIED SLOT WINS (founder decision, 2026-08-06). This function can no
--   longer re-point a seat somebody else already holds.
--
--   The lock below was already right and the two callers already serialised. That
--   was never the whole guarantee. Admin B blocks on admin A, wakes, re-reads that
--   A's assignee now holds the seat — and, with no guard between the re-read and
--   the UPDATE, overwrote them anyway. Both admins got `void` back. Only one of
--   them was telling the truth, and nothing anywhere reconciles the other: no read
--   RPC reports who a seat was taken from, and the displaced staffer simply stops
--   resolving onto the organisation's Flow pool one afternoon.
--
--   sponsor_stream_seat has refused this since the day it was written, on the SAME
--   table and the SAME column, and its header is explicit that its lock "is part of
--   the guarantee rather than a performance detail" precisely because the refusal
--   rests on it. assign_licence copied the lock and not the refusal. Migration 0085
--   settled the house resolution on account.identity_public_key: the occupied slot
--   wins by default, and deliberate takeover moves to a separately-named function.
--   Here that function is transfer_licence, whose whole job is re-pointing and
--   which is deliberately left unguarded.
--
--   Re-assigning to the SAME account stays an idempotent no-op, because idempotence
--   is what accept_licence's two-sided flow and every retrying client depend on.
--
--   AND SINCE 0117 A HELD SEAT IS DEFENDED THE SAME WAY. A seat reserved for a live
--   invitation is refused here exactly as an occupied one is: it has been allocated
--   to a named person who has not arrived yet, and handing it to somebody else is
--   the same displacement one step earlier. A LAPSED reservation is not defended —
--   the seat is spare again by _seat_is_spare — and the assigning UPDATE nulls the
--   dead pointer, which it must, or licence_assignee_or_reservation refuses the
--   write.
--
--   THE REFUSAL IS A PLAIN raise, NOT sqlstate 40001. republish_stream_blob uses
--   40001 because its caller is meant to re-read and try again automatically. The
--   opposite is wanted here: the loser must NOT retry. A machine that auto-retries
--   this call is a machine reassigning a seat over a human's decision about who
--   holds it, which is the failure in a quieter costume.
--
--   Lock order: ORGANISATION (organisation arm only), then LICENCE, then
--   STREAM_ENTITLEMENT inside the helper. The seat is read twice for the same
--   reason sponsor_stream_seat reads it twice: the organisation to lock is named by
--   the seat, so a plain read resolves it, the organisation lock is taken, and only
--   then is the seat re-read 'for update' in the same statement that reads
--   assignee_id. The unlocked pre-read is safe because licence.organisation_id is
--   immutable once minted, and the locked re-read is the one every guard below
--   uses, so nothing downstream depends on the pre-read's value.
-- ---------------------------------------------------------------------------
create or replace function public.assign_licence(
    p_licence_id          uuid,
    p_assignee_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
    v_org      uuid;
    v_product  public.licence_product;
    v_kind     public.licence_kind;
    v_held     uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'assign_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_assignee_account_id and a.closed_at is null) then
        raise exception 'assign_licence: assignee account % does not exist', p_assignee_account_id;
    end if;

    -- PHASE 1 — resolve whether this is an organisation seat at all, with a PLAIN
    -- read. Only the organisation arm needs the organisation lock; taking one here
    -- for a personal seat would put a lock on a path that has no organisation.
    select l.organisation_id into v_org
      from public.licence l
     where l.id = p_licence_id;

    if v_org is not null then
        -- LOCK ORDER STEP 1 — ORGANISATION, for the D8 guard below. Serialises this
        -- call against remove_organisation_member, whose sweep does not lock an
        -- unassigned seat and so shares no row with this one otherwise.
        perform 1 from public.organisation o
          where o.id = v_org
            for update;
    end if;

    -- LOCK ORDER STEP 2 — LICENCE. This read is the authoritative one: every guard
    -- below reads the values it returns, so a stale pre-read cannot reach them.
    select l.assignee_id, l.organisation_id, l.product, l.kind, l.held_for_invitation_id
      into v_previous, v_org, v_product, v_kind, v_held
      from public.licence l
     where l.id = p_licence_id
       for update;

    if v_org is not null then
        if v_product = 'streaming' then
            raise exception 'assign_licence: licence % is an organisation streaming seat; use sponsor_stream_seat, which assigns the seat and lights the receive entitlement together', p_licence_id;
        end if;
        if not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org
                          and m.account_id = p_assignee_account_id
                          and m.state = 'active') then
            raise exception 'assign_licence: account % is not an active member of organisation %; invite them first',
                p_assignee_account_id, v_org
                using errcode = 'insufficient_privilege';
        end if;
    end if;

    -- THE OCCUPIED SLOT WINS (founder decision, 2026-08-06). See the header: the
    -- lock above makes this read authoritative, and this is the guard that turns
    -- "authoritative" into "safe". Without it the re-read is followed straight by
    -- an unconditional UPDATE, so the second admin silently overwrites the first
    -- and both are told the assignment took. Same account is still a no-op;
    -- somebody else's seat is transfer_licence's business, not this function's.
    if v_previous is not null and v_previous <> p_assignee_account_id then
        raise exception 'assign_licence: seat % is already assigned to another account; use transfer_licence to move it deliberately', p_licence_id;
    end if;

    -- AND THE HELD SEAT WINS FOR THE SAME REASON (0117). The guard above defends a
    -- seat somebody already holds; this defends one an admin has allocated to a
    -- person who has been INVITED but has not arrived. Without it, naming that seat
    -- by id hands it to somebody else and the UPDATE below silently drops the
    -- reservation, so the invitee joins to nothing and no read RPC would ever say
    -- why. A LAPSED reservation is deliberately NOT defended — the seat is spare
    -- again by _seat_is_spare, which is the whole point of releasing by predicate.
    if v_held is not null and public._organisation_invitation_is_live(v_held) then
        raise exception 'assign_licence: seat % is being held for somebody who has been invited but has not joined yet; release that reservation first', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;

    -- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision 2026-08-09;
    -- docs/data-model.md §7.8). The real enforcement is 0119's partial unique index,
    -- which this raise stands in front of so the caller gets a sentence instead of a
    -- 23505 naming an index. That order is the point: the index catches the four other
    -- writers of a non-null assignee_id as well, and §7.8 asks for both.
    --
    -- IT NEVER NAMES THE OTHER ORGANISATION. An Organisation sits outside the
    -- encryption boundary and learns commercial facts about ITS OWN relationship
    -- (ADR-0055 §2.1); which other body somebody is affiliated with is not one of
    -- them. The message says the person already holds that licence and stops there.
    --
    -- GATED ON THIS SEAT BEING PAID, and the other rows tested for the same, because
    -- the invariant is. create_account mints every account a free_personal
    -- photographer licence assigned to itself, so a guard that ignored kind would
    -- refuse every organisation photographer their first seat -- and would be stricter
    -- than the index it fronts, which is its own kind of defect.
    --
    -- `l.id <> p_licence_id` is what keeps re-assigning to the SAME account an
    -- idempotent no-op: the only paid row of this product that account can already
    -- hold is this very seat.
    if v_kind = 'paid'
       and exists (select 1 from public.licence l
                    where l.assignee_id = p_assignee_account_id
                      and l.kind        = 'paid'
                      and l.product     = v_product
                      and l.id         <> p_licence_id) then
        raise exception 'assign_licence: account % already holds a % licence, so a second one cannot be assigned',
            p_assignee_account_id, v_product
            using errcode = 'insufficient_privilege';
    end if;

    -- A21: an Organisation photographer seat includes streaming (ADR-0042). Drop
    -- every Organisation streaming seat on this account BEFORE the assign, or
    -- 0124's unique index refuses the write as a raw 23505. Personal / Apple
    -- streaming seats are untouched. Idempotent re-assign to the same account is
    -- a no-op on the helper when nothing remains to drop.
    if v_org is not null and v_product = 'photographer' then
        perform public._drop_organisation_streaming_for_photographer(p_assignee_account_id);
    end if;

    -- Binding the seat to an account ENDS any reservation on it, and the dead
    -- pointer must go in this SAME statement: licence_assignee_or_reservation (0117)
    -- forbids assignee_id and held_for_invitation_id being set together, so re-using
    -- a seat whose reservation has lapsed would otherwise throw a constraint
    -- violation instead of working. The live case cannot reach here.
    update public.licence
       set assignee_id            = p_assignee_account_id,
           held_for_invitation_id = null
     where id = p_licence_id;

    if v_previous is distinct from p_assignee_account_id then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;

    -- A41: audited, where since 0010 it wrote nothing. This function refuses a seat already
    -- held by somebody else, so v_previous is either null or the assignee being re-confirmed
    -- — but it is recorded rather than assumed, because the guard is a founder decision that
    -- has been revisited once and the row must stay true if it is revisited again.
    --
    -- The product and kind are on the row because they are what every later question about
    -- this seat turns on: whether it was paid, and whether it carried streaming.
    --
    -- Audience operator, no Organisation named even when v_org is not null — see
    -- accept_licence's header. An Organisation assign already reaches its Seat-Admins as
    -- organisation.licence_set from the console's own control, and naming the Organisation
    -- here would show the same act twice in the same room, worded two ways.
    perform public._audit_append(
        null, 'licence.assigned', 'licence', p_licence_id,
        jsonb_build_object('assignee_id', p_assignee_account_id,
                           'previous_assignee_id', v_previous,
                           'product', v_product,
                           'kind', v_kind),
        p_audience => 'operator'
    );
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 / A21 — assigns a licence seat to an account (is_licence_owner-gated). An ORGANISATION seat additionally requires the target to hold an active organisation membership (founder decision D8) and refuses a streaming seat outright, which sponsor_stream_seat handles instead; the personal arm is unchanged and takes no extra lock. Locks the organisation row before that membership guard — on the organisation arm only — so it cannot race a member removal, then locks the seat row before reading its assignee. REFUSES a seat already assigned to a DIFFERENT account (founder decision, 2026-08-06): the lock serialises two concurrent admins but only this guard stops the second silently overwriting the first and both being told it worked. Re-assigning to the same account stays an idempotent no-op, and deliberately moving an occupied seat is transfer_licence''s job. REFUSES a second PAID seat of the same product for one account (founder decision 2026-08-09, docs/data-model.md §7.8) — the readable half of 0119''s partial unique index, worded so it never names the other Organisation. ALSO REFUSES a seat HELD for a live invitation (0117) — allocated to a named person who has not arrived, so handing it elsewhere is the same displacement one step earlier — while a LAPSED reservation leaves the seat spare and is cleared by the assigning UPDATE, which licence_assignee_or_reservation requires. On an Organisation PHOTOGRAPHER assign, drops every Organisation streaming seat on the account first (A21 / ADR-0042: photographer includes streaming; 0124''s index is the storage half). Still routes through the shared release helper when the assignee changes, which the refusal reduces to defence in depth.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
