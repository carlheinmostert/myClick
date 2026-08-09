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
-- NO SPARE SEAT IS A PLAIN RAISE, NOT SQLSTATE 40001. republish_stream_blob uses
-- 40001 because its caller is meant to re-read and retry automatically. The opposite
-- is wanted here: when two admins hand out the last two seats and one loses, the
-- loser must NOT retry — a machine that auto-retries this is a machine handing out a
-- seat the Organisation does not have. Same reasoning assign_licence's occupied-slot
-- refusal already carries.
--
-- `for update skip locked` ON THE SPARE-SEAT PICK IS DELIBERATE. Two admins handing
-- out the last TWO seats concurrently must each get one, not serialise onto the same
-- row and have one of them fail. skip locked is what makes the inventory the
-- constraint rather than the lock queue.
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
    v_spare    uuid;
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
            if v_seat.product = 'streaming' then
                perform public.withdraw_stream_sponsorship(v_seat.id);
            else
                perform public.revoke_licence(v_seat.id);
            end if;
        end if;
    end loop;

    if p_product is null or v_holds then
        return;
    end if;

    -- A spare seat of the wanted product. skip locked so two admins handing out the
    -- last two seats each get one.
    select l.id into v_spare
      from public.licence l
     where l.organisation_id = p_organisation_id
       and l.product         = p_product
       and l.assignee_id is null
     order by l.created_at, l.id
     limit 1
       for update skip locked;

    if v_spare is null then
        raise exception 'set_organisation_member_licence: this Organisation has no spare % seat to give out. Request more seats from the dashboard, or take one back from somebody who is not using it.',
            p_product;
    end if;

    if p_product = 'streaming' then
        -- Assigns the seat AND lights the receive entitlement in one call. It is
        -- the ONLY path that may assign an organisation streaming seat, and
        -- assign_licence refuses one outright for exactly that reason.
        perform public.sponsor_stream_seat(v_spare, p_account_id);
    else
        perform public.assign_licence(v_spare, p_account_id);
    end if;
end;
$$;

comment on function public.set_organisation_member_licence(uuid, uuid, public.licence_product) is
    'The Organisation console''s three-state licence control — None / Streaming / Photographer — as ONE transaction. Admin-gated; refuses a member who is not active with a sentence about the person rather than about a seat. Releases every seat of the wrong product through revoke_licence or withdraw_stream_sponsorship and takes a spare of the right one through assign_licence or sponsor_stream_seat, so those functions'' gates, the D8 membership guard, the self-funded precedence rule and every audit row stay in one copy. Selecting the product a member already holds writes nothing. Takes the slice''s lock order — organisation, then seat, then entitlement — and picks the spare seat with skip locked, so two admins handing out the last two seats each get one. No spare raises a plain error, not a serialisation failure: the loser must not retry.';

revoke execute on function public.set_organisation_member_licence(uuid, uuid, public.licence_product) from public, anon;
grant  execute on function public.set_organisation_member_licence(uuid, uuid, public.licence_product)  to authenticated;
