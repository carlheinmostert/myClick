-- public.admit_member
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 5 time(s) across 0017_membership_admit_and_pending.sql, 0026_capture_eligibility_by_acl.sql, 0058_capture_request_and_approve.sql, 0064_request_outcome_notifications.sql, 0086_membership_admitted_at_join_window.sql.
-- True-latest definition taken from 0086_membership_admitted_at_join_window.sql.

-- ===========================================================================
-- 2. admit_member — stamp the window on every admission.
--    Base: 0064_request_outcome_notifications.sql (the true latest). The ONLY change is
--    `admitted_at = now()` in the UPDATE; the admin gate, the membership-only semantics
--    (can_capture untouched, ADR-0025) and the request-outcome APNs enqueue are verbatim.
-- ===========================================================================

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

    -- Idempotent: a non-pending member (already active / left / removed / absent) matches no
    -- rows and is a silent no-op. That guard is also what protects admitted_at — a repeated
    -- admit of an ALREADY-ACTIVE member must never re-stamp the window forward, because doing
    -- so would silently cut that member off from history they were legitimately admitted to.
    -- The stamp therefore lands on the pending -> active EDGE, never on the active state.
    update public.membership
       set state = 'active',
           admitted_at = now()
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'pending';

    if found then
        perform public._enqueue_approval_notification_for_account(
            p_account_id,
            'member-request-approved',
            p_click_id,
            null
        );
    end if;
end;
$$;

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 / ADR-0025 / ADR-0038 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). Grants MEMBERSHIP ONLY: can_capture is NOT set. Stamps membership.admitted_at = now() on the pending->active edge (migration 0086), which opens the member''s Stream join window: they receive photos published at or after this instant and no earlier ones. A leave-and-rejoin re-stamps, so a returning member does not recover their original back catalogue. On admission, enqueues content-light member-request-approved APNs to the requester. The group-key distribution is the admin device''s job; this RPC only flips state.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.admit_member(uuid, uuid) from public, anon;
grant  execute on function public.admit_member(uuid, uuid) to authenticated;
revoke execute on function public.admit_member(uuid, uuid)                  from public, anon;
grant  execute on function public.admit_member(uuid, uuid)                  to authenticated;
-- ===========================================================================
-- 8. EXECUTE grants — authenticated only; revoke public + anon (match 0007/0017/0023/0026 style).
-- ===========================================================================
revoke execute on function public.admit_member(uuid, uuid)                               from public, anon;
grant  execute on function public.admit_member(uuid, uuid)                                to authenticated;
-- ===========================================================================
-- 4. Grants. Unchanged from the definitions above; re-asserted defensively.
--    admit_member stays client-facing (authenticated). The gate helper stays server-only:
--    no EXECUTE for anyone, including authenticated.
-- ===========================================================================

revoke execute on function public.admit_member(uuid, uuid) from public, anon;
grant  execute on function public.admit_member(uuid, uuid) to authenticated;
