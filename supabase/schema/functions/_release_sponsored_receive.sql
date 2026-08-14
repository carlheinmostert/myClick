-- public._release_sponsored_receive
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _release_sponsored_receive(licence_id, previous_assignee) -> entitlements lapsed
--
-- THE ONE PLACE THE ENTITLEMENT FOLLOWS THE SEAT. Every path that frees or
-- re-points a seat calls this — SIX of them: withdraw_stream_sponsorship,
-- revoke_licence, transfer_licence, assign_licence, propose_capture and
-- remove_organisation_member, whose D1 sweep unassigns every organisation seat a
-- removed account held and calls this on each. Before it existed, none of them
-- touched stream_entitlement, there is no trigger on public.licence, and
-- _stream_entitlement_admits gates on status alone — so revoke-then-re-sponsor
-- let ONE billed seat back an unlimited number of live entitlements, and a
-- transfer left the old assignee entitled. TWO writers of licence.assignee_id do
-- NOT call this, and both for the same reason — they can never have a previous
-- assignee to release:
--   * sponsor_stream_seat, which refuses a seat already assigned to somebody else;
--   * accept_organisation_invitation, whose 0117 redemption bind moves a seat from
--     HELD-for-an-invitation to assigned-to-the-arriving-account. A reserved seat
--     has no assignee by construction (licence_assignee_or_reservation forbids it
--     holding both), so there is nothing to release, and a reserved STREAMING seat
--     has lit no entitlement either — the entitlement is written at redemption,
--     through _light_sponsored_receive.
-- Six callers, EIGHT writers. The same two numbers are in the SQL COMMENT at the
-- foot of this file, in the lock note further down this header, and in the plan's
-- invariant table; if this block and any of those three disagree, the enumeration
-- a reviewer is meant to check against is the thing that has drifted.
--
-- WHAT THE 2026-08-06 OCCUPIED-SLOT DECISION DID AND DID NOT CHANGE HERE. Both
-- numbers still hold. What changed is which of them can still reach anything:
-- exactly ONE writer may now re-point a seat somebody else already holds, and that
-- is transfer_licence. assign_licence and propose_capture join sponsor_stream_seat
-- in REFUSING an occupied seat; the other three only ever FREE one. So those two
-- refusing callers now hand this function a null previous assignee on every
-- reachable input, and take the `return 0` on its first line every time.
--
-- DO NOT DELETE THOSE TWO CALLS AS DEAD CODE. That is the trap this paragraph
-- exists to spring. They are the same defence in depth transfer_licence's own call
-- became when ADR-0055 gave it the streaming refusal: removing them would make the
-- enumeration above false, would silently break the path if a refusal is ever
-- loosened or a third product added, and would leave 0108 cases I, J and L
-- asserting against definitions that no longer mention this helper.
--
-- READS THE PRODUCT ITSELF, and does nothing for a photographer seat. Releasing
-- a photographer seat must not lapse a receive entitlement that a DIFFERENT
-- (streaming) seat is funding. A21 (2026-08-13) forbids holding BOTH a paid
-- Organisation photographer seat and a paid Organisation streaming seat at once
-- — photographer includes streaming (ADR-0042) — so the dual-hold case this
-- sentence used to describe for Organisation seats is no longer reachable on a
-- repaired database; the product filter is still what stops a photographer
-- revoke from touching a personal / Apple streaming entitlement.
--
-- ANY SURVIVING SEAT KEEPS THEM ALIVE, FROM ANY ORGANISATION (founder decision
-- D3, 2026-07-28). Two organisations sponsoring one parent is ordinary — siblings
-- at different schools — and stream_entitlement is one row per account, so that
-- single row can only name one sponsor at a time. Scoping this guard to the
-- releasing organisation was wrong twice over: school B withdrawing lapsed a
-- parent school A was still being billed for, and school A withdrawing first left
-- a stale pointer at an organisation that no longer funded anything. The check
-- below ignores organisation entirely and asks the only question that matters —
-- is ANY streaming seat still assigned to this account? If one is, the entitlement
-- stays active and sponsoring_organisation_id is RE-POINTED at that seat's
-- organisation, so the column never names a former sponsor. The set of funders is
-- the set of assigned streaming seats; this column is a pointer into it, and this
-- function is what keeps the pointer honest.
--
-- D3'S PREMISE WAS REMOVED ON 2026-08-09, AND THE ARM STAYS. docs/data-model.md
-- §7.8 — "nor two streaming seats, from any combination of Organisations" — is a
-- later founder decision covering exactly the case D3 was written for, and 0119's
-- partial unique index enforces it. sponsor_stream_seat now refuses the second
-- school, so two organisations can no longer both hold a seat against one parent
-- and the survivor probe below can no longer find a second organisation's seat.
-- A sibling hand-off is withdraw-then-sponsor, with a gap between — the same
-- consequence §7.8 states for a photographer moving between schools.
--
-- WHAT THE PROBE IS STILL FOR, since "unreachable" is a claim that has to earn
-- keeping the code. Three things, and none of them is sentiment:
--   * MIGRATION 0119 ITSELF, which is a live caller and not a hypothetical one. Its
--     repair releases the duplicate seats staging already carries, and it calls
--     this function at the one moment those duplicates still exist — so the probe
--     fires, finds the seat being kept, and RE-POINTS the entitlement at the
--     organisation that still funds it. Delete the arm and that repair leaves the
--     pointer naming an organisation it has just unfunded. 0119's own test asserts
--     exactly this, and it is the assertion that tells the revoke path apart from
--     a raw UPDATE.
--   * the early return it guards. If the probe ever does find a seat, returning 0
--     is what stops a live entitlement being torn down and a notice being sent to
--     somebody whose access never changed.
--   * the same defence-in-depth argument the paragraph above already makes for
--     assign_licence's and propose_capture's calls into this function: if §7.8 is
--     ever narrowed back to photographers — one predicate on the index and one
--     guard in sponsor_stream_seat — this arm is what makes that a one-line
--     change rather than a re-derivation.
-- Deleting it as dead code is the trap the paragraph above already names.
--
-- IT RESTORES; IT DOES NOT ASSERT 'lapsed' (founder decision D2, 2026-07-28).
-- 'lapsed' is strictly BELOW where an untouched parent sits, and there is no path
-- back up from it: nothing in the schema promotes a 'lapsed' row except paying,
-- the only thing that writes status='none' is this function's own restore arm
-- below, which fires only for a school_sponsored row whose snapshot was 'none' or
-- 'trial' — a 'lapsed' snapshot restores to 'lapsed', so it is no way back up
-- either — and nothing deletes from the table. Dropping a parent to 'lapsed' would
-- have permanently burnt the free trial they held before the school ever touched
-- them, recoverable only by paying. So the restore reads the snapshot taken when
-- sponsorship was granted and combines it with the LIVE trial clock, because time
-- passes during a sponsorship:
--
--   snapshot none/trial + no trial ever started -> 'none'   (untouched again)
--   snapshot none/trial + trial still in window -> 'trial'
--   snapshot none/trial + trial has expired     -> 'lapsed'
--   snapshot 'active'   (own or family funded)  -> 'active'
--   snapshot 'lapsed', or no snapshot at all    -> 'lapsed'
--
-- WHAT ADR-0042 CHANGED HERE, AND WHAT IT DID NOT. The paragraph above used to
-- rest on two things that are gone: that _stream_entitlement_admits admitted a
-- no-row account and admitted ('none', null) — the latent-trial arms — and that
-- the latent-trial bootstrap in fetch_stream_blob_ciphertext would start a trial
-- for such a row on first receive. Both were removed, so ('none', null) is no
-- longer a floor the delivery gate always admits. THE RESTORE IS UNCHANGED AND
-- STILL RIGHT: it puts the parent back exactly where they stood, and whether that
-- state receives is now answered by their SIGNUP trial — open, and they receive;
-- closed, and they do not, which is the same answer they would have had if no
-- school had ever touched them. That is what D2 asks for. What must not be done is
-- to "help" by writing something better than the snapshot.
--
-- The snapshot is what stops the last two rows collapsing into the first three. A
-- row that was ALREADY lapsed before sponsorship — a subscription that ended
-- without a trial ever starting — has a null trial_started_at, so deriving from
-- the clock alone would restore it to 'none' and hand it a free trial it never
-- had. Restoring is meant to undo the sponsorship, not to improve on it.
--
-- The 'no snapshot at all' branch is unreachable in a database this slice built:
-- sponsorship did not exist before it, so every school_sponsored row carries one.
-- It is DEFINED rather than left to chance because the alternative is an
-- unhandled NULL silently deciding a billing outcome.
--
-- THE NOTICE IS GATED ON AN ACTUAL RELEASE. row_count > 0 is the test. A
-- self-paying parent matches zero rows — their access never changed, and telling
-- them their sponsorship lapsed would be a support ticket we manufactured. A
-- parent still funded by another organisation's seat returns above without
-- reaching the update, for the same reason.
--
-- IT LOCKS THE ENTITLEMENT ROW FIRST, AND THAT IS LOAD-BEARING, NOT TIDY. The D3
-- survivor probe below reads OTHER licence rows and then writes THIS entitlement
-- row — rows read are not rows written, which is textbook write skew, and under
-- READ COMMITTED nothing at the storage layer detects it. Concretely: a parent
-- funded by seat A (school A) and seat B (school B); both schools withdraw at
-- once; each transaction's probe sees the other's seat still assigned, each
-- re-points to the other school, both commit, and the parent is left status
-- 'active', source 'school_sponsored', with ZERO assigned seats funding them, the
-- pre-sponsorship snapshot still populated so a later genuine release restores
-- from stale data, and no owed notice because both callers took the early return.
-- That is the exact inverse of the failure D3 exists to prevent.
--
-- The fix is one statement: take the row lock on the entitlement BEFORE the probe.
-- Every release path for one account writes that single row, so they all serialise
-- on it. The blocked caller resumes after the winner commits and its survivor
-- SELECT — a new statement, therefore a new snapshot under READ COMMITTED —
-- correctly sees the other seat already unassigned, so exactly one of the two
-- performs the restore and exactly one notice is enqueued. It is STREAM_ENTITLEMENT,
-- the LAST level of the lock hierarchy, and every caller already holds the seat's
-- LICENCE lock before calling, so the order is never inverted. A SEVENTH CALLER
-- added later must take the licence lock first; that is the one rule a reviewer has
-- to enforce by reading, because nothing here can check it.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._release_sponsored_receive(
    p_licence_id        uuid,
    p_previous_assignee uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org        uuid;
    v_product    public.licence_product;
    v_survivor   uuid;
    v_lapsed     integer := 0;
    v_pre_status public.stream_entitlement_status;
    v_pre_source public.stream_entitlement_source;
    v_started    timestamptz;
    v_expires    timestamptz;
    v_new_status public.stream_entitlement_status;
    v_new_source public.stream_entitlement_source;
begin
    if p_licence_id is null or p_previous_assignee is null then
        return 0;
    end if;

    select l.organisation_id, l.product
      into v_org, v_product
      from public.licence l where l.id = p_licence_id;

    -- A personal seat funds no sponsorship; a photographer seat funds no receive
    -- entitlement. Either way there is nothing riding on this seat.
    if v_org is null or v_product is distinct from 'streaming' then
        return 0;
    end if;

    -- LOCK ORDER, LAST LEVEL — STREAM_ENTITLEMENT. Taken BEFORE the survivor probe
    -- so every release path for this account serialises on the one row they all
    -- write; without it two concurrent withdrawals each see the other's seat and
    -- both re-point, leaving an active entitlement with nothing funding it. The
    -- caller already holds this seat's licence lock, so ORGANISATION -> LICENCE ->
    -- STREAM_ENTITLEMENT is preserved. A row that does not exist locks nothing,
    -- which is correct: there is no entitlement to strand.
    perform 1 from public.stream_entitlement e
      where e.account_id = p_previous_assignee
        for update;

    -- D3: does ANY other streaming seat, from ANY organisation, still fund them?
    -- Since 2026-08-09 an account can hold only one paid streaming seat (§7.8,
    -- 0119's index), so on a repaired database this matches nothing. See the header
    -- for the three reasons it is kept rather than deleted.
    select l2.organisation_id into v_survivor
      from public.licence l2
     where l2.product = 'streaming'
       and l2.organisation_id is not null
       and l2.assignee_id = p_previous_assignee
       and l2.id <> p_licence_id
     order by l2.created_at
     limit 1;

    if v_survivor is not null then
        -- Still funded. Keep the entitlement and re-point it at an organisation
        -- whose seat really is paying. Nothing lapsed, so nothing is owed.
        update public.stream_entitlement e
           set sponsoring_organisation_id = v_survivor,
               updated_at                 = now()
         where e.account_id = p_previous_assignee
           and e.source = 'school_sponsored'
           and e.sponsoring_organisation_id is distinct from v_survivor;
        return 0;
    end if;

    -- Nothing funds them any more. Read the snapshot and the live trial clock.
    select e.pre_sponsorship_status, e.pre_sponsorship_source,
           e.trial_started_at, e.trial_expires_at
      into v_pre_status, v_pre_source, v_started, v_expires
      from public.stream_entitlement e
     where e.account_id = p_previous_assignee
       and e.source = 'school_sponsored';

    if not found then
        return 0;   -- self-paying, or never sponsored: there is nothing to release
    end if;

    v_new_status := (case
        when v_pre_status = 'active' then 'active'
        when v_pre_status in ('none', 'trial') then
            case
                when v_started is null                           then 'none'
                when v_expires is not null and v_expires > now() then 'trial'
                else 'lapsed'
            end
        else 'lapsed'      -- pre_status was 'lapsed', or no snapshot was held
    end)::public.stream_entitlement_status;

    v_new_source := case
        when v_new_status = 'trial' then 'trial'::public.stream_entitlement_source
        else v_pre_source
    end;

    update public.stream_entitlement e
       set status                     = v_new_status,
           source                     = v_new_source,
           sponsoring_organisation_id = null,
           pre_sponsorship_status     = null,
           pre_sponsorship_source     = null,
           updated_at                 = now()
     where e.account_id = p_previous_assignee
       and e.source = 'school_sponsored';
    get diagnostics v_lapsed = row_count;

    if v_lapsed > 0 then
        -- Founder decision, 2026-07-27: silent in-app, but a notice is owed. It is
        -- owed whatever state the restore landed on — the fact being explained is
        -- that the school-funded licence ended, not the tier they came back to.
        --
        -- A21 SUPPRESSION. _drop_organisation_streaming_for_photographer sets a
        -- transaction-local GUC before calling here: the streaming seat is being
        -- superseded because a photographer seat (which includes streaming) is
        -- being assigned, so receive did not end and a "sponsorship withdrawn"
        -- email would be a lie. Ordinary withdraw / revoke / remove paths leave
        -- the GUC unset and still enqueue.
        if nullif(current_setting('myclick.suppress_sponsorship_notice', true), '') is null then
            perform public._enqueue_account_notice(
                p_previous_assignee,
                'sponsorship-withdrawn',
                'email',
                v_org,
                p_licence_id,
                auth.uid()
            );
        end if;
    end if;

    return v_lapsed;
end;
$$;

comment on function public._release_sponsored_receive(uuid, uuid) is
    'ADR-0055 — internal helper: the single place a sponsored receive entitlement follows its seat. Called by withdraw_stream_sponsorship, revoke_licence, transfer_licence, assign_licence, propose_capture and remove_organisation_member — six paths, one implementation. Six callers, EIGHT writers of licence.assignee_id: sponsor_stream_seat and accept_organisation_invitation''s 0117 redemption bind do not call this, because neither can have a previous assignee to release — the first refuses an occupied seat, and the second moves a seat that was HELD for an invitation and by construction had no assignee. Locks the account''s entitlement row before its survivor probe, so concurrent releases serialise instead of both re-pointing. Any surviving assigned streaming seat, from ANY organisation, keeps the entitlement active and re-points it at that organisation — an arm founder decision D3 (2026-07-28) was written for and that the later rule of docs/data-model.md §7.8 (2026-08-09) makes unreachable on a repaired database, since an account can no longer hold two paid streaming seats; it is kept because migration 0119''s repair is a live caller that reaches it — the repair releases a duplicate seat while its twin is still assigned, and this arm is what re-points the pointer instead of stranding it — as well as for the early return it guards and so narrowing §7.8 back to photographers stays a one-line change. Only when no seat remains does it RESTORE the pre-sponsorship state from the snapshot — never a hard-coded ''lapsed'' — and enqueue the owed email notice.';

revoke execute on function public._release_sponsored_receive(uuid, uuid) from public, anon, authenticated;
