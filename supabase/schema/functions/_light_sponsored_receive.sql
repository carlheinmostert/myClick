-- public._light_sponsored_receive
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _light_sponsored_receive(licence_id, account_id, organisation_id)
--
-- THE ENTITLEMENT HALF OF SPONSORSHIP, IN ONE COPY. Everything below was the second
-- half of sponsor_stream_seat and still runs on exactly the same rows in exactly the
-- same order; it was lifted out unchanged when the reservable seat (0117) gave it a
-- SECOND caller, and the lift is the whole reason this file exists.
--
-- WHY IT HAD TO MOVE. A reserved STREAMING seat binds at redemption, inside
-- accept_organisation_invitation, and the caller there is THE INVITEE. They are not
-- an admin, so they cannot call sponsor_stream_seat -- its gate is
-- is_organisation_admin. The only two ways out were to move this half somewhere both
-- callers can reach, or to write the precedence rule a second time inside the
-- redemption path. set_organisation_member_licence's header names the second option
-- as the thing this codebase refuses, in terms: "Duplicating sponsor_stream_seat's
-- precedence logic in particular is exactly the kind of second copy this codebase
-- refuses: it is the one place a self-funding subscriber can be silently displaced."
-- So it moved.
--
-- THIS FUNCTION HAS NO GATE, AND THAT IS DELIBERATE. It is internal, granted to
-- nobody, and every caller must have established its own right to write this row
-- BEFORE calling: sponsor_stream_seat by is_organisation_admin plus the seat and D8
-- membership guards, accept_organisation_invitation by the addressed-invitation
-- guard that proved the caller controls the address the seat was reserved for. A
-- gate here would be a third opinion about who may sponsor, and the one place two
-- opinions could disagree.
--
-- PRECEDENCE: a SELF-FUNDED entitlement wins, and that means own_subscription OR
-- family_shared. A parent who already pays, or who is covered by a household through
-- Apple Family Sharing, is not downgraded, and the school is not billed for an
-- existing customer -- the seat is still assigned so the admin's inventory is
-- honest, but the entitlement row is left alone. An earlier draft checked
-- own_subscription only, which would have overwritten a family-shared parent and
-- then, on withdrawal, dropped them below where the household had them.
--
-- PRECEDENCE IS ENFORCED TWICE, AND BOTH ARE NEEDED. The pre-check reads the
-- entitlement under its row lock and returns early, which is what produces the
-- honest "skipped, they pay for themselves" audit event. The same rule is ALSO
-- written into the ON CONFLICT ... WHERE clause, so the decision and the write are
-- one statement even in the one interleaving the lock cannot order: an account with
-- NO entitlement row has no row to lock, so a self-scoped sync_stream_subscription
-- inserting one concurrently would otherwise slip between the read and the write and
-- be overwritten. With the WHERE clause the update simply matches zero rows, and the
-- row_count check turns that into the same early return and the same audit event.
-- Where a row DOES already exist the lock is what serialises us against every other
-- writer of that row, sync_stream_subscription included.
--
-- IT TAKES A SNAPSHOT ON THE WAY IN (founder decision D2), so withdrawal can put the
-- parent back. pre_sponsorship_status / pre_sponsorship_source record what the row
-- held immediately before sponsorship overwrote it -- for an account with no row at
-- all that is ('none', null), the UNTOUCHED state, which admits nothing by itself
-- since ADR-0042 removed the latent arms from _stream_entitlement_admits. The
-- snapshot is load-bearing for exactly one reason: restoring a parent ABOVE where
-- they stood would be the school silently buying them something.
--
-- IT PRESERVES AN EXISTING SNAPSHOT (founder decisions D2 and D3), so a re-sponsor
-- or a SECOND organisation sponsoring the same parent cannot overwrite it with
-- ('active','school_sponsored') and make the restore circular.
--
-- IT DOES NOT SILENTLY CLOBBER ANOTHER ORGANISATION'S SPONSORSHIP (D3), AND SINCE
-- 2026-08-09 IT CANNOT BE REACHED THAT WAY. D3 allowed two schools to fund one
-- parent; the single-row model could not express two sponsors at once, so
-- sponsoring_organisation_id named the most recent and the displacement was AUDITED
-- rather than passing unremarked. docs/data-model.md §7.8 now refuses the second
-- school its seat outright (0119's index; the refusal is in sponsor_stream_seat), so
-- the displacement branch below can no longer fire on a second ORGANISATION. Unlike
-- _release_sponsored_receive's survivor probe, which migration 0119's repair still
-- reaches, this branch has no remaining caller that can reach it — it is kept,
-- unchanged, only because narrowing §7.8 back to photographers would make it live
-- again, and that is the whole of the claim. What still fires here is the SELF-FUNDED
-- precedence arm above it, which is untouched by §7.8 and is the case ADR-0055 §2.4
-- protects.
--
-- LOCK ORDER. This is STEP 3 -- STREAM_ENTITLEMENT -- and it assumes its callers have
-- already taken the levels above it. sponsor_stream_seat holds ORGANISATION then
-- LICENCE; accept_organisation_invitation holds INVITATION then LICENCE, extending
-- the chain to ORGANISATION -> INVITATION -> LICENCE -> STREAM_ENTITLEMENT without
-- inverting it, which holds only for as long as accept never reaches back for the
-- organisation row after taking the invitation. It does not today, and must not be
-- made to.
--
-- THE ACTOR ON THE AUDIT ROWS IS auth.uid(), so a redemption records the INVITEE as
-- the actor. That is correct -- they performed the act that lit their own entitlement
-- -- and is why the RESERVATION itself is audited separately, at reservation time,
-- with the admin as actor (set_organisation_invitation_licence).
--
-- ---------------------------------------------------------------------------
-- THE AUDIENCE ON THESE FOUR ROWS IS NOT ONE ANSWER, AND THAT IS THE POINT
-- ---------------------------------------------------------------------------
-- A41 (0133) gave audit_log an audience and settled every member-lifecycle event. This
-- writer was deliberately left out of scope and kept whatever it had before anyone
-- considered the question -- which, because every call below passes 'organisation' as
-- the TARGET KIND and the Organisation's id as the TARGET ID while leaving
-- p_organisation_id unset, was audience 'operator' on a row with a NULL
-- organisation_id. That is two failures, not one: list_organisation_audit_log filters
-- on the audience AND on organisation_id, so naming the audience alone would have
-- changed nothing visible. It is the same shape the member_joined repair had to fix.
--
-- CARL'S TEST (2026-08-18): does the event answer a question a school admin will
-- actually ask about their own people? "Why did this parent stop getting photos?" is
-- that question, and the audit log was silent on it. "When was my Organisation
-- created?" is not, which is why create_organisation and sync_organisation_subscription
-- stay operator-only.
--
-- SO ONE ROW HERE IS PROMOTED AND THREE ARE NOT.
--
--   organisation.receive_sponsored              -> 'organisation'. The sponsorship
--       STARTING is the school's own act on its own seat, and its detail is an
--       account_id and a licence_id, both already on the Seat-Admin's member and
--       licence lists. Nothing is disclosed that the room next door does not show.
--
--   organisation.sponsorship_skipped_self_paying -> UNCHANGED, operator-side, PENDING A
--       DECISION. Not an oversight. Its detail carries existing_source, which is the
--       parent's own billing arrangement -- own_subscription or family_shared -- and
--       family_shared says out loud that somebody else's household is paying for them.
--       That is the parent's private commercial fact, not the school's, and widening
--       who may read it is Carl's call rather than this file's. Stripping the field to
--       make the row shippable would be worse: it is the ONE thing that row exists to
--       say, and an audit entry that guesses is worse than none (see the re-read below).
--
--   organisation.sponsorship_displaced_prior     -> UNCHANGED, operator-side, PENDING A
--       DECISION, and for a harder reason: its detail names
--       previous_sponsoring_organisation_id -- ANOTHER Organisation's identifier. A
--       school reading its own audit page must not learn which other school was funding
--       one of its parents. (The branch is also unreachable today; see above.)
--
-- The three unpromoted calls therefore still pass no audience and no organisation_id,
-- and still derive to 'operator' with organisation_id NULL. They are unreachable by
-- list_organisation_audit_log on both halves of its predicate, which is the pre-existing
-- state and not a new one.
-- ---------------------------------------------------------------------------
create or replace function public._light_sponsored_receive(
    p_licence_id      uuid,
    p_account_id      uuid,
    p_organisation_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_source    public.stream_entitlement_source;
    v_status    public.stream_entitlement_status;
    v_prior_org uuid;
    v_written   integer;
begin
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
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', p_organisation_id,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    insert into public.stream_entitlement
        (account_id, status, source, sponsoring_organisation_id,
         pre_sponsorship_status, pre_sponsorship_source, updated_at)
    values
        (p_account_id, 'active', 'school_sponsored', p_organisation_id,
         -- No row existed: the state being displaced is the untouched one,
         -- ('none', null). It grants nothing on its own — the parent's signup
         -- licence is what says whether they receive — but withdrawal must put
         -- exactly this back, never something better.
         'none', null, now())
    on conflict (account_id) do update
        set status                     = 'active',
            source                     = 'school_sponsored',
            sponsoring_organisation_id = p_organisation_id,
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
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', p_organisation_id,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    if v_prior_org is not null and v_prior_org <> p_organisation_id then
        -- D3: a second organisation is now funding this parent, and the single
        -- per-account row can only name one. Recorded rather than silent, because
        -- "who is paying for this parent" is a commercial question somebody will
        -- eventually ask. UNREACHABLE since 2026-08-09 — sponsor_stream_seat refuses
        -- the second seat (§7.8 / 0119) — and kept for the one reason in this file's
        -- header: narrowing §7.8 back to photographers makes it live again.
        perform public._audit_append(
            null, 'organisation.sponsorship_displaced_prior', 'organisation', p_organisation_id,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'previous_sponsoring_organisation_id', v_prior_org)
        );
    end if;

    -- AUDIENCE 'organisation' — the sponsorship STARTING reaches the school that paid
    -- for it. See the header block: the audience and p_organisation_id are named
    -- TOGETHER because list_organisation_audit_log filters on both, and this row
    -- previously failed both. ONE row, promoted — not a second row appended at the
    -- Organisation audience, which would be exactly the dual write A41 abolished and
    -- the shape that made list_organisation_flow_topups report every top-up twice. The
    -- operator loses nothing: audience is a ladder of REACH and the operator reads
    -- audit_log directly at every level, gaining an organisation_id that was NULL.
    perform public._audit_append(
        null, 'organisation.receive_sponsored', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public._light_sponsored_receive(uuid, uuid, uuid) is
    'The entitlement half of organisation sponsorship, in ONE copy: takes the target''s stream_entitlement row lock, applies the self-funded precedence rule (own_subscription or family_shared always wins) both before the write and inside it, snapshots the displaced state so withdrawal can restore it, preserves an existing snapshot so repeated or simultaneous sponsorships cannot make the restore circular, and audits the skip, the displacement and the sponsorship. Lifted out of sponsor_stream_seat UNCHANGED when 0117''s reservable seat gave it a second caller: a reserved streaming seat binds inside accept_organisation_invitation, whose caller is the INVITEE and therefore cannot pass sponsor_stream_seat''s admin gate. Writing the precedence rule a second time there is the one duplication this codebase explicitly refuses, because it is the single place a self-funding subscriber can be silently displaced. UNGATED BY DESIGN - every caller must establish its own right to write the row first. Lock order step 3; callers hold the levels above it. Internal: granted to nobody. THE SPONSORSHIP ITSELF IS AUDITED TO THE ORGANISATION - organisation.receive_sponsored writes at audience ''organisation'' with organisation_id set, so the school that paid can see, in the room built for the question, that the sponsorship began; it carries an account id and a licence id and nothing that is not already on the Seat-Admin''s own member and licence lists. It is ONE row promoted, not a second row appended, because a dual write under one action string is what A41 abolished. The three OTHER rows here stay operator-side pending a decision, deliberately and not by omission: sponsorship_skipped_self_paying names the parent''s own billing arrangement (own_subscription or family_shared) and sponsorship_displaced_prior names ANOTHER Organisation''s id, and neither is the school''s fact to read.';

revoke all on function public._light_sponsored_receive(uuid, uuid, uuid) from public, anon, authenticated;
