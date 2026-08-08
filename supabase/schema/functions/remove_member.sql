-- public.remove_member
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0007_clicks_membership_optin.sql, 0033_remove_member_needs_rotation.sql, 0064_request_outcome_notifications.sql, 0099_membership_exit_clears_capture_request_state.sql.
-- True-latest definition taken from 0099_membership_exit_clears_capture_request_state.sql.

-- remove_member: notify the requester when a pending join is turned down (0064), and clear the
-- capture provenance stamp with the grant (0099).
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

    -- capture_request_state is reset ALONGSIDE can_capture (0099) — see leave_click, which shared
    -- the identical omission and takes the identical fix. A removal that cleared the grant but left
    -- the stamp is what armed the wedge on re-admission: the member returns at can_capture = false
    -- stamped 'approved', and no RPC can clear it (request_capture moves out of (none, declined)
    -- only; revoke_capture and relinquish_capture both require can_capture = true).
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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.remove_member(uuid, uuid)                    from public, anon;
grant execute on function public.remove_member(uuid, uuid)                     to authenticated;
revoke execute on function public.remove_member(uuid, uuid) from public, anon;
grant  execute on function public.remove_member(uuid, uuid)  to authenticated;
