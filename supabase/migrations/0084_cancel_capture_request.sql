-- 0084_cancel_capture_request.sql
--
-- THE PHOTOGRAPHER REQUEST, FROM THE SUBJECT'S SIDE: TAKE IT BACK BEFORE AN ADMIN ANSWERS IT.
-- Implements docs/data-model.md §6.1 / §7.4 — see docs/adr/0025-photographer-role-request-and-approve.md §6.5.
-- Normative half: PROTOCOL.md §6.2.1 in the separate public myclick-protocol repo (landed first,
-- per "protocol spec first, code second").
--
-- ---------------------------------------------------------------------------------------------
-- WHY: 0083 GAVE THE SUBJECT A WAY OUT OF A GRANT, AND LEFT THEM STUCK ONE STEP EARLIER
-- ---------------------------------------------------------------------------------------------
-- relinquish_capture (0083) let a photographer give up a grant they held. It did nothing for the member
-- who had ASKED and was still WAITING. Having requested the role, they could not un-ask: the only route
-- out was to wait for an admin to grant them a biometric-processing role they had already decided against,
-- and then immediately relinquish it — a round trip THROUGH the capability, which is an absurd thing to
-- require of someone whose entire point is that they no longer want it.
--
-- That is the same defect ADR-0025 §6.1 names (a consent its subject cannot withdraw is not a consent —
-- POPIA s.11(2)(b) / GDPR Art. 7(3)), one state earlier in the cycle. The asking is itself the
-- data-subject's affirmative act, so the subject must be able to take it back while it is still merely
-- an act of asking.
--
-- Surface consequence: the 'awaiting' state previously offered the member NO affordance at all — a
-- disabled toggle and the line "Waiting for an admin.", with nothing to act on.
--
-- ---------------------------------------------------------------------------------------------
-- WHY A SEPARATE RPC, AND NOT A WIDENED relinquish_capture
-- ---------------------------------------------------------------------------------------------
-- The two acts operate on DIFFERENT OBJECTS: relinquishment ends a GRANT IN FORCE; cancellation ends a
-- REQUEST THAT NEVER BECAME ONE. Collapsing them is not merely inelegant — it is unsafe, and this is the
-- one deliberate departure from mirroring 0083 line-for-line:
--
--   relinquish_capture writes can_capture = false. THIS FUNCTION MUST NOT TOUCH can_capture AT ALL.
--
-- A membership holding a genuine grant AND an outstanding request is REACHABLE. request_capture (0058)
-- gates only on `capture_request_state in ('none', 'declined')` and does NOT require can_capture = false
-- (its own comment says "can_capture is NOT touched here"). So a GRANDFATHERED photographer — grant held,
-- request state 'none' (ADR-0025 §4) — who taps the request affordance lands on can_capture = true with
-- state 'requested'. A cancel that also cleared can_capture would SILENTLY STRIP a real photographer grant
-- that member still holds and still consents to. Giving THAT up is relinquish_capture's act, not this one.
--
-- One overloaded RPC whose effect depends on which of two orthogonal fields happens to be set is also
-- exactly the shape the house rule "no exception-driven control flow — idempotent APIs, state stamps, or
-- RPCs" pushes away from.
--
-- ---------------------------------------------------------------------------------------------
-- 'none', NEVER 'declined'
-- ---------------------------------------------------------------------------------------------
-- 'declined' is an ADMIN'S DECISION. Stamping it here would attribute the act to an admin who never made
-- one, and would corrupt exactly the audit trail ADR-0025 works to keep honest — the same reasoning that
-- makes 'self_granted' a distinct value from 'approved' in 0083, read from the other side. A school
-- reconstructing who decided what, and on whose say-so, must not find a decline nobody issued. It would
-- also mis-serve the member, who would then be shown "An admin declined — you can ask again" for a
-- decision that was in fact their own. 'none' is additionally the state request_capture moves OUT OF, so
-- it is what lets them ask again later. Matches what relinquish_capture (0083) and revoke_capture (0065)
-- reset to.
--
-- ---------------------------------------------------------------------------------------------
-- NO CRYPTO. NO KEY MATERIAL. NO ROTATION. NOTIFIES NOBODY.
-- ---------------------------------------------------------------------------------------------
-- A membership-attribute flip on ONE column. It distributes no key material, mints no GroupKeyVersion,
-- and does not set click.needs_rotation. Nothing about who may decrypt what changes: the member was never
-- granted anything, and remains a member holding the group key they were admitted with. Rotation stays
-- reserved for a member LEAVING or BEING REMOVED (PROTOCOL.md §6.4).
--
-- NOTIFIES NOBODY — matching relinquish_capture (0083) and revoke_capture (0065), which both say so in
-- their own comments. There is no counterparty owed a push: no admin had yet acted, nothing is ever
-- dispatched about a request while it waits, and list_pending_capture_requests (0058) is a LIVE READ of
-- the membership rows — so a cancelled request simply stops appearing in the admin's queue. NO new
-- notification kind, and NO retraction of an approval_notification_delivery row (0063): there is no
-- delivery record to retract.
--
-- ---------------------------------------------------------------------------------------------
-- CONVENTIONS (data-model.md §7.1, matching 0058 / 0064 / 0065 / 0083)
-- ---------------------------------------------------------------------------------------------
-- SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE granted to authenticated only
-- (revoked from public + anon). Idempotent, state-stamped; failures fail loud. Additive + idempotent:
-- create or replace only. NO CHECK WIDENING — 'none' is already admitted by the constraint 0083 last
-- rewrote, so this file adds no value to it and touches no constraint. NO destructive UPDATE and no
-- backfill: every existing grant and every existing request state is left exactly as it is.

-- ===========================================================================
-- 1. cancel_capture_request(click_id) — the MEMBER withdraws their OWN outstanding request. [is_member]
-- ===========================================================================
--
-- SELF-SCOPED and MEMBER-gated — deliberately NOT is_admin, for the same reason as relinquish_capture:
-- no admin approves this and no admin can block it. The caller acts only on their own membership;
-- auth.uid() is in the predicate, so there is NO target-account parameter to abuse. Cancelling someone
-- else's request is not this function's job (an admin turning one down is decline_capture, 0058).
--
-- Writes capture_request_state = 'none' AND NOTHING ELSE. can_capture is deliberately absent from the
-- SET list — see the header; touching it would silently strip a grandfathered photographer's real grant.
--
-- Idempotent: a member with no outstanding request matches no rows and this is a silent no-op — a
-- state-stamped move, not exception-driven control flow. Requiring state = 'requested' in the predicate
-- is also what keeps the act honest: it can only ever end a request that was actually outstanding, and
-- can never rewrite an 'approved', 'declined' or 'self_granted' stamp back to 'none' and erase how a
-- capability arose.
create or replace function public.cancel_capture_request(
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
        raise exception 'cancel_capture_request: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'cancel_capture_request: caller is not an active member of %', p_click_id;
    end if;

    -- State-stamped and self-scoped: the caller's OWN active membership only, and only while it
    -- actually holds an OUTSTANDING request. can_capture is NOT in the SET list on purpose — a
    -- membership can hold a genuine grant AND a later request at once (request_capture does not
    -- require can_capture = false), and clearing it here would strip a capability the member still
    -- holds. Resets to 'none' because request_capture moves out of ('none', 'declined') — so the
    -- member can ask again with no admin having to clear anything.
    update public.membership
       set capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and capture_request_state = 'requested';
end;
$$;

comment on function public.cancel_capture_request(uuid) is
    'data-model.md §7.4 / ADR-0025 §6.5 / PROTOCOL.md §6.2.1 — the MEMBER withdraws their OWN outstanding photographer request before any admin has acted: resets capture_request_state -> none and LEAVES can_capture UNTOUCHED. SELF-SCOPED and is_member-gated, deliberately NOT is_admin: no admin approves it and no admin can block it, because a consent its subject cannot withdraw is not a consent (POPIA s.11(2)(b) / GDPR Art. 7(3)) — which holds for the asking as much as for the grant. Acts only on an active member whose request is actually outstanding (state = requested); idempotent silent no-op otherwise, and it can never rewrite an approved/declined/self_granted stamp. Resets to none and NEVER declined — declined is an ADMIN''S decision, and stamping it here would attribute the act to an admin who never made one and corrupt the audit trail. MUST NOT touch can_capture: request_capture does not require can_capture = false, so a grandfathered photographer who taps the request affordance holds a genuine grant AND an outstanding request, and clearing it here would silently strip a capability they still hold (giving THAT up is relinquish_capture). Distinct from decline_capture (an admin turning the same request down) and from relinquish_capture (which ends a grant in force). Notifies nobody — nothing is dispatched about a waiting request and the admin queue is a live read. Distributes no key material and triggers NO group-key rotation. No crypto in SQL.';

revoke execute on function public.cancel_capture_request(uuid) from public, anon;
grant  execute on function public.cancel_capture_request(uuid)  to authenticated;

-- ===========================================================================
-- 2. Refresh the column comment so it names all THREE withdrawal acts.
-- ===========================================================================
--
-- Comments track the code (house rule): 0083's version of this comment named relinquish_capture as the
-- subject's only way out, which this migration makes incomplete. The five permitted values are unchanged
-- and no constraint is touched — this is a comment refresh only, idempotent on a re-run.
comment on column public.membership.capture_request_state is
    'data-model.md §7.4 / ADR-0025 — where the member is in the photographer request-and-approve cycle: none (no request) | requested (asked, awaiting an admin) | approved (a member asked and an admin granted; can_capture true) | declined (an admin turned it down; may re-request) | self_granted (an ADMIN granted the role to their OWN membership in one act — migration 0083 / ADR-0025 §6; distinct from approved ON PURPOSE so an audit trail can tell a self-grant from a peer-reviewed grant). The photographer role is request-and-approve, NEVER auto-granted on admission. Its SUBJECT may withdraw unilaterally at either stage: an outstanding REQUEST with cancel_capture_request (migration 0084 / ADR-0025 §6.5 — resets this column and leaves can_capture alone), and a GRANT IN FORCE with relinquish_capture (migration 0083). The admin-side counterparts are decline_capture (the request) and revoke_capture (the grant). Decoupled from the deferred billing licence (migration 0007 / ADR-0012), which is untouched.';
