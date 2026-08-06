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
-- frees the seats and KEEPS them free until reinstate_organisation_member admits
-- the account again by name.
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
-- PRECEDENCE: a SELF-FUNDED entitlement wins, and that means own_subscription OR
-- family_shared. A parent who already pays, or who is covered by a household
-- through Apple Family Sharing, is not downgraded, and the school is not billed
-- for an existing customer — the seat is still assigned so the admin's inventory
-- is honest, but the entitlement row is left alone. An earlier draft checked
-- own_subscription only, which would have overwritten a family-shared parent and
-- then, on withdrawal, dropped them below where the household had them.
--
-- PRECEDENCE IS ENFORCED TWICE, AND BOTH ARE NEEDED. The pre-check below reads the
-- entitlement under its row lock and returns early, which is what produces the
-- honest "skipped, they pay for themselves" audit event. The same rule is ALSO
-- written into the ON CONFLICT ... WHERE clause, so the decision and the write are
-- one statement even in the one interleaving the lock cannot order: an account
-- with NO entitlement row has no row to lock, so a self-scoped
-- sync_stream_subscription inserting one concurrently would otherwise slip between
-- the read and the write and be overwritten. With the WHERE clause the update
-- simply matches zero rows, and the row_count check turns that into the same early
-- return and the same audit event. Where a row DOES already exist the lock is what
-- serialises us against every other writer of that row, sync_stream_subscription
-- included: any statement that writes an existing row must take its row lock, so a
-- concurrent self-funding write either lands before our read or waits behind us,
-- and both orders reach the right answer.
--
-- IT TAKES A SNAPSHOT ON THE WAY IN (founder decision D2), so withdrawal can put
-- the parent back. pre_sponsorship_status / pre_sponsorship_source record what
-- the row held immediately before sponsorship overwrote it — for an account with
-- no row at all that is ('none', null), the UNTOUCHED state.
--
-- ('none', null) ADMITS NOTHING BY ITSELF since ADR-0042 removed the latent arms
-- from _stream_entitlement_admits. Whether such a parent actually receives is
-- answered somewhere else entirely: by their SIGNUP LICENCE, the free_personal
-- photographer seat create_account mints once per account, for as long as
-- _signup_trial_window() from its created_at is still open. Inside that window
-- they receive; outside it they do not, and nothing on this row changes either
-- answer.
--
-- The snapshot is still load-bearing for exactly one reason: restoring a parent
-- ABOVE where they stood would be the school silently buying them something.
-- Overwrite ('none', null) with an invented 'trial' or 'active' on the way out
-- and withdrawal starts handing out access nobody funded.
--
-- IT PRESERVES AN EXISTING SNAPSHOT (founder decisions D2 and D3). If the row is
-- ALREADY school_sponsored with a snapshot held, re-sponsoring it — or a SECOND
-- organisation sponsoring the same parent — must not overwrite that snapshot with
-- ('active','school_sponsored'), which is self-referential and would restore the
-- parent into the very state being unwound. The case expression in the conflict
-- clause is what makes the pair survive any number of sponsor/withdraw cycles and
-- any number of simultaneous sponsors.
--
-- IT DOES NOT SILENTLY CLOBBER ANOTHER ORGANISATION'S SPONSORSHIP (D3). Two
-- schools funding one parent is ordinary and is allowed — each holds its own
-- assigned seat, and _release_sponsored_receive keeps the entitlement alive for
-- as long as either does. What the single-row model cannot express is two
-- sponsors at once, so sponsoring_organisation_id names the most recent one and
-- the displacement is AUDITED rather than passing unremarked.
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
    v_assignee  uuid;
    v_source    public.stream_entitlement_source;
    v_status    public.stream_entitlement_status;
    v_prior_org uuid;
    v_written   integer;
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
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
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
    if not exists (select 1 from public.account a
                    where a.id = p_account_id and a.closed_at is null) then
        raise exception 'sponsor_stream_seat: account % does not exist', p_account_id;
    end if;
    -- D8: a seat only ever reaches somebody the organisation has actually admitted,
    -- and a removed member stays unseatable until an admin reinstates them by name.
    if not exists (select 1 from public.organisation_membership m
                    where m.organisation_id = v_org
                      and m.account_id = p_account_id
                      and m.state = 'active') then
        raise exception 'sponsor_stream_seat: account % is not an active member of organisation %; invite or reinstate them first',
            p_account_id, v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.licence set assignee_id = p_account_id where id = p_licence_id;

    -- LOCK ORDER STEP 3 — STREAM_ENTITLEMENT. Held from before the precedence read
    -- until the transaction ends, so the read and the write below see the same row.
    perform 1 from public.stream_entitlement e
      where e.account_id = p_account_id
        for update;

    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_prior_org
      from public.stream_entitlement e where e.account_id = p_account_id;

    -- Precedence: never downgrade somebody who is already funded for themselves,
    -- whether they pay directly or a household covers them.
    if v_status = 'active' and v_source in ('own_subscription', 'family_shared') then
        perform public._audit_append(
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    insert into public.stream_entitlement
        (account_id, status, source, sponsoring_organisation_id,
         pre_sponsorship_status, pre_sponsorship_source, updated_at)
    values
        (p_account_id, 'active', 'school_sponsored', v_org,
         -- No row existed: the state being displaced is the untouched one,
         -- ('none', null). It grants nothing on its own — the parent's signup
         -- licence is what says whether they receive — but withdrawal must put
         -- exactly this back, never something better.
         'none', null, now())
    on conflict (account_id) do update
        set status                     = 'active',
            source                     = 'school_sponsored',
            sponsoring_organisation_id = v_org,
            -- D2/D3: snapshot the state being displaced, ONCE. If a snapshot is
            -- already held (this row is already school_sponsored) keep it, so a
            -- second sponsor or a re-sponsor cannot overwrite it with
            -- ('active','school_sponsored') and make the restore circular.
            pre_sponsorship_status     = case
                when public.stream_entitlement.source = 'school_sponsored'
                     and public.stream_entitlement.pre_sponsorship_status is not null
                  then public.stream_entitlement.pre_sponsorship_status
                else public.stream_entitlement.status
              end,
            pre_sponsorship_source     = case
                when public.stream_entitlement.source = 'school_sponsored'
                     and public.stream_entitlement.pre_sponsorship_status is not null
                  then public.stream_entitlement.pre_sponsorship_source
                else public.stream_entitlement.source
              end,
            updated_at                 = now()
      -- The precedence rule again, this time inside the write. See the header: the
      -- pre-check above cannot see a row that did not exist when it ran, so this is
      -- what makes "a self-funded entitlement always wins" true rather than merely
      -- usually true.
      where public.stream_entitlement.status is distinct from 'active'
         or public.stream_entitlement.source is null
         or public.stream_entitlement.source not in ('own_subscription', 'family_shared');

    get diagnostics v_written = row_count;

    if v_written = 0 then
        -- A self-funded row appeared between the pre-check and the write. Same
        -- outcome as the pre-checked branch: the seat stays assigned so the admin's
        -- inventory is honest, the entitlement is left alone, and the skip is
        -- recorded rather than passing as a successful sponsorship. The source is
        -- re-read rather than assumed, because it may be own_subscription or
        -- family_shared and an audit entry that guesses is worse than none.
        select e.source into v_source
          from public.stream_entitlement e where e.account_id = p_account_id;
        perform public._audit_append(
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    if v_prior_org is not null and v_prior_org <> v_org then
        -- D3: a second organisation is now funding this parent, and the single
        -- per-account row can only name one. Both seats stay assigned and both
        -- schools stay billed; the entitlement survives either one withdrawing.
        -- Recorded rather than silent, because "who is paying for this parent" is
        -- a commercial question somebody will eventually ask.
        perform public._audit_append(
            null, 'organisation.sponsorship_displaced_prior', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'previous_sponsoring_organisation_id', v_prior_org)
        );
    end if;

    perform public._audit_append(
        null, 'organisation.receive_sponsored', 'organisation', v_org,
        jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.sponsor_stream_seat(uuid, uuid) is
    'ADR-0055 — an organisation admin funds a parent''s receive entitlement from an unassigned organisation streaming seat. The only cross-account entitlement write in the system. Takes all three levels of the slice''s lock hierarchy — the organisation row, then the seat, then the target''s entitlement. Locking the seat before reading assignee_id is what makes the "already assigned to another account" refusal true under concurrency and is why this function needs no release helper; locking the organisation first is what stops the membership guard below being an unlocked read-then-write against a concurrent member removal. Requires the target to hold an ACTIVE organisation membership (founder decision D8), so a removed member cannot be re-seated until an admin reinstates them. A self-funded entitlement (own_subscription or family_shared) always wins, enforced both before the write and inside it. Records a snapshot of the displaced state so withdrawal can restore it, preserving an existing snapshot so repeated or simultaneous sponsorships cannot make the restore circular, and audits the displacement when a second organisation takes over the pointer.';

revoke execute on function public.sponsor_stream_seat(uuid, uuid) from public, anon;
grant execute on function public.sponsor_stream_seat(uuid, uuid)  to authenticated;
