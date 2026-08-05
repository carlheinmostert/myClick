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
--   ADR-0055 adds three things, and nothing else here changes.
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
--      re-seated until an admin reinstates them by name. THE PERSONAL ARM IS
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
--   3. THE ENTITLEMENT FOLLOWS THE SEAT. Assigning OVER an existing assignee is
--      the same hole as transfer_licence — the third of six seat re-point paths,
--      closed by the same helper. (propose_capture's bundled offer is the fourth,
--      and it inlines this logic rather than calling this function.) Assigning an
--      unassigned seat is unaffected: v_previous is null and the helper returns 0
--      immediately.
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
    select l.assignee_id, l.organisation_id, l.product
      into v_previous, v_org, v_product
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
            raise exception 'assign_licence: account % is not an active member of organisation %; invite or reinstate them first',
                p_assignee_account_id, v_org
                using errcode = 'insufficient_privilege';
        end if;
    end if;

    update public.licence set assignee_id = p_assignee_account_id where id = p_licence_id;

    if v_previous is distinct from p_assignee_account_id then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — assigns a licence seat to an account (is_licence_owner-gated). An ORGANISATION seat additionally requires the target to hold an active organisation membership (founder decision D8) and refuses a streaming seat outright, which sponsor_stream_seat handles instead; the personal arm is unchanged and takes no extra lock. Locks the organisation row before that membership guard — on the organisation arm only — so it cannot race a member removal, then locks the seat row before reading its assignee; re-pointing an already-assigned seat releases the previous assignee''s sponsored receive entitlement.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
