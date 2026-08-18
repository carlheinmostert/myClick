-- public.set_organisation_member_licence
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_member_licence(organisation, account, product)
--
-- THE MEMBERS TABLE'S THREE-STATE LICENCE CONTROL, AS ONE TRANSACTION. None,
-- Streaming, or Photographer, where NULL means None. A photographer seat includes
-- streaming; a streaming seat only receives.
--
-- IT DELEGATES RATHER THAN REIMPLEMENTS. Everything it does, it does by calling the
-- four existing seat writers — assign_licence, revoke_licence, sponsor_stream_seat,
-- withdraw_stream_sponsorship — so their gates, their D8 membership guard, their
-- occupied-slot refusal, the self-funded PRECEDENCE rule that stops a school
-- downgrading a parent who already pays, the sponsorship snapshot, and every audit
-- row all stay in ONE copy. Duplicating sponsor_stream_seat's precedence logic in
-- particular is exactly the kind of second copy this codebase refuses: it is the one
-- place a self-funding subscriber can be silently displaced.
--
-- WHAT THE CONSOLE NO LONGER HAS TO KNOW. It passes a member and a product; it never
-- names a seat. The seat is resolved server-side, which is why the console can drop
-- list_organisation_seats entirely and why there is no stale-licence-id round trip
-- to lose a race on.
--
-- LOCK ORDER IS THE SLICE'S, UNCHANGED: ORGANISATION, then LICENCE, then
-- STREAM_ENTITLEMENT (inside sponsor_stream_seat). The organisation row is taken
-- first, here, so this whole change is serialised against a concurrent removal or a
-- concurrent admin doing the same thing; the delegates then re-take it, which is a
-- no-op for a lock already held by this transaction.
--
-- THE MEMBER MUST BE ACTIVE, AND THE RAISE IS THE POINT. assign_licence and
-- sponsor_stream_seat both refuse a non-member (founder decision D8), but their
-- messages are about seats. This raises first with a sentence about the PERSON,
-- which is what an administrator whose members table has gone stale under them
-- actually needs to read. It is also what replaces the console's client-side
-- stale-row rewrite: a legible server sentence beats a browser guessing.
--
-- THE SPARE-SEAT PICK MOVED TO _take_spare_seat (0117), AND SO DID ITS REASONING.
-- The `for update skip locked` idiom, the definition of "spare", and the plain-raise-
-- not-40001 no-spare sentence all live there now, shared verbatim with the invited
-- row's control (set_organisation_invitation_licence). They moved rather than being
-- copied because a second hand-written pick is exactly how the pool comes to be
-- counted one way for a member and another way for an invitation — which is the
-- over-allocation the reservable seat exists to prevent. This function still takes
-- the ORGANISATION lock first and still calls the helper with it held; the helper
-- deliberately takes no lock of its own, so the slice's lock order is decided in one
-- place.
--
-- SPARE NOW MEANS "NOT ASSIGNED AND NOT HELD". A seat reserved for somebody who has
-- been invited is out of the pool, so this control will not hand it to a member —
-- the invitee's seat cannot be taken by the next person an admin clicks on.
--
-- SETTING A PRODUCT THE MEMBER ALREADY HOLDS WRITES NOTHING AND RAISES NOTHING. The
-- control is a three-state select; re-selecting the current value must be a no-op,
-- exactly as re-assigning a seat to its current holder is.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_member_licence(
    p_organisation_id uuid,
    p_account_id      uuid,
    p_product         public.licence_product
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state    public.organisation_member_state;
    v_seat     record;
    v_holds    boolean := false;
    v_changed  boolean := false;
    v_spare    uuid;
    v_from     public.licence_product;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'set_organisation_member_licence: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select m.state into v_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id      = p_account_id;

    if v_state is distinct from 'active' then
        raise exception 'set_organisation_member_licence: that person is not an active member of this Organisation, so a seat cannot be given to them'
            using errcode = 'insufficient_privilege';
    end if;

    -- What they held before this press (photographer preferred when both somehow
    -- exist). Used only for the Organisation audit row below.
    select l.product into v_from
      from public.licence l
     where l.organisation_id = p_organisation_id
       and l.assignee_id     = p_account_id
     order by case l.product when 'photographer' then 0 else 1 end,
              l.created_at, l.id
     limit 1;

    -- A21: settling on photographer drops every Organisation streaming seat on
    -- this account (this org and any other), with notice suppressed — photographer
    -- includes streaming. Done BEFORE the per-seat loop so a re-select of
    -- Photographer still cleans a stranded streaming seat, and so the loop does
    -- not withdraw-with-notice a seat the helper is about to supersede.
    if p_product = 'photographer' then
        if public._drop_organisation_streaming_for_photographer(p_account_id) > 0 then
            v_changed := true;
        end if;
    end if;

    -- LOCK ORDER STEP 2 — LICENCE. Every seat this member holds from this
    -- Organisation, in a stable order so two concurrent multi-row lock steps can
    -- never take their rows in opposite orders.
    for v_seat in
        select l.id, l.product
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.assignee_id     = p_account_id
         order by l.product, l.created_at, l.id
           for update
    loop
        if p_product is not null and v_seat.product = p_product then
            v_holds := true;
        else
            -- Hand it back through the function that owns that product's release
            -- path, so the entitlement follows the seat and the audit row still
            -- fires. LOCK ORDER STEP 3 (STREAM_ENTITLEMENT) happens inside these.
            -- Streaming seats were already cleared above when targeting photographer.
            if v_seat.product = 'streaming' then
                perform public.withdraw_stream_sponsorship(v_seat.id);
            else
                perform public.revoke_licence(v_seat.id);
            end if;
            v_changed := true;
        end if;
    end loop;

    if p_product is null or v_holds then
        -- A24: unallocate (or drop extra seats while keeping the wanted product).
        -- A pure re-select of the current product writes nothing and audits nothing.
        if v_changed then
            -- A41: this writer was the odd one out — it wrote ONLY to the Organisation log
            -- and never to audit_log, so organisation.licence_set was the one action an
            -- operator could not see at all. One log fixes that in both directions.
            perform public._audit_append(
                null, 'organisation.licence_set', 'organisation', p_organisation_id,
                jsonb_build_object(
                    'account_id', p_account_id,
                    'from', v_from,
                    'to', case when v_holds then p_product else null end
                ),
                p_audience => 'organisation', p_organisation_id => p_organisation_id
            );
        end if;
        return;
    end if;

    -- A spare seat of the wanted product. LOCK ORDER STEP 2 — LICENCE — happens
    -- inside the helper, which is called with the organisation row already locked
    -- above. The pick, its `skip locked`, its definition of spare and its no-spare
    -- sentence all live in _take_spare_seat, shared verbatim with the invited row's
    -- control (set_organisation_invitation_licence). Two hand-written copies of that
    -- pick is how the pool would come to be counted one way for a member and another
    -- for an invitation — which is the over-allocation 0117 exists to prevent.
    v_spare := public._take_spare_seat(p_organisation_id, p_product);

    if p_product = 'streaming' then
        -- Assigns the seat AND lights the receive entitlement in one call. It is
        -- the ONLY path that may assign an organisation streaming seat, and
        -- assign_licence refuses one outright for exactly that reason. A21's
        -- photographer-includes-streaming refusal lives inside sponsor_stream_seat.
        perform public.sponsor_stream_seat(v_spare, p_account_id);
    else
        -- assign_licence drops any Organisation streaming seat first (A21).
        perform public.assign_licence(v_spare, p_account_id);
    end if;

    -- A24: allocate / reallocate. Fail-loud with the write — if this raises, the
    -- seat change rolls back with it. A41: one log; see the release arm above.
    perform public._audit_append(
        null, 'organisation.licence_set', 'organisation', p_organisation_id,
        jsonb_build_object(
            'account_id', p_account_id,
            'from', v_from,
            'to', p_product,
            'licence_id', v_spare
        ),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public.set_organisation_member_licence(uuid, uuid, public.licence_product) is
    'The Organisation console''s three-state licence control — None / Streaming / Photographer — as ONE transaction. Admin-gated; refuses a member who is not active with a sentence about the person rather than about a seat. Releases every seat of the wrong product through revoke_licence or withdraw_stream_sponsorship and takes a spare of the right one through assign_licence or sponsor_stream_seat, so those functions'' gates, the D8 membership guard, the self-funded precedence rule and every audit row stay in one copy. Selecting the product a member already holds writes nothing. Takes the slice''s lock order — organisation, then seat, then entitlement — and picks the spare seat through _take_spare_seat (0117), which is shared verbatim with the invited row''s control so the pool cannot be counted one way for a member and another for an invitation. Spare there means not assigned AND not held for a live invitation, so this control will not hand a member the seat an admin reserved for somebody who has been invited. No spare raises a plain error, not a serialisation failure: the loser must not retry.';

revoke execute on function public.set_organisation_member_licence(uuid, uuid, public.licence_product) from public, anon;
grant  execute on function public.set_organisation_member_licence(uuid, uuid, public.licence_product)  to authenticated;
