-- public.request_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Migrations own tables, columns, types, indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0058_capture_request_and_approve.sql, 0063_approval_notification_delivery.sql.
-- True-latest definition taken from 0063_approval_notification_delivery.sql.

-- request_capture override: enqueue photographer/capturer request pushes only
-- when the state actually transitions to requested.
--
-- AMENDED IN PLACE (ADR-0050): it now RAISES on a stamp that already asserts a grant.
--
-- KEPT IN STEP WITH migration 0101_membership_activation_only_by_admit_member.sql, which restates
-- this body verbatim alongside accept_capture's and set_admin's. This file remains the single source
-- of truth and is what the deploy re-applies last; 0101 carries the same text so the ONE change to
-- the photographer state machine reads as one change in the migration ledger — see that migration's
-- "WHY request_capture RIDES ALONG" section for the argument, including where it sits against
-- ADR-0050's "do not write a migration for a function" rule. If you edit this body, edit 0101's copy
-- in the same commit or the two drift.
create or replace function public.request_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_state      text;
begin
    if v_account_id is null then
        raise exception 'request_capture: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'request_capture: caller is not an active member of %', p_click_id;
    end if;

    -- FAIL LOUD ON A STAMP THAT ALREADY ASSERTS A GRANT (house rule: load-bearing features fail
    -- loud, never degrade silently). The UPDATE below moves out of ('none','declined') only, so
    -- 'approved' and 'self_granted' fall through it, match zero rows, and return void — and the
    -- caller cannot tell that from a recorded request. The client then renders "Waiting for an
    -- admin", disables the toggle and offers Cancel request, all of it fiction, while the admin's
    -- queue stays empty. That is a lost write, not idempotency.
    --
    -- The state-stamped SILENT no-op is deliberate ELSEWHERE and stays there: cancel/relinquish/
    -- revoke/leave are WITHDRAWALS, so a repeat call finds the caller's goal already met and has
    -- nothing to report. Asking is the opposite — an affirmative act that creates the consent
    -- record ADR-0025 exists to capture and notifies admins — so its refused cases are exactly the
    -- cases where the goal is NOT met and never will be by retrying.
    --
    -- 'requested' is NOT raised on: asking again when you have already asked IS goal-already-met,
    -- and raising would throw at a member whose request is genuinely sitting in the admin's queue
    -- after a double-tap or a retry across a timeout.
    --
    -- Keyed on the STAMP and never on can_capture, on purpose. cancel_capture_request establishes
    -- that a grandfathered (true,'none') holder may legitimately raise a request, and this function
    -- deliberately does not require can_capture = false; adding that predicate would break a
    -- documented designed state. Keying on the stamp is also what catches the stale-screen case —
    -- a member whose row moved to (true,'approved') under an already-loaded screen is TOLD, rather
    -- than handed a waiting-for-an-admin fiction over a role they already hold.
    --
    -- ORDERING IS LOAD-BEARING: this SELECT sits BEFORE the UPDATE. SELECT INTO also sets FOUND, so
    -- placing it after would clobber the UPDATE's row count and silence the admin notification.
    -- A member with no active row leaves v_state NULL; `NULL in (...)` is not true, so it falls
    -- through to the UPDATE, which matches nothing — behaviour unchanged for that path (and
    -- unreachable anyway, because is_member above already required an active membership).
    select m.capture_request_state into v_state
      from public.membership m
     where m.click_id = p_click_id
       and m.account_id = v_account_id
       and m.state = 'active';
    if v_state in ('approved', 'self_granted') then
        raise exception 'request_capture: membership in click % already carries a granted photographer stamp (%) — there is nothing to request', p_click_id, v_state;
    end if;

    update public.membership
       set capture_request_state = 'requested'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and capture_request_state in ('none', 'declined');

    if found then
        perform public._enqueue_approval_notification_for_admins(
            p_click_id,
            'capture-request',
            v_account_id
        );
    end if;
end;
$$;

comment on function public.request_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 — the MEMBER asks to become a photographer in a Click; on a new outstanding request, enqueues content-light capture-request APNs notifications for active admins with registered push tokens. RAISES when the membership already carries a stamp asserting a grant (approved or self_granted): the UPDATE moves out of (none, declined) only, so those two used to fall through it and return void, and the caller could not tell a refused ask from a recorded one — the client then showed "Waiting for an admin" over a request that was never made. Asking is an affirmative act that creates a consent record and notifies admins, so a silent refusal is a LOST WRITE, not idempotency; the silent no-op stays only for requested (asking again when you have already asked is goal-already-met) and for the WITHDRAWAL RPCs (cancel_capture_request, relinquish_capture, revoke_capture, leave_click), where a repeat call finds the caller''s goal already met. Keyed on the STAMP, never on can_capture: a grandfathered (true, none) holder may still legitimately raise a request.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.request_capture(uuid)                        from public, anon;
grant  execute on function public.request_capture(uuid)                         to authenticated;
revoke execute on function public.request_capture(uuid) from public, anon;
grant execute on function public.request_capture(uuid) to authenticated;
