-- 0083_self_capture_control.sql
--
-- THE PHOTOGRAPHER ROLE, FROM THE SUBJECT'S SIDE: RELINQUISH IT, OR (AS AN ADMIN) SELF-GRANT IT.
-- Implements docs/data-model.md §6.1 / §7.4 — see docs/adr/0025-photographer-role-request-and-approve.md §6.
-- Normative half: PROTOCOL.md §6.2.1 in the separate public myclick-protocol repo (landed first,
-- per "protocol spec first, code second").
--
-- ---------------------------------------------------------------------------------------------
-- WHY: A CONSENT ITS SUBJECT CANNOT WITHDRAW IS NOT A CONSENT
-- ---------------------------------------------------------------------------------------------
-- ADR-0025 grounds the photographer role in the member's OWN affirmative act — that is what makes
-- can_capture mean "eligibility AND the member's own consent to the role" rather than something that
-- happens TO you when you are admitted. But until now the only ways OUT were admin-scoped:
--   * revoke_capture (0065) — an ADMIN removes someone else's grant, or
--   * leave_click     (0031) — the member quits the Click entirely.
-- A photographer who simply no longer wanted the role had to ask an admin, or leave. That is a hole in
-- the consent story ADR-0025 exists to tell (POPIA s.11(2)(b) / GDPR Art. 7(3): withdrawal must be as
-- easy as giving it), and the app's own opt-in disclosure ALREADY promises otherwise — the photographer
-- consent dialog says "You can stop being a photographer whenever you like." relinquish_capture makes
-- that sentence true.
--
-- The asymmetry with acquisition is deliberate, not an oversight: it takes TWO parties to start
-- processing other people's children's faces, and ONE to stop. The two-party handshake protects a member
-- FROM an admin; it has no business standing between them and the exit.
--
-- ---------------------------------------------------------------------------------------------
-- THE ADMIN CARVE-OUT, AND WHY THE RECORD STILL HAS TO DISTINGUISH IT
-- ---------------------------------------------------------------------------------------------
-- The two-party rule protects a MEMBER from an ADMIN. Where one principal holds BOTH roles — an admin
-- acquiring the role for their OWN membership — there is no second party to protect, and making that
-- admin file a request with themselves and then approve it manufactures no consent. So an admin gets NO
-- waiting state: self_grant_capture flips straight to granted.
--
-- ONE CALL, NOT request_capture + approve_capture BACK TO BACK. That would be two round-trips and not
-- atomic; a failure between them strands the admin in 'requested', where they would see THEMSELVES in
-- their own "Wants to be a photographer" queue. The house rule "no exception-driven control flow —
-- idempotent APIs, state stamps, or RPCs" points at one call.
--
-- THE CARVE-OUT IS ON THE PROCEDURE, NEVER THE RECORD. A self-grant stamps a NEW, DISTINCT value —
-- 'self_granted' — never 'approved'. This is what keeps the carve-out honest: 'approved' means A MEMBER
-- ASKED AND AN ADMIN SAID YES, and an admin's self-grant is not that. A school reconstructing who was
-- authorised to photograph on its premises, and on whose say-so, must be able to tell the two apart.
-- Collapsing them into 'approved' would make an admin's self-grant indistinguishable from a peer-reviewed
-- grant in the audit trail.
--
-- ---------------------------------------------------------------------------------------------
-- NO CRYPTO. NO KEY MATERIAL. NO ROTATION.
-- ---------------------------------------------------------------------------------------------
-- Both RPCs are membership-attribute flips, exactly like the acquisition path. Neither distributes key
-- material, mints a GroupKeyVersion, or sets click.needs_rotation. A reader might expect symmetry with
-- remove_member's rotation (PROTOCOL.md §6.4) — it does NOT hold, because the two acts remove different
-- things. Removal takes away MEMBERSHIP, and with it the entitlement to decrypt the roster at all, so the
-- key that member holds must stop being current. Relinquishment takes away only the right to CAPTURE
-- UNDER the Click; the relinquisher REMAINS a member, remains entitled to the roster they were admitted
-- to, and legitimately keeps the group key they already hold. Rotating would re-wrap an entire school
-- Click for no change in who may decrypt what — and would make a member's own withdrawal expensive
-- enough to discourage offering it. Same for the admin-side revoke_capture (0065), which also does not
-- rotate. Rotation stays reserved for a member LEAVING or BEING REMOVED.
--
-- ---------------------------------------------------------------------------------------------
-- CONVENTIONS (data-model.md §7.1, matching 0058 / 0064 / 0065)
-- ---------------------------------------------------------------------------------------------
-- SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE granted to authenticated only
-- (revoked from public + anon). Idempotent, state-stamped; failures fail loud. Additive + idempotent:
-- create or replace only, and the CHECK widening is guarded so a re-run is a no-op. NO destructive
-- UPDATE, no backfill: every existing grant and every existing request state is left exactly as it is
-- (ADR-0025 §4, the grandfather, is untouched).

-- ===========================================================================
-- 1. STORAGE — widen the capture_request_state CHECK to admit 'self_granted'.
-- ===========================================================================
--
-- The fifth value. The four existing ones are unchanged:
--   * none         — no outstanding request (the default for every membership).
--   * requested    — the member asked; awaiting an admin's decision.
--   * approved     — an admin approved a member's request; can_capture is true.
--   * declined     — an admin turned the request down; the member may ask again.
--   * self_granted — an ADMIN granted the role to their OWN membership, in one act, with no request and
--                    no second party (there was none to consult). can_capture is true. Deliberately NOT
--                    'approved': the audit trail must distinguish "granted themselves" from
--                    "asked, and an admin said yes".
--
-- Drop-and-recreate is the established pattern for widening a CHECK here (migration 0064 lines 8-20 does
-- exactly this for approval_notification_delivery.kind). `drop constraint if exists` + `add constraint`
-- is idempotent on a re-run. The column itself is only re-asserted defensively (0058 added it) so this
-- file can be applied to a database built piecemeal on the staging branch.
alter table public.membership
    add column if not exists capture_request_state text not null default 'none';

alter table public.membership
    drop constraint if exists membership_capture_request_state_check;

alter table public.membership
    add constraint membership_capture_request_state_check
    check (capture_request_state in ('none', 'requested', 'approved', 'declined', 'self_granted'));

comment on column public.membership.capture_request_state is
    'data-model.md §7.4 / ADR-0025 — where the member is in the photographer request-and-approve cycle: none (no request) | requested (asked, awaiting an admin) | approved (a member asked and an admin granted; can_capture true) | declined (an admin turned it down; may re-request) | self_granted (an ADMIN granted the role to their OWN membership in one act — migration 0083 / ADR-0025 §6; distinct from approved ON PURPOSE so an audit trail can tell a self-grant from a peer-reviewed grant). The photographer role is request-and-approve, NEVER auto-granted on admission; its SUBJECT may withdraw it unilaterally (relinquish_capture). Decoupled from the deferred billing licence (migration 0007 / ADR-0012), which is untouched.';

-- ===========================================================================
-- 2. relinquish_capture(click_id) — the MEMBER withdraws their OWN role. [is_member]
-- ===========================================================================
--
-- SELF-SCOPED and MEMBER-gated — deliberately NOT is_admin. No admin approves this and no admin can
-- block it; that is the whole point (see the header). The caller acts only on their own membership:
-- auth.uid() is the predicate, so there is no target-account parameter to abuse.
--
-- Resets capture_request_state to 'none', NOT 'declined'. The member was not turned down by anyone, and
-- 'none' is the state request_capture moves OUT OF (none/declined -> requested), so they can ask again
-- later without an admin first having to clear a state the member caused themselves. Matches what
-- revoke_capture (0065) resets to.
--
-- Idempotent: a member who is not currently a photographer matches no rows and this is a silent no-op —
-- a state-stamped move, not exception-driven control flow. Notifies nobody (matching revoke_capture;
-- there is no counterparty owed a push — the actor IS the subject). Does NOT remove the member from the
-- Click (leave_click is a separate act, and it DOES raise needs_rotation; this does not). No crypto in
-- SQL and no rotation — see the header.
create or replace function public.relinquish_capture(
    p_click_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'relinquish_capture: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'relinquish_capture: caller is not an active member of %', p_click_id;
    end if;

    -- State-stamped and self-scoped: the caller's OWN active membership only, and only while it
    -- actually holds the grant. Resets to 'none' because request_capture moves out of
    -- ('none', 'declined') — so the member can ask again with no admin having to clear anything.
    update public.membership
       set can_capture           = false,
           capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and can_capture = true;
end;
$$;

comment on function public.relinquish_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 §6 / PROTOCOL.md §6.2.1 — the MEMBER withdraws their OWN photographer grant: flips can_capture = false and resets capture_request_state -> none (not declined — they were not turned down, and none is what lets request_capture work again). SELF-SCOPED and is_member-gated, deliberately NOT is_admin: no admin approves it and no admin can block it, because a consent its subject cannot withdraw is not a consent (POPIA s.11(2)(b) / GDPR Art. 7(3)). Acts only on an active member who currently holds the grant; idempotent silent no-op otherwise. Notifies nobody. Does NOT remove the member (leave_click is separate). Distributes no key material and triggers NO group-key rotation — the relinquisher stays a member and legitimately keeps the group key. No crypto in SQL.';

revoke execute on function public.relinquish_capture(uuid) from public, anon;
grant  execute on function public.relinquish_capture(uuid)  to authenticated;

-- ===========================================================================
-- 3. self_grant_capture(click_id) — an ADMIN grants the role to THEMSELVES. [is_admin]
-- ===========================================================================
--
-- ADMIN-gated and SELF-SCOPED: it can only ever reach the caller's own membership (auth.uid() in the
-- predicate, no target-account parameter). Granting the role to ANOTHER account still requires that
-- member's own outstanding request plus approve_capture — this carve-out does not widen that path by one
-- inch.
--
-- FAILS LOUD for a non-admin, rather than a silent no-op. That is a deliberate departure from the
-- idempotent-no-op shape the sibling RPCs use for their row predicates: a non-admin reaching this
-- function is a CLIENT BUG (the UI must not offer the affordance), and the house rule is that
-- load-bearing failures fail loud rather than degrade silently. A silent no-op here would leave the
-- client believing it had granted a biometric-processing capability when it had not.
--
-- Accepts ANY prior capture_request_state, including 'declined' and 'requested'. The 'requested' case is
-- real and worth naming: an ordinary member asks for the role, is then promoted to admin, and now
-- self-grants — which correctly clears them from their own approval queue in the same statement. The row
-- predicate is can_capture = false, so an admin who already holds the role matches no rows and this is an
-- idempotent no-op (their existing state stamp — 'approved' from a genuine peer approval, or a
-- grandfathered grant — is NOT overwritten with 'self_granted', which would rewrite history).
--
-- No crypto in SQL and no rotation — see the header.
create or replace function public.self_grant_capture(
    p_click_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'self_grant_capture: no authenticated principal';
    end if;
    if not public.is_admin(p_click_id) then
        raise exception 'self_grant_capture: caller is not an admin of %', p_click_id;
    end if;

    -- State-stamped and self-scoped: the caller's OWN active membership only, and only while it does
    -- NOT already hold the grant — so an admin who already holds it keeps their existing stamp
    -- ('approved' from a genuine peer approval, or a grandfathered grant) rather than having it
    -- rewritten to 'self_granted', which would falsify the record.
    update public.membership
       set can_capture           = true,
           capture_request_state = 'self_granted'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and can_capture = false;
end;
$$;

comment on function public.self_grant_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 §6 / PROTOCOL.md §6.2.1 — an ADMIN grants the photographer role to their OWN membership in ONE ATOMIC ACT: flips can_capture = true and stamps capture_request_state -> self_granted. No request, no waiting state: the two-party rule protects a member FROM an admin, and where one principal holds both roles there is no second party to protect. is_admin-gated and it RAISES for a non-admin (a client bug must fail loud, not no-op silently). SELF-SCOPED — it cannot reach another account; granting to someone else still needs their own request + approve_capture. Stamps self_granted and NEVER approved, so an audit trail can distinguish an admin granting themselves from a member who asked and an admin who said yes. Accepts any prior state including requested (correctly clearing a since-promoted admin from their own queue) and declined. Idempotent no-op when the caller already holds the grant, leaving their existing state stamp intact. Distributes no key material and triggers NO group-key rotation. No crypto in SQL.';

revoke execute on function public.self_grant_capture(uuid) from public, anon;
grant  execute on function public.self_grant_capture(uuid)  to authenticated;
