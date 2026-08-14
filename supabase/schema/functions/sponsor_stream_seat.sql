-- public.sponsor_stream_seat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sponsor_stream_seat(licence_id, account_id)
--
-- THE ONE CROSS-ACCOUNT WRITE IN SLICE 1 (ADR-0055 §2.4). Every other
-- entitlement path is self-scoped; this one lets an organisation admin light up
-- somebody else's receive entitlement. The gate is therefore narrow:
--   - the caller must be an ACTIVE ADMIN of an ACTIVE organisation owning the seat
--   - the seat must be an organisation-owned STREAMING seat
--   - the seat must be unassigned, or already assigned to this same account
--   - the target must hold an ACTIVE membership of that organisation (D8)
-- and the ONLY row it may write is the entitlement of that seat's assignee.
--
-- IT TAKES THE SEAT ROW LOCK BEFORE IT READS assignee_id, and the "already
-- assigned to another account" guard is only true because of it. Unlocked, that
-- guard is a read followed by a write with a window in between: two admins of the
-- same organisation sponsoring two different parents from the same free seat both
-- read assignee_id = null, both clear the guard, the second UPDATE overwrites the
-- first, and BOTH write a stream_entitlement row — on different primary keys, so
-- nothing conflicts at the storage layer. One billed seat then backs two live
-- entitlements, and the loser is unreachable forever: every release path is keyed
-- on a licence id, and after the race no licence names that account, so no
-- withdrawal, revoke, transfer, assignment, offer or removal sweep can ever find
-- them. This function's exemption from the shared release helper rests entirely on
-- that guard holding, so the lock is part of the guarantee rather than a
-- performance detail.
--
-- THE TARGET MUST BE AN ACTIVE MEMBER (founder decision D8, 2026-07-28). Checking
-- only that the account exists made D1's removal sweep a one-shot action: an admin
-- could remove a parent, watch the seat come back, and re-sponsor the same removed
-- account in the very next call with no error. With the membership guard, removal
-- frees the seats and KEEPS them free until an invitation admits the account again
-- by name. (A29: removal deletes the membership row, so re-admission is an ordinary
-- invite_organisation_members_by_email rather than a reinstatement verb.)
--
-- AND THAT GUARD NEEDS THE ORGANISATION LOCK, WHICH IS WHY THE SEAT IS READ TWICE.
-- The guard reads organisation_membership — a table this function does not write —
-- and then writes licence.assignee_id and stream_entitlement. Rows read are not
-- rows written, which is the same write-skew shape locked against everywhere else
-- in this slice. remove_organisation_member holds the ORGANISATION row and then
-- locks only the seats ALREADY ASSIGNED to the account it is removing, so an
-- unassigned seat sat outside its lock set entirely: under READ COMMITTED the two
-- lock sets were provably disjoint, and admin B could pass this guard on a
-- pre-removal snapshot and commit a billed seat funding a live entitlement for an
-- account admin A had just stamped 'removed'. Nothing reconciles that afterwards —
-- _stream_entitlement_admits reads entitlement status alone and no read RPC joins a
-- seat to an entitlement.
--
-- ORGANISATION is the level both sides have in common, so it is taken FIRST, ahead
-- of the seat. The organisation to lock is named by the seat, so the seat has to be
-- read before the lock can be taken, and reading it 'for update' first would invert
-- the hierarchy. Hence the two-phase read: a PLAIN read of licence.organisation_id,
-- then the organisation lock, then the seat's own 'for update'. The unlocked
-- pre-read is safe because licence.organisation_id is IMMUTABLE once the row is
-- minted — it is written only on INSERT by sync_organisation_subscription and
-- sync_subscription, no function in the schema updates it, and the foreign key is
-- 'on delete restrict' so the organisation cannot vanish underneath it. If that
-- column is ever made mutable, this is the function that breaks.
--
-- AND IT REFUSES A SECOND STREAMING SEAT FOR ONE ACCOUNT (founder decision
-- 2026-08-09; docs/data-model.md §7.8). See the guard's own comment in the body: this
-- is the line that repeals founder decision D3, so two Organisations can no longer
-- both hold a seat against one parent, and a hand-off is withdraw-then-sponsor.
--
-- IT ALSO REFUSES A SEAT HELD FOR A LIVE INVITATION (0117). The assignee guard
-- above stops a seat being taken from somebody who already holds it; the
-- reservation guard stops it being taken from an INVITED person it was allocated
-- to, which is the same theft one step earlier. A LAPSED reservation is not
-- defended — the seat is spare again by _seat_is_spare — and the assigning UPDATE
-- clears the dead pointer, which it must, because licence_assignee_or_reservation
-- forbids assignee_id and held_for_invitation_id being set at once.
--
-- THE ENTITLEMENT HALF NOW LIVES IN _light_sponsored_receive, AND THIS FUNCTION IS
-- STILL WHERE ITS GATE IS. Everything that decides what happens to the
-- stream_entitlement ROW — the self-funded precedence rule enforced both before the
-- write and inside it, the displaced-state snapshot and its preservation across
-- repeat and simultaneous sponsors, the row_count re-check, and all three audit
-- branches — moved to that file UNCHANGED. Read it there; it is not summarised here,
-- because a summary of logic that lives somewhere else is the second copy this
-- codebase refuses in the small.
--
-- WHY IT MOVED, IN ONE LINE: 0117's reservable seat gave it a SECOND caller. A
-- reserved streaming seat binds at redemption inside accept_organisation_invitation,
-- whose caller is the INVITEE, who cannot pass the is_organisation_admin gate below.
-- The alternative was writing the precedence rule a second time in the redemption
-- path, and set_organisation_member_licence's header names that specific duplication
-- as the one this codebase refuses, because it is the single place a self-funding
-- subscriber can be silently displaced.
--
-- WHAT DID NOT CHANGE: this function is still the ONLY path that may assign an
-- organisation streaming seat, still holds all three lock levels (the third inside
-- the helper), and still needs no release helper, because the two guards above mean
-- it never has a previous assignee to release.
-- ---------------------------------------------------------------------------
create or replace function public.sponsor_stream_seat(
    p_licence_id uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org       uuid;
    v_product   public.licence_product;
    v_kind      public.licence_kind;
    v_assignee  uuid;
    v_held      uuid;
begin
    -- PHASE 1 — resolve which organisation to lock, with a PLAIN read. See the
    -- header: licence.organisation_id is immutable once the row is minted, so this
    -- unlocked read cannot name the wrong organisation, and locking the seat here
    -- instead would take LICENCE before ORGANISATION and invert the hierarchy.
    -- No comment inside this body may spell the lock keywords out; see the plan's
    -- lock-hierarchy subsection for why.
    select l.organisation_id into v_org
      from public.licence l
     where l.id = p_licence_id;

    if not found then
        raise exception 'sponsor_stream_seat: licence % does not exist', p_licence_id;
    end if;
    if v_org is null then
        raise exception 'sponsor_stream_seat: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION. Serialises this call against
    -- remove_organisation_member, whose seat sweep locks only the seats already
    -- assigned to the account it removes — so without this level, sponsoring an
    -- UNASSIGNED seat to that account touches no row the sweep holds, and the D8
    -- membership guard below becomes an unlocked read-then-write.
    perform 1 from public.organisation o
      where o.id = v_org
        for update;

    -- LOCK ORDER STEP 2 — LICENCE. The lock is taken by the SAME statement that
    -- reads assignee_id, because the guard below is only sound if no other
    -- transaction can assign this seat between the read and the write.
    select l.organisation_id, l.product, l.kind, l.assignee_id, l.held_for_invitation_id
      into v_org, v_product, v_kind, v_assignee, v_held
      from public.licence l
     where l.id = p_licence_id
       for update;

    -- The seat can be deleted between the two reads — sync_organisation_subscription
    -- deletes unassigned surplus — so this is checked again rather than assumed.
    if not found then
        raise exception 'sponsor_stream_seat: licence % does not exist', p_licence_id;
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'sponsor_stream_seat: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;
    if v_product <> 'streaming' then
        raise exception 'sponsor_stream_seat: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;
    if v_assignee is not null and v_assignee <> p_account_id then
        raise exception 'sponsor_stream_seat: seat % is already assigned to another account', p_licence_id;
    end if;
    -- THE HELD SEAT WINS TOO (0117). The guard above stops this seat being taken
    -- from an account that already holds it; this one stops it being taken from an
    -- INVITED person it was allocated to, which is the same theft one step earlier.
    -- Without it, an admin naming a reserved seat by id hands it to somebody else
    -- and the invitee arrives to nothing, with the reservation silently discarded by
    -- the UPDATE below. A LAPSED reservation is not defended: the seat is spare
    -- again by _seat_is_spare, and the UPDATE clears the dead pointer.
    if v_held is not null and public._organisation_invitation_is_live(v_held) then
        raise exception 'sponsor_stream_seat: seat % is being held for somebody who has been invited but has not joined yet; release that reservation first', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;
    if not exists (select 1 from public.account a
                    where a.id = p_account_id and a.closed_at is null) then
        raise exception 'sponsor_stream_seat: account % does not exist', p_account_id;
    end if;
    -- D8: a seat only ever reaches somebody the organisation has actually admitted,
    -- and a removed member stays unseatable until an admin invites them back by name.
    if not exists (select 1 from public.organisation_membership m
                    where m.organisation_id = v_org
                      and m.account_id = p_account_id
                      and m.state = 'active') then
        raise exception 'sponsor_stream_seat: account % is not an active member of organisation %; invite them first',
            p_account_id, v_org
            using errcode = 'insufficient_privilege';
    end if;

    -- A21 (2026-08-13): a paid PHOTOGRAPHER seat already includes streaming
    -- (ADR-0042). Refusing here is the readable half of 0124's index; the message
    -- says they already hold sending and receiving rights and STOPS THERE — it
    -- never names the other Organisation (A12 / ADR-0055 §2.1). Gated on PAID
    -- photographer only: free_personal is the signup trial and is not this block.
    if exists (select 1 from public.licence l
                where l.assignee_id = p_account_id
                  and l.kind        = 'paid'
                  and l.product     = 'photographer') then
        raise exception 'sponsor_stream_seat: account % already holds sending and receiving rights, so a streaming seat cannot be assigned',
            p_account_id
            using errcode = 'insufficient_privilege';
    end if;

    -- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision 2026-08-09;
    -- docs/data-model.md §7.8, which names streaming explicitly: "nor two streaming
    -- seats, from any combination of Organisations"). 0119's partial unique index is
    -- the enforcement; this is the sentence in front of it, and it never names the
    -- other Organisation.
    --
    -- THIS IS THE LINE THAT REPEALS FOUNDER DECISION D3 (2026-07-28), and it should be
    -- read as a decision rather than a side effect. D3 said any surviving streaming
    -- seat from ANY organisation keeps a parent alive, for the sibling case: children
    -- at two schools, both schools sponsoring the same parent. Under §7.8 the second
    -- school's call lands here and is refused, so two schools are never billed for one
    -- parent at the same time and the hand-off becomes withdraw-then-sponsor -- the
    -- same consequence §7.8 states for photographers moving between schools. The D3
    -- survivor arm in _release_sponsored_receive is therefore no longer reachable for
    -- a second organisation's seat; that file's header records what it is still for.
    -- Narrowing this back to photographers is one predicate on the index and this
    -- guard's removal, if that reading is ever reversed.
    --
    -- Re-sponsoring the SAME account onto the SAME seat stays idempotent: `l.id <>
    -- p_licence_id` means the only streaming row that seat's holder can already hold
    -- is the seat itself.
    if v_kind = 'paid'
       and exists (select 1 from public.licence l
                    where l.assignee_id = p_account_id
                      and l.kind        = 'paid'
                      and l.product     = 'streaming'
                      and l.id         <> p_licence_id) then
        raise exception 'sponsor_stream_seat: account % already holds a streaming licence, so a second one cannot be assigned',
            p_account_id
            using errcode = 'insufficient_privilege';
    end if;

    -- Binding the seat to an account ENDS any reservation on it. The dead pointer
    -- must go in this same statement: licence_assignee_or_reservation (0117) forbids
    -- assignee_id and held_for_invitation_id being set together, so re-using a seat
    -- whose reservation has lapsed would otherwise throw a constraint violation
    -- instead of working. The live case cannot reach here -- the guard above refused
    -- it.
    update public.licence
       set assignee_id            = p_account_id,
           held_for_invitation_id = null
     where id = p_licence_id;

    -- LOCK ORDER STEP 3 — STREAM_ENTITLEMENT, inside the helper. The precedence
    -- rule, the snapshot, the row_count re-check and all three audit branches moved
    -- there UNCHANGED when 0117 gave them a second caller: a reserved streaming seat
    -- binds inside accept_organisation_invitation, whose caller is the invitee and
    -- cannot pass this function's admin gate. See that file's header — a second copy
    -- of the precedence rule is the one duplication this codebase refuses, because
    -- it is the single place a self-funding subscriber can be silently displaced.
    perform public._light_sponsored_receive(p_licence_id, p_account_id, v_org);
end;
$$;

comment on function public.sponsor_stream_seat(uuid, uuid) is
    'ADR-0055 / A21 — an organisation admin funds a parent''s receive entitlement from an unassigned organisation streaming seat. The only cross-account entitlement write in the system, and still the ONLY path that may assign an organisation streaming seat. Takes all three levels of the slice''s lock hierarchy — the organisation row, then the seat, then the target''s entitlement (that third level inside _light_sponsored_receive). Locking the seat before reading assignee_id is what makes the "already assigned to another account" refusal true under concurrency and is why this function needs no release helper; locking the organisation first is what stops the membership guard being an unlocked read-then-write against a concurrent member removal. Requires the target to hold an ACTIVE organisation membership (founder decision D8). REFUSES when the account already holds a paid PHOTOGRAPHER seat (A21 / ADR-0042: photographer includes streaming) — "sending and receiving rights", never naming the other Organisation. REFUSES a SECOND streaming seat for one account (founder decision 2026-08-09, docs/data-model.md §7.8) — the readable half of 0119''s index, never naming the other Organisation, and the line that repeals founder decision D3: two Organisations can no longer both hold a seat against one parent, so a hand-off is withdraw-then-sponsor. REFUSES a seat held for a LIVE invitation (0117) — the same theft as an occupied seat, one step earlier — and clears a LAPSED reservation as it assigns, which licence_assignee_or_reservation requires. The entitlement half — the self-funded precedence rule, the displaced-state snapshot and its preservation, and the audit branches — moved UNCHANGED to _light_sponsored_receive when 0117 gave it a second caller: a reserved streaming seat binds inside accept_organisation_invitation, whose caller is the invitee and cannot pass this function''s admin gate.';

revoke execute on function public.sponsor_stream_seat(uuid, uuid) from public, anon;
grant execute on function public.sponsor_stream_seat(uuid, uuid)  to authenticated;
