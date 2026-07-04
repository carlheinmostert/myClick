-- 0064_request_outcome_notifications.sql
--
-- Request-outcome APNs: when an admin approves or rejects a capture-request or
-- member-request, enqueue a content-light push to the REQUESTER (not admins).
--
-- Privacy posture unchanged: opaque ids + deep_link only; no names/photos/actions.

alter table public.approval_notification_delivery
    drop constraint if exists approval_notification_delivery_kind_check;

alter table public.approval_notification_delivery
    add constraint approval_notification_delivery_kind_check
        check (kind in (
            'member-request',
            'capture-request',
            'member-request-approved',
            'member-request-rejected',
            'capture-request-approved',
            'capture-request-rejected'
        ));

create or replace function public._enqueue_approval_notification_for_account(
    p_account_id uuid,
    p_kind       text,
    p_click_id   uuid,
    p_request_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_kind not in (
        'member-request-approved',
        'member-request-rejected',
        'capture-request-approved',
        'capture-request-rejected'
    ) then
        raise exception '_enqueue_approval_notification_for_account: unsupported kind %', p_kind;
    end if;

    insert into public.approval_notification_delivery (
        push_token_id,
        target_account_id,
        kind,
        click_id,
        request_id
    )
    select pt.id,
           p_account_id,
           p_kind,
           p_click_id,
           p_request_id
      from public.push_token pt
     where pt.account_id = p_account_id
    on conflict (push_token_id, kind, click_id, coalesce(request_id, '00000000-0000-0000-0000-000000000000'::uuid))
        where state in ('pending', 'sending')
    do update set
        available_at = now(),
        updated_at = now(),
        last_error = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_approval_notification_for_account(uuid, text, uuid, uuid) is
    'Internal helper: enqueues content-light APNs request-outcome notifications for one account with registered push tokens. Payload route only: kind, click_id, optional opaque request_id.';

-- admit_member: notify the requester when pending -> active.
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

    update public.membership
       set state = 'active'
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
    'data-model.md §7.4 / PROTOCOL.md §6.2 / ADR-0025 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). Grants MEMBERSHIP ONLY: can_capture is NOT set. On admission, enqueues content-light member-request-approved APNs to the requester. The group-key distribution is the admin device''s job; this RPC only flips state.';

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

    update public.membership
       set state = 'removed', can_capture = false, is_admin = false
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

-- approve_capture: notify the requester when their photographer request is granted.
create or replace function public.approve_capture(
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
        raise exception 'approve_capture: caller is not an admin of %', p_click_id;
    end if;

    update public.membership
       set can_capture           = true,
           capture_request_state = 'approved'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and capture_request_state = 'requested';

    if found then
        perform public._enqueue_approval_notification_for_account(
            p_account_id,
            'capture-request-approved',
            p_click_id,
            p_account_id
        );
    end if;
end;
$$;

comment on function public.approve_capture(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN grants the photographer role to a member who requested it. On approval, enqueues content-light capture-request-approved APNs to the requester.';

-- decline_capture: notify the requester when their photographer request is turned down.
create or replace function public.decline_capture(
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
        raise exception 'decline_capture: caller is not an admin of %', p_click_id;
    end if;

    update public.membership
       set capture_request_state = 'declined'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and capture_request_state = 'requested';

    if found then
        perform public._enqueue_approval_notification_for_account(
            p_account_id,
            'capture-request-rejected',
            p_click_id,
            p_account_id
        );
    end if;
end;
$$;

comment on function public.decline_capture(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN turns down a photographer request. On decline, enqueues content-light capture-request-rejected APNs to the requester.';

revoke execute on function public._enqueue_approval_notification_for_account(uuid, text, uuid, uuid) from public, anon, authenticated;
