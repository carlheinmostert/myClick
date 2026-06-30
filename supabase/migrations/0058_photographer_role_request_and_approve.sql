-- 0058_photographer_role_request_and_approve.sql
--
-- THE PHOTOGRAPHER ROLE IS REQUEST-AND-APPROVE, NEVER AUTO-GRANTED ON ADMISSION.
-- Implements docs/data-model.md §6.1 / §7.4 — see docs/adr/0025-photographer-role-request-and-approve.md.
--
-- ---------------------------------------------------------------------------------------------
-- THE CONSENT BOUNDARY THIS RESTORES
-- ---------------------------------------------------------------------------------------------
-- The photographer role (can_capture = true) means "this account takes photos UNDER this Click",
-- which runs the biometric recognition pipeline. The founding-brief domain model (CLAUDE.md,
-- "Member") is explicit that this is a TWO-SIDED grant — an admin proposes, the member must
-- EXPLICITLY accept — precisely because admins must not be able to drop people into a
-- biometric-processing role without their consent (POPIA / GDPR legitimate-interest hook).
--
-- Migration 0026 (ADR-0012), fixing a different bug — recognition was 100% dark because the
-- deferred billing gate left can_capture FALSE everywhere — over-corrected: it made admission of
-- a peer/family member AUTO-GRANT can_capture = true. That lit recognition up, but it also meant
-- that being ADMITTED to a symmetric Click silently made you a photographer, with no request and
-- no consent step. ADR-0025 separates the two ideas again, this time correctly:
--   * ADMISSION grants MEMBERSHIP ONLY (state -> active). can_capture starts FALSE for ALL
--     categories. Being let into a Click does not make you a photographer.
--   * The PHOTOGRAPHER ROLE is requested by the member (request_photographer_role) and granted by
--     an admin (approve_photographer_role), or turned down (decline_photographer_role). Only an
--     admin's approval flips can_capture = true — a request alone never does.
--
-- THE ONE EXCEPTION, UNCHANGED: create_click keeps the CREATOR at can_capture = true. The creator
-- is the owner/admin of a Click they just made and is a photographer under it by construction;
-- there is no one to request from. (Same as 0026 / 0023.)
--
-- ---------------------------------------------------------------------------------------------
-- GRANDFATHER: EXISTING can_capture = true ROWS ARE NOT TOUCHED
-- ---------------------------------------------------------------------------------------------
-- This migration does NOT revoke any existing grant. Every membership that already holds
-- can_capture = true — every creator, and every peer/family member 0026's admission/backfill made
-- a photographer — KEEPS it. We change only the FORWARD behaviour (new admissions no longer
-- auto-grant) and add the request/approve machinery. There is no UPDATE that clears can_capture
-- anywhere in this file. Re-deriving and revoking grandfathered grants is deliberately out of
-- scope (it would surprise existing members mid-beta); a later migration could tighten it if the
-- founders decide to, but that is a separate, deliberate act — see ADR-0025 §Reversibility.
--
-- ---------------------------------------------------------------------------------------------
-- DECOUPLED FROM BILLING — propose_capture / accept_capture (migration 0007) ARE UNTOUCHED
-- ---------------------------------------------------------------------------------------------
-- The new request/approve flow does NOT call the licence gate (_licence_applies_to_click) and does
-- NOT touch the billing machinery. propose_capture, accept_capture, apply_capture_licence and
-- _licence_applies_to_click stay exactly as migration 0007 left them — the PARKED billing overlay
-- (ADR-0012 §3), which returns when a paid tier ships with StoreKit as a gate on whether an
-- ELIGIBLE photographer may fire the shutter under a non-family Click. Two distinct layers:
--   * eligibility / role   — "is this account a photographer in this Click?" (THIS migration,
--                            request + admin approval, free, no licence).
--   * licence / shutter    — "may this photographer actually fire the shutter under a non-family
--                            Click?" (the deferred billing overlay, untouched).
-- can_capture now means BOTH eligibility AND the member's own consent to the role (they requested
-- it; an admin approved it). It does NOT mean "licensed to fire the shutter" — that stays separate.
--
-- ---------------------------------------------------------------------------------------------
-- CONVENTIONS (data-model.md §7.1, matching 0007 / 0017 / 0023 / 0026)
-- ---------------------------------------------------------------------------------------------
-- SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE granted to authenticated
-- only (revoked from public + anon). Idempotent, state-stamped; failures fail loud. Additive +
-- idempotent: add column if not exists + create or replace only. NO destructive UPDATE. Re-applying
-- this migration over objects built piecemeal on the staging branch is a no-op.

-- ===========================================================================
-- 1. STORAGE — the durable per-membership request state.
-- ===========================================================================
--
-- capture_request_state records where a member is in the request-and-approve cycle, so the state
-- survives reload and a member can't re-request while one is already pending. Four values:
--   * none      — no outstanding request (the default for every membership).
--   * requested — the member asked to be a photographer; awaiting an admin's decision.
--   * approved  — an admin approved; can_capture is now true. (Terminal-but-resettable: a later
--                 removal of the role can return it to none.)
--   * declined  — an admin turned the request down. The member may request again (-> requested).
-- It is a plain text column with a CHECK rather than a new enum type, so re-applying the migration
-- is a trivial idempotent `add column if not exists` (adding an enum value is not idempotent the
-- same way). Default 'none', NOT NULL, fail-closed.
alter table public.membership
    add column if not exists capture_request_state text not null default 'none';

do $$
begin
    -- Idempotent CHECK add — guarded so a re-run does not error on the existing constraint.
    if not exists (
        select 1 from pg_constraint
        where conname = 'membership_capture_request_state_check'
          and conrelid = 'public.membership'::regclass
    ) then
        alter table public.membership
            add constraint membership_capture_request_state_check
            check (capture_request_state in ('none', 'requested', 'approved', 'declined'));
    end if;
end$$;

comment on column public.membership.capture_request_state is
    'data-model.md §7.4 / ADR-0025 — where the member is in the photographer request-and-approve cycle: none (no request) | requested (asked, awaiting an admin) | approved (admin granted; can_capture now true) | declined (admin turned it down; may re-request). The photographer role is request-and-approve, NEVER auto-granted on admission. Decoupled from the deferred billing licence (migration 0007 / ADR-0012), which is untouched.';

-- ===========================================================================
-- 2. admit_member — admission grants MEMBERSHIP ONLY (can_capture stays false, all categories).
-- ===========================================================================
--
-- Based on the LATEST admit_member (migration 0026). The change vs 0026: admission NO LONGER sets
-- can_capture by category. A freshly-admitted member is a MEMBER, not a photographer, in EVERY
-- category — peer, family and school alike. The photographer role is acquired afterwards via
-- request_photographer_role + approve_photographer_role (below). Everything else — the is_admin
-- gate, the idempotent pending->active state stamp, the no-crypto-in-SQL contract (the admin device
-- distributes the group key) — is identical to 0026/0017.
--
-- NOTE the WHERE clause does NOT touch can_capture, so a re-admit of someone already a photographer
-- (an idempotent no-op on a non-pending row anyway) never clears their grant — the grandfather
-- guarantee holds at the RPC level too.
create or replace function public.admit_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'admit_member: caller is not an admin of %', p_click_id;
    end if;

    -- Idempotent: a non-pending member (already active / left / removed / absent) matches no rows
    -- and is a silent no-op. Admission flips pending -> active; the admin device then distributes
    -- the group key. can_capture is NOT set here (ADR-0025): being admitted grants MEMBERSHIP ONLY,
    -- in EVERY category — the photographer role is request-and-approve (request_photographer_role +
    -- approve_photographer_role), never auto-granted on admission. The deferred billing licence
    -- (migration 0007 / ADR-0012) is untouched and not consulted.
    update public.membership
       set state = 'active'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'pending';
end;
$$;

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 / ADR-0025 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). Grants MEMBERSHIP ONLY: can_capture is NOT set (stays false in EVERY category) — the photographer role is request-and-approve (request_photographer_role + approve_photographer_role), never auto-granted on admission. The deferred billing licence (migration 0007 / ADR-0012) is untouched. The group-key distribution is the admin device''s job (GroupKeyService + distribute_group_key); this RPC only flips state.';

-- ===========================================================================
-- 3. request_photographer_role(click_id) — the MEMBER asks to be a photographer. [self]
-- ===========================================================================
--
-- The member side of the two-sided grant. The caller must be an ACTIVE member of the Click (you
-- request the role for yourself; you cannot request on anyone else's behalf — the caller IS the
-- subject, via auth.uid()). Stamps capture_request_state -> 'requested'. Does NOT flip can_capture
-- (only an admin's approval does). Idempotent + state-stamped:
--   * already 'requested'  -> no-op (a re-request while pending is harmless).
--   * already 'approved'   -> no-op (already a photographer; nothing to ask for).
--   * 'none' or 'declined' -> -> 'requested' (a declined member may ask again).
-- Does NOT consult the billing licence — decoupled from billing (ADR-0025 / ADR-0012).
create or replace function public.request_photographer_role(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'request_photographer_role: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'request_photographer_role: caller is not an active member of %', p_click_id;
    end if;

    -- State-stamped: move to 'requested' only from a non-pending, non-approved state. An
    -- already-approved photographer stays approved (no-op); an already-requested member stays
    -- requested (no-op). A declined member may ask again. can_capture is NOT touched here.
    update public.membership
       set capture_request_state = 'requested'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and capture_request_state in ('none', 'declined');
end;
$$;

comment on function public.request_photographer_role(uuid) is
    'data-model.md §7.4 / ADR-0025 — the MEMBER asks to become a photographer in a Click (capture_request_state -> requested). Self-scoped (caller is the subject, via auth.uid()); is_member-gated. Does NOT flip can_capture — only an admin''s approve_photographer_role does. Idempotent + state-stamped (no-op when already requested/approved; a declined member may re-request). Decoupled from the deferred billing licence (migration 0007 / ADR-0012), which is untouched.';

-- ===========================================================================
-- 4. approve_photographer_role(click_id, account_id) — an ADMIN grants the role. [is_admin]
-- ===========================================================================
--
-- The admin side of the two-sided grant. Admin-gated. Flips the TARGET member's can_capture = true
-- and stamps capture_request_state -> 'approved'. The target must be an ACTIVE member of the Click
-- who has an OUTSTANDING request (capture_request_state = 'requested') — an admin approves a request
-- that was actually made, never conjures the role onto a member who didn't ask (that would re-create
-- the consent gap ADR-0025 closes). Idempotent: an already-approved member matches the predicate's
-- 'requested' guard with no rows and is a no-op.
--
-- Does NOT consult or require a billing licence (ADR-0025 / ADR-0012): granting the photographer
-- ROLE is free and decoupled from the deferred shutter-licence overlay. No crypto in SQL — the role
-- is a membership attribute; recognition keying is unaffected.
create or replace function public.approve_photographer_role(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'approve_photographer_role: caller is not an admin of %', p_click_id;
    end if;

    -- Grant only on an OUTSTANDING request from an ACTIVE member. Idempotent: an already-approved
    -- (or never-requested) member matches no rows and is a silent no-op. Flips can_capture = true
    -- and stamps the request 'approved'. No licence check (decoupled from billing).
    update public.membership
       set can_capture           = true,
           capture_request_state = 'approved'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and capture_request_state = 'requested';
end;
$$;

comment on function public.approve_photographer_role(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN grants the photographer role to a member who requested it: flips can_capture = true and stamps capture_request_state -> approved. is_admin-gated; grants ONLY on an outstanding ''requested'' from an active member (never conjures the role onto someone who did not ask). Idempotent no-op otherwise. Does NOT consult the deferred billing licence (migration 0007 / ADR-0012), which is untouched. No crypto in SQL.';

-- ===========================================================================
-- 5. decline_photographer_role(click_id, account_id) — an ADMIN turns a request down. [is_admin]
-- ===========================================================================
--
-- The decline path. Admin-gated. Stamps the target's capture_request_state -> 'declined' WITHOUT
-- granting can_capture (it leaves can_capture exactly as it was — for a member who only ever
-- requested, that is false). The member may request again later (request_photographer_role moves a
-- 'declined' row back to 'requested'). Acts only on an outstanding 'requested'; idempotent no-op
-- otherwise. Deliberately does NOT revoke an existing photographer's can_capture — declining a
-- *request* is not the same as removing the role from someone who already holds it (role removal,
-- if added later, is a separate, named act — ADR-0025 §Reversibility).
create or replace function public.decline_photographer_role(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'decline_photographer_role: caller is not an admin of %', p_click_id;
    end if;

    -- Turn down an OUTSTANDING request only. can_capture is NOT touched (a requester's stays false;
    -- we never silently revoke an existing grant here). Idempotent no-op when there's no pending
    -- request.
    update public.membership
       set capture_request_state = 'declined'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and capture_request_state = 'requested';
end;
$$;

comment on function public.decline_photographer_role(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN turns down a photographer request: stamps capture_request_state -> declined WITHOUT granting can_capture (and without revoking an existing grant). is_admin-gated; acts only on an outstanding ''requested''; idempotent no-op otherwise. The member may request again later. Decoupled from the deferred billing licence (migration 0007 / ADR-0012).';

-- ===========================================================================
-- 6. list_pending_photographer_requests(click_id) — the ADMIN's approve queue. [is_admin]
-- ===========================================================================
--
-- Lists each ACTIVE member of a Click with an OUTSTANDING photographer request
-- (capture_request_state = 'requested'), for the admin's approve/decline queue. is_admin-gated
-- INSIDE the query (matching list_pending_members / list_click_members): a non-admin caller gets an
-- EMPTY result (the queue is invisible to non-admins), not an error. Returns the member's
-- account_id + their member-name ciphertext (base64, sealed under the Click group key; the admin is
-- a co-member and decrypts it on-device, migration 0027), so the admin sees WHO is asking.
create or replace function public.list_pending_photographer_requests(p_click_id uuid)
returns table (
    account_id              uuid,
    member_name_ciphertext  text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version     integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_admin gate inside the WHERE: a non-admin caller gets no rows (the queue is invisible),
    -- rather than an error. The member name is base64 ciphertext (sealed under the group key); the
    -- admin (a co-member) decrypts it client-side.
    select m.account_id,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and m.capture_request_state = 'requested'
      and public.is_admin(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_pending_photographer_requests(uuid) is
    'data-model.md §7.4 / ADR-0025 — lists a Click''s ACTIVE members with an OUTSTANDING photographer request (capture_request_state = requested) for the admin approve/decline queue, with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by the admin co-member) + member_name_version. is_admin-gated inside the query: a non-admin gets an empty result.';

-- ===========================================================================
-- 7. list_click_members — ALSO return capture_request_state (member-gated read).
-- ===========================================================================
--
-- Based on the LATEST list_click_members (migration 0027, plus the migration-0052 receive_scope
-- column it already returns). The ONLY change: add capture_request_state to the projection so a
-- member can see their OWN request status (the "Requested — waiting for an admin" affordance) and an
-- admin can see who's asking inline. is_member-gated INSIDE the query (unchanged): a non-member gets
-- an empty result. The return type changes, so the old function is dropped first.
drop function if exists public.list_click_members(uuid);

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id              uuid,
    is_admin                boolean,
    can_capture             boolean,
    member_name_ciphertext  text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version     integer,
    receive_scope           public.receive_scope,
    capture_request_state   text      -- none | requested | approved | declined (ADR-0025)
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_member gate inside the WHERE: a non-member caller gets no rows (the roster is invisible),
    -- rather than an error. The member name is base64 ciphertext (sealed under the group key); a
    -- co-member decrypts it client-side. capture_request_state surfaces the photographer
    -- request-and-approve status (ADR-0025) so the member sees their own pending request and an admin
    -- sees who's asking.
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope,
           m.capture_request_state
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture, receive_scope, capture_request_state) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. capture_request_state (none|requested|approved|declined) exposes the photographer request-and-approve status. is_member-gated inside the query: a non-member gets an empty result.';

-- ===========================================================================
-- 8. EXECUTE grants — authenticated only; revoke public + anon (match 0007/0017/0023/0026 style).
-- ===========================================================================
revoke execute on function public.admit_member(uuid, uuid)                               from public, anon;
grant  execute on function public.admit_member(uuid, uuid)                                to authenticated;

revoke execute on function public.request_photographer_role(uuid)                        from public, anon;
grant  execute on function public.request_photographer_role(uuid)                         to authenticated;

revoke execute on function public.approve_photographer_role(uuid, uuid)                  from public, anon;
grant  execute on function public.approve_photographer_role(uuid, uuid)                   to authenticated;

revoke execute on function public.decline_photographer_role(uuid, uuid)                  from public, anon;
grant  execute on function public.decline_photographer_role(uuid, uuid)                   to authenticated;

revoke execute on function public.list_pending_photographer_requests(uuid)               from public, anon;
grant  execute on function public.list_pending_photographer_requests(uuid)                to authenticated;

revoke execute on function public.list_click_members(uuid)                               from public, anon;
grant  execute on function public.list_click_members(uuid)                                to authenticated;
