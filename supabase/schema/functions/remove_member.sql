-- public.remove_member
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0007_clicks_membership_optin.sql, 0033_remove_member_needs_rotation.sql, 0064_request_outcome_notifications.sql.
-- True-latest definition taken from 0064_request_outcome_notifications.sql.

-- remove_member: notify the requester when a pending join is turned down.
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
    'data-model.md §7.4 / §9.6 — admin removes a member (state removed; is_admin-gated; idempotent) AND raises click.needs_rotation. When a pending join is rejected, enqueues content-light member-request-rejected APNs to the requester.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.remove_member(uuid, uuid)                    from public, anon;
grant execute on function public.remove_member(uuid, uuid)                     to authenticated;
