-- 0099_membership_exit_clears_capture_request_state.sql
--
-- MEMBERSHIP EXIT NOW CLEARS THE CAPTURE STAMP — leave_click and remove_member reset
-- capture_request_state to 'none' alongside the grant they already drop, and a backfill repairs the
-- rows they have already left lying.
-- Implements docs/data-model.md §7.4 — see docs/adr/0025-photographer-role-request-and-approve.md §6.
--
-- ---------------------------------------------------------------------------------------------
-- THE DEFECT: A GRANT AND ITS PROVENANCE STAMP THAT COME APART
-- ---------------------------------------------------------------------------------------------
-- A membership carries TWO INDEPENDENT columns for the photographer role:
--
--   membership.can_capture            boolean  — does this member actually HOLD the grant?
--   membership.capture_request_state  text     — where they are in the request-and-approve cycle:
--                                                'none' | 'requested' | 'approved' | 'declined' | 'self_granted'
--
-- Every RPC that DROPS the grant is supposed to reset the stamp in the SAME statement, and the two
-- withdrawal RPCs do exactly that — revoke_capture (0065, the admin side) and relinquish_capture
-- (0083, the subject's side) both write `can_capture = false, capture_request_state = 'none'`.
--
-- The two membership-EXIT RPCs clear the grant and leave the stamp standing:
--
--   leave_click   (0031) -> state 'left',    can_capture = false, is_admin = false   -- stamp UNTOUCHED
--   remove_member (0064) -> state 'removed', can_capture = false, is_admin = false   -- stamp UNTOUCHED
--
-- ---------------------------------------------------------------------------------------------
-- WHY THAT IS A DEAD END AND NOT AN UNTIDINESS
-- ---------------------------------------------------------------------------------------------
-- request_capture (0063) only ever moves a membership OUT OF ('none', 'declined'):
--
--     update public.membership set capture_request_state = 'requested'
--      where ... and state = 'active'
--        and capture_request_state in ('none', 'declined');
--
-- So a member who held the grant, then left (or was removed), then re-joined, comes back at
-- can_capture = false wearing a stale capture_request_state = 'approved'. That combination is
-- WEDGED, and every server-side way out is closed from the same side the bug enters:
--
--   * request_capture         no-ops — the stamp is neither 'none' nor 'declined'
--   * cancel_capture_request  no-ops — it only ever clears an OUTSTANDING 'requested'
--   * revoke_capture          no-ops — its row predicate requires can_capture = true
--   * relinquish_capture      no-ops — same predicate, same reason
--
-- The member can never ask for the role again through the normal flow, while every surface reads
-- "approved". The only remaining server-side escape is accept_capture, which is surfaced solely by
-- the admin propose/accept flow (and which has no durable pending column to drive it from). There is
-- therefore NO admin-reachable repair path for a row that is already wedged — which is why this
-- migration carries a BACKFILL and why a code-only fix would not have been enough.
--
-- Nothing errors at any point. This is a silent, permanent state-machine trap.
--
-- ---------------------------------------------------------------------------------------------
-- WHY A RE-JOIN DOES NOT CLEAR IT
-- ---------------------------------------------------------------------------------------------
-- join_click's conflict path is state-only, and its own body says so (0088): "A RE-JOINER KEEPS
-- THEIR PRIOR SCOPE. The ON CONFLICT path updates state ONLY -- it never writes receive_scope." That
-- is deliberate for receive_scope — readmission must not silently reset a scope the member chose. It
-- is NOT deliberate for capture_request_state, which simply rides through the exit/re-entry cycle
-- because nothing downstream clears it either: admit_member (0086) writes state + admitted_at only.
--
-- ---------------------------------------------------------------------------------------------
-- THE SECOND SYMPTOM, SAME ROOT CAUSE: A PHANTOM REQUEST NOBODY MADE
-- ---------------------------------------------------------------------------------------------
-- A member who exits while their request is still outstanding keeps capture_request_state =
-- 'requested'. list_pending_capture_requests (0058) is a LIVE READ filtering on
-- (state = 'active' and capture_request_state = 'requested'), so on re-join and re-admission that
-- abandoned stamp re-appears in the admin's approval queue as a request nobody made. The admin is
-- then invited to grant a biometric-processing role on the strength of an ask that does not exist —
-- which is precisely the affirmative-act record ADR-0025 exists to keep honest.
--
-- ---------------------------------------------------------------------------------------------
-- HOW IT WAS FOUND: AN EMPTIED RECOGNITION ROSTER, IN SILENCE
-- ---------------------------------------------------------------------------------------------
-- Account B in the A-B test rig sat in exactly this state — can_capture = false, stamp 'approved' —
-- after a device-role migration that used leave + re-join. The client's recognition union is
-- assembled from the photographer's can_capture memberships, so the Click holding the shared person
-- was dropped from the union BEFORE any decryption was attempted. Every face in the frame resolved
-- as a stranger and was obscured. Nothing threw, nothing logged, and the app behaved exactly as it
-- would for a photographer who genuinely had no roster.
--
-- That is a fail-closed outcome, so no photo leaked — but it is the "no silent fallbacks" rule
-- broken twice over: a load-bearing capability degraded silently, and the state that caused it was
-- unreachable by any repair the product offers. B's row was repaired by hand on staging; this
-- migration fixes the mechanism and sweeps the residue.
--
-- ---------------------------------------------------------------------------------------------
-- 'none', NEVER 'declined' — THE SAME ARGUMENT 0084 MAKES
-- ---------------------------------------------------------------------------------------------
-- Both values would unwedge the member, since request_capture moves out of ('none', 'declined').
-- 'declined' is nevertheless WRONG here for the reason 0084 gives: 'declined' is AN ADMIN'S
-- DECISION. Stamping it on an exit would attribute a refusal to an admin who never made one and
-- would corrupt exactly the audit trail ADR-0025 works to keep honest — and it would mis-serve the
-- member, who would be shown "An admin declined — you can ask again" for a decision nobody issued.
-- 'none' is the honest reading of a membership that holds nothing and owes nothing. It is also what
-- revoke_capture (0065), relinquish_capture (0083) and cancel_capture_request (0084) all reset to,
-- so the five withdrawal acts now agree.
--
-- ---------------------------------------------------------------------------------------------
-- NO CRYPTO. NO KEY MATERIAL. NO CHANGE TO ROTATION. NOTIFIES NOBODY NEW.
-- ---------------------------------------------------------------------------------------------
-- The behavioural change is ONE additional column in each of two existing UPDATE statements. It
-- distributes no key material, mints no GroupKeyVersion, and does not alter who may decrypt what.
--
-- Both functions' EXISTING rotation behaviour is carried forward VERBATIM and is deliberately
-- untouched: each still takes `get diagnostics <v> = row_count` immediately after its UPDATE and
-- raises click.needs_rotation only when the call actually transitioned a live membership, so a
-- repeated exit that changed nothing must not re-flag a Click whose rotation already completed
-- (PROTOCOL.md §6.4). remove_member's `v_prior_state = 'pending'` ->
-- _enqueue_approval_notification_for_account('member-request-rejected') block is likewise verbatim.
-- No new notification kind, and no retraction of any queued delivery.
--
-- ---------------------------------------------------------------------------------------------
-- DELIBERATELY OUT OF SCOPE (named so a reader does not think they were missed)
-- ---------------------------------------------------------------------------------------------
-- The audit that produced this migration enumerated every writer of public.membership and found
-- four more instances of the same defect class. None is fixed here; each is its own decision:
--   * accept_capture never writes capture_request_state at all, so the admin propose/accept flow
--     produces (true, 'requested') — a phantom row in the admin's queue for a request already
--     satisfied — or (true, 'declined').
--   * accept_capture and set_admin both cross the pending -> active edge without stamping
--     admitted_at, which admit_member's comment declares must land on the EDGE. That one leaks
--     back-catalogue photos rather than wedging a state machine, and is the higher-consequence
--     sibling of this defect.
--   * set_admin has no membership.state filter, so is_admin can be written onto a dead membership
--     and survives a re-join.
--   * decline_capture has no can_capture guard, so it can stamp 'declined' on a membership that
--     demonstrably holds the grant.
-- join_click's conflict path is likewise left alone: closing the exit door is the structurally
-- correct fix, and adding a second belt on re-entry is a separate call.
--
-- One more, and it is a COST of this change rather than a defect left standing: resetting the stamp
-- on exit erases the only durable trace that a photographer role was ever approved. approve_capture
-- and self_grant_capture write no audit_log row (_audit_append is called only by bulk_approve,
-- bulk_reject, delete_person and record_biometric_verification), so capture_request_state is today
-- the sole persisted record of the affirmative act ADR-0025 exists to capture. After this migration
-- nothing server-side says a removed member was ever authorised to photograph children. That is not
-- an argument for keeping the lying stamp — (false, 'approved') is a wedge AND a false claim about
-- current state, so it has to go — but the honest fix is an audit_log append on the grant and exit
-- paths, which is a schema addition and belongs in its own change, not smuggled in here.
--
-- ---------------------------------------------------------------------------------------------
-- ADR-0050: WHERE THE CANONICAL TEXT LIVES
-- ---------------------------------------------------------------------------------------------
-- CREATE OR REPLACE, never DROP + CREATE, so the existing ACL and OID are preserved; the
-- revoke/grant posture is restated belt-and-braces (authenticated only; public + anon revoked).
-- The canonical sources of truth for these two functions are
-- supabase/schema/functions/leave_click.sql and supabase/schema/functions/remove_member.sql
-- (ADR-0050) — both are edited in place in the same change, and this migration restates their bodies
-- verbatim so a fresh `db reset` chain carries the fix too. The bodies below were taken from
-- staging's live pg_get_functiondef output, NOT from an older migration file on disk: a CREATE OR
-- REPLACE from a stale base is exactly how 0053 silently reverted 0025's guard, and how 0063 dropped
-- 0055's receive_scope default.
--
-- ---------------------------------------------------------------------------------------------
-- CONVENTIONS (data-model.md §7.1, matching 0058 / 0064 / 0065 / 0083 / 0084)
-- ---------------------------------------------------------------------------------------------
-- SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE granted to authenticated only
-- (revoked from public + anon). Idempotent, state-stamped; failures fail loud. Additive + idempotent:
-- create or replace only. NO CHECK WIDENING — all five values are already admitted by the constraint
-- 0083 last rewrote, so this file adds no value to it and touches no constraint. NO column is added,
-- no type altered, no function dropped. The one DATA change is the backfill in section 3, which
-- belongs in a migration and nowhere else (supabase/schema/README.md) and whose predicates are
-- self-limiting, so a re-run matches zero rows.

-- ===========================================================================
-- 1. leave_click(click_id) — the MEMBER exits a Click. [self-scoped]
-- ===========================================================================
--
-- Body is staging's true-latest verbatim. The ONLY change is `capture_request_state = 'none'` in the
-- SET list: an exit already drops the grant and the admin flag, so leaving the provenance stamp
-- behind is the omission, not the reset. Self-scoped (auth.uid() is in the predicate, there is no
-- target-account parameter), state-stamped to a LIVE membership, and idempotent.
create or replace function public.leave_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_left       boolean := false;
begin
    if v_account_id is null then
        raise exception 'leave_click: no authenticated principal';
    end if;
    -- capture_request_state is reset ALONGSIDE can_capture, matching revoke_capture (0065) and
    -- relinquish_capture (0083). Without it the leaver returns at can_capture = false carrying a
    -- stamp that only ever gets written next to can_capture = true, and request_capture — which
    -- moves out of ('none', 'declined') only — can never take them back. 'none' and never
    -- 'declined': a decline is an admin's decision and no admin made one here.
    update public.membership
       set state                 = 'left',
           can_capture           = false,
           is_admin              = false,
           capture_request_state = 'none'
     where click_id = p_click_id and account_id = v_account_id
       and state in ('pending', 'active');
    -- Only raise the rotation-owed stamp if this call actually transitioned a live membership to
    -- 'left' (idempotent: a repeated leave that changed nothing must not re-flag a Click whose
    -- rotation already completed).
    get diagnostics v_left = row_count;
    if v_left then
        update public.click set needs_rotation = true where id = p_click_id;
    end if;
end;
$$;

comment on function public.leave_click(uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — caller leaves the Click (membership ''left''): drops can_capture and is_admin AND resets capture_request_state -> none, so the exit clears the photographer grant and its provenance stamp together (migration 0099). Without that reset a returning member came back at can_capture = false with a stale ''approved''/''requested'' stamp and was PERMANENTLY WEDGED — request_capture only moves out of (none, declined), cancel_capture_request only clears an outstanding request, and revoke_capture / relinquish_capture both require can_capture = true — while every surface still read "approved"; a stale ''requested'' additionally re-appeared in the admin''s list_pending_capture_requests queue as a request nobody made. Resets to none and NEVER declined: a decline is an ADMIN''S decision and stamping one here would attribute an act to an admin who never made it. ALSO raises click.needs_rotation so an ADMIN completes the forward-only group-key rotation (the leaver cannot rotate), and only when a live membership actually transitioned. Self-scoped; idempotent.';

-- EXECUTE posture — authenticated only; revoke public + anon (both grantees are individually
-- load-bearing, see 0089 MECHANISM 0). CREATE OR REPLACE preserves the live ACL, so these are a
-- no-op on a running database and are restated so a from-zero replay lands the same posture.
revoke execute on function public.leave_click(uuid) from public, anon;
grant  execute on function public.leave_click(uuid)  to authenticated;

-- ===========================================================================
-- 2. remove_member(click_id, account_id) — an ADMIN removes a member. [is_admin]
-- ===========================================================================
--
-- Body is staging's true-latest verbatim, including the admin gate, the prior-state read, the
-- get diagnostics idempotency stamp, the pending-join rejection notification and the rotation stamp.
-- The ONLY change is `capture_request_state = 'none'` in the SET list, for the reasons in section 1:
-- an admin-side exit is the same act as a self-exit as far as the grant and its stamp are concerned.
create or replace function public.remove_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_removed     boolean := false;
    v_prior_state public.membership_state;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'remove_member: caller is not an admin of %', p_click_id;
    end if;

    select m.state into v_prior_state
      from public.membership m
     where m.click_id = p_click_id
       and m.account_id = p_account_id
       and m.state in ('pending', 'active');

    -- capture_request_state is reset ALONGSIDE can_capture — see leave_click above. The two exit
    -- RPCs shared the identical omission, so they take the identical fix; a removal that cleared the
    -- grant but left the stamp is what armed the wedge on re-admission.
    update public.membership
       set state                 = 'removed',
           can_capture           = false,
           is_admin              = false,
           capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = p_account_id
       and state in ('pending', 'active');

    get diagnostics v_removed = row_count;
    if v_removed then
        if v_prior_state = 'pending' then
            perform public._enqueue_approval_notification_for_account(
                p_account_id,
                'member-request-rejected',
                p_click_id,
                null
            );
        end if;
        update public.click set needs_rotation = true where id = p_click_id;
    end if;
end;
$$;

comment on function public.remove_member(uuid, uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — admin removes a member (state ''removed''; is_admin-gated; idempotent): drops can_capture and is_admin AND resets capture_request_state -> none, so the exit clears the photographer grant and its provenance stamp together (migration 0099). Without that reset a re-admitted member carried a stale ''approved''/''requested'' stamp at can_capture = false and was PERMANENTLY WEDGED — no RPC could clear it (request_capture moves out of (none, declined) only; revoke_capture and relinquish_capture both require can_capture = true) — and a stale ''requested'' re-surfaced in the admin''s list_pending_capture_requests queue as a request nobody made. Resets to none and NEVER declined: a decline is an ADMIN''S decision about a request, not a consequence of removal. ALSO raises click.needs_rotation, and only when a live membership actually transitioned. When a pending join is rejected, enqueues content-light member-request-rejected APNs to the requester.';

-- EXECUTE posture — authenticated only; revoke public + anon. See section 1.
revoke execute on function public.remove_member(uuid, uuid) from public, anon;
grant  execute on function public.remove_member(uuid, uuid)  to authenticated;

-- ===========================================================================
-- 3. BACKFILL — repair the memberships whose capture stamp was left lying by an exit.
-- ===========================================================================
--
-- This is the one part of the change that CANNOT live in supabase/schema/functions/: a data backfill
-- belongs in a migration and nowhere else (supabase/schema/README.md). It is also not optional
-- cleanup — as the header sets out, there is no admin-reachable RPC that can clear a row which is
-- already wedged, so this is the ONLY repair path for rows already written.
--
-- Both statements are pure UPDATEs with self-limiting predicates: re-running this migration finds
-- zero matching rows the second time, so it is idempotent by construction with no DO block, no
-- guard flag and no IF NOT EXISTS needed. Additive: no column, constraint or function is dropped.
--
-- Verified against live staging (project gjwsgizrruxhviuffhqj) before writing: clause A matches
-- exactly 1 row, clause B matches 0. Both were EXPLAINed, not executed.

-- CLAUSE A -- the dead-end shape. can_capture was cleared by leave_click / remove_member while the
-- stamp stayed at a value that only ever gets written ALONGSIDE can_capture = true.
--
-- Deliberately NOT scoped by membership.state. Only approve_capture and self_grant_capture write
-- 'approved' / 'self_granted', and both set can_capture = true in the same statement -- so this
-- combination is unreachable by any legitimate path in ANY state, and the predicate cannot clobber
-- a real row. Scoping to 'active' would repair nothing (the wedge is written on exit and only
-- fires on re-entry); scoping to 'left' would miss the one row that actually exists on staging,
-- which sits in 'removed'. A 'removed' membership is terminal today -- join_click revives 'left'
-- but keeps 'removed' -- so that row cannot wedge right now; it is still repaired here because it
-- is a lying record that arms itself the moment any un-remove or re-admit path is added.
--
-- 'none' is the right landing value, not 'declined': request_capture moves out of
-- ('none', 'declined'), so either would unwedge the member, but 'declined' would assert an admin
-- refusal that never happened. 'none' is the honest reading of "holds nothing, owes nothing".
update public.membership
   set capture_request_state = 'none'
 where capture_request_state in ('approved', 'self_granted')
   and can_capture = false;

-- CLAUSE B -- the phantom-request shape, the same defect's second symptom. A member who left or was
-- removed while their request was outstanding keeps capture_request_state = 'requested'; on
-- re-join and re-admission that stale stamp re-appears in list_pending_capture_requests (which
-- filters on state = 'active' AND capture_request_state = 'requested'), putting a request nobody
-- made back into the admin's approval queue.
--
-- This clause MUST be state-scoped, and that is not inconsistent with clause A: (false,
-- 'requested') on an ACTIVE membership is a perfectly legitimate outstanding ask, so an unscoped
-- sweep here would silently cancel real pending requests. Scoping to "not active" is what makes
-- "abandoned" distinguishable from "outstanding". can_capture is not in the predicate because both
-- exit RPCs already forced it to false, and because cancel_capture_request establishes that a
-- grant and a request can legitimately coexist.
--
-- The scope is `state <> 'active'`, NOT `state in ('left','removed')`. The narrower form leaves a
-- reachable row behind: a member who exits while 'requested' and then RE-JOINS before this
-- migration runs lands in 'pending', because join_click's ON CONFLICT path revives 'left' ->
-- 'pending' and writes state ONLY. That row is missed by the narrow predicate (not an exit state)
-- and by clause A (stamp is not 'approved'/'self_granted'), so the phantom request survives the
-- sweep and re-enters list_pending_capture_requests the moment an admin admits them — the exact
-- symptom this clause exists to clear. Worse, coverage would then depend on whether the member
-- happened to re-join before or after apply time, which is not a property a residue sweep should
-- have. Including 'pending' is provably safe rather than merely likely-safe: request_capture is
-- the ONLY writer of 'requested' and its UPDATE carries `and state = 'active'`, so a non-active
-- membership can never hold that stamp legitimately, in any state. membership.state is NOT NULL
-- and its enum is exactly (pending, active, left, removed), so `<> 'active'` is total.
update public.membership
   set capture_request_state = 'none'
 where capture_request_state = 'requested'
   and state <> 'active';

-- NOT SWEPT, ON PURPOSE:
--   (true, 'requested')  -- cancel_capture_request documents this as a designed state: a
--                           grandfathered (true, 'none') holder may still raise a request.
--   (true, 'declined')   -- a genuine lying stamp, reachable via accept_capture (which never
--                           writes the stamp) and via decline_capture (which has no can_capture
--                           guard). A backfill cannot tell whether the grant or the decline is the
--                           truth, so this one is fixed in accept_capture, not here.
--   (true, 'none')       -- grandfathered pre-stamp grants; 33 live rows, all legitimate.
--
--   (state <> 'active', false, 'declined') -- ILLEGITIMATE, and still not swept. decline_capture
--                           writes 'declined' only `where ... and state = 'active'`, so a left or
--                           removed membership cannot have been declined where it stands: it was
--                           declined while active and then exited, back when neither exit RPC
--                           touched the stamp. That is provably illegitimate by the SAME argument
--                           clause B rests on for 'requested' — one writer, and that writer requires
--                           'active' — so the symmetry is deliberate and this is the line where it
--                           stops. It stays because capture_request_state is the ONLY persisted
--                           record of an admin's decision: approve_capture and decline_capture write
--                           no audit_log row (_audit_append is called by bulk_approve, bulk_reject,
--                           delete_person and record_biometric_verification only), so erasing it
--                           destroys the sole trace that an admin ever ruled on the request, for a
--                           row that wedges nobody and enqueues nothing: request_capture moves out
--                           of ('none', 'declined'), so a re-admitted member can simply ask again,
--                           and list_pending_capture_requests never reads 'declined'. That is the
--                           cost this file already refuses to pay for clause A, and refusing it here
--                           too is the consistent call, not an oversight. Zero such rows on staging
--                           (no 'pending' or 'left' memberships at all, and the single 'removed' row
--                           is the (false, 'approved') clause A repairs), so naming it changes no
--                           counts and moves no rows.
--
-- NOT SWEPT, AND NOT SWEEPABLE — the one residue this migration genuinely cannot reach:
--   (active, false, 'requested') where the 'requested' is ABANDONED rather than outstanding, i.e.
--   the member exited while requested, re-joined, AND was already re-admitted to 'active' before
--   this migration ran. Once the membership is active again the phantom is byte-identical to a
--   genuine ask, so no predicate can separate them and any sweep that tried would cancel real
--   requests. Clause B above closes the window for every row that has not yet been re-admitted
--   (including 'pending'), which is why the widened scope matters; a row that already crossed back
--   into 'active' stays, and is harmless beyond one spurious entry in the admin's approval queue
--   that the admin can decline. Zero such rows exist on staging today (no 'pending' or 'left'
--   memberships at all — the table is 38 active plus 1 removed).

-- ===========================================================================
-- 4. Refresh the column comment so it names the EXIT reset alongside the withdrawal acts.
-- ===========================================================================
--
-- Comments track the code (house rule): 0084's version of this comment enumerated the four
-- request/grant withdrawal acts and said nothing about what a membership EXIT does to the stamp —
-- which, until this migration, was "nothing at all", and is now "resets it to none". The five
-- permitted values are unchanged and no constraint is touched: this is a comment refresh only,
-- idempotent on a re-run.
comment on column public.membership.capture_request_state is
    'data-model.md §7.4 / ADR-0025 — where the member is in the photographer request-and-approve cycle: none (no request) | requested (asked, awaiting an admin) | approved (a member asked and an admin granted; can_capture true) | declined (an admin turned it down; may re-request) | self_granted (an ADMIN granted the role to their OWN membership in one act — migration 0083 / ADR-0025 §6; distinct from approved ON PURPOSE so an audit trail can tell a self-grant from a peer-reviewed grant). The photographer role is request-and-approve, NEVER auto-granted on admission. Its SUBJECT may withdraw unilaterally at either stage: an outstanding REQUEST with cancel_capture_request (migration 0084 / ADR-0025 §6.5 — resets this column and leaves can_capture alone), and a GRANT IN FORCE with relinquish_capture (migration 0083). The admin-side counterparts are decline_capture (the request) and revoke_capture (the grant). A membership EXIT also resets this column to none — leave_click and remove_member (migration 0099) clear it in the same statement that clears can_capture, because an exit that dropped the grant and kept the stamp left the member permanently wedged on re-join (request_capture only moves out of none/declined) and re-surfaced abandoned requests in the admin queue. This column is only ever read together with can_capture: (false, approved) and (false, self_granted) are ILLEGITIMATE by construction — approve_capture and self_grant_capture are the only writers of those two values and both set can_capture = true in the same statement. Decoupled from the deferred billing licence (migration 0007 / ADR-0012), which is untouched.';
