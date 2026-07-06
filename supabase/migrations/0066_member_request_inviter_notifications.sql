-- 0066_member_request_inviter_notifications.sql
--
-- Fix member-request APNs for the invite path: since migration 0061 any active member may
-- mint/share an invite (hub ShareInviteButton), but 0063 only enqueued admins. The inviter
-- who shared the link — often the only person watching that phone — got no push when the
-- invitee joined. Beta assumption (0027): inviter == admitting admin; 0061 widened invite
-- minting without widening notification recipients.
--
-- Also backfill on upsert_push_token so a token registered after join_click still receives
-- outstanding approval work (admin queues + inviter's active-invite clicks).

drop function if exists public._enqueue_approval_notification_for_admins(uuid, text, uuid);

create or replace function public._enqueue_approval_notification_for_admins(
    p_click_id          uuid,
    p_kind              text,
    p_request_id        uuid default null,
    p_also_account_id   uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_kind not in ('member-request', 'capture-request') then
        raise exception '_enqueue_approval_notification_for_admins: unsupported kind %', p_kind;
    end if;

    insert into public.approval_notification_delivery (
        push_token_id,
        target_account_id,
        kind,
        click_id,
        request_id
    )
    select pt.id,
           recipients.account_id,
           p_kind,
           p_click_id,
           p_request_id
      from (
        select m.account_id
          from public.membership m
         where m.click_id = p_click_id
           and m.state = 'active'
           and m.is_admin = true
        union
        select p_also_account_id
         where p_also_account_id is not null
           and exists (
               select 1
                 from public.membership m2
                where m2.click_id = p_click_id
                  and m2.account_id = p_also_account_id
                  and m2.state = 'active'
           )
      ) recipients
      join public.push_token pt on pt.account_id = recipients.account_id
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

comment on function public._enqueue_approval_notification_for_admins(uuid, text, uuid, uuid) is
    'Internal helper: enqueues content-light APNs approval notifications for active admins with registered push tokens, plus an optional extra active member (e.g. the invite creator on join_click). Payload route only: kind, click_id, optional opaque request_id.';

create or replace function public._backfill_approval_notifications_for_account(p_account_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_total   integer := 0;
    v_click   record;
    v_pending record;
    v_capture record;
begin
    if p_account_id is null then
        return 0;
    end if;

    -- Admin queues: outstanding pending members + photographer requests on admin Clicks.
    for v_click in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state = 'active'
           and m.is_admin = true
    loop
        for v_pending in
            select pm.id as membership_id
              from public.membership pm
             where pm.click_id = v_click.click_id
               and pm.state = 'pending'
        loop
            v_total := v_total + public._enqueue_approval_notification_for_admins(
                v_click.click_id,
                'member-request',
                v_pending.membership_id,
                null
            );
        end loop;

        for v_capture in
            select cm.account_id
              from public.membership cm
             where cm.click_id = v_click.click_id
               and cm.state = 'active'
               and cm.capture_request_state = 'requested'
        loop
            v_total := v_total + public._enqueue_approval_notification_for_admins(
                v_click.click_id,
                'capture-request',
                v_capture.account_id,
                null
            );
        end loop;
    end loop;

    -- Inviter queue: pending joins on Clicks where this account holds a live invite.
    for v_pending in
        select pm.id as membership_id, pm.click_id
          from public.membership pm
         where pm.state = 'pending'
           and exists (
               select 1
                 from public.invite i
                where i.click_id = pm.click_id
                  and i.created_by = p_account_id
                  and i.revoked_at is null
                  and i.expiry >= now()
           )
    loop
        v_total := v_total + public._enqueue_approval_notification_for_admins(
            v_pending.click_id,
            'member-request',
            v_pending.membership_id,
            p_account_id
        );
    end loop;

    return v_total;
end;
$$;

comment on function public._backfill_approval_notifications_for_account(uuid) is
    'Internal helper: after push-token registration, enqueues any outstanding approval-required notifications this account should receive (admin queues + inviter pending joins on live invites).';

-- join_click: include the invite creator among member-request recipients.
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
    v_prior_state   public.membership_state;
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    select * into v_invite from public.invite where id = p_invite_token::uuid;
    if not found then
        raise exception 'join_click: invalid invite';
    end if;
    if v_invite.revoked_at is not null then
        raise exception 'join_click: invite revoked';
    end if;
    if v_invite.expiry < now() then
        raise exception 'join_click: invite expired';
    end if;
    if v_invite.max_uses is not null and v_invite.used_count >= v_invite.max_uses then
        raise exception 'join_click: invite fully used';
    end if;
    if not exists (
        select 1 from public.click c
         where c.id = v_invite.click_id and c.archived_at is null
    ) then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    select m.state into v_prior_state
      from public.membership m
     where m.account_id = v_account_id
       and m.click_id = v_invite.click_id;

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_invite.click_id, false, false, 'pending')
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'pending'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    if v_inserted or v_prior_state = 'left' then
        perform public._enqueue_approval_notification_for_admins(
            v_invite.click_id,
            'member-request',
            v_membership_id,
            v_invite.created_by
        );
    end if;

    return v_membership_id;
end;
$$;

comment on function public.join_click(text) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 — joins a Click via a durable invite token; mints a PENDING membership and enqueues content-light member-request APNs notifications for active admins and the invite creator with registered push tokens.';

create or replace function public.upsert_push_token(
    p_token_hex   text,
    p_environment text,
    p_bundle_id   text,
    p_platform    text default 'ios'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_token_id uuid;
    v_token text := lower(trim(p_token_hex));
begin
    if v_account_id is null then
        raise exception 'upsert_push_token: no authenticated principal';
    end if;

    if p_platform <> 'ios' then
        raise exception 'upsert_push_token: unsupported platform %', p_platform;
    end if;

    if p_environment not in ('sandbox', 'production') then
        raise exception 'upsert_push_token: unsupported environment %', p_environment;
    end if;

    if v_token is null or v_token = '' or v_token !~ '^[0-9a-f]+$' then
        raise exception 'upsert_push_token: token must be lowercase hex';
    end if;

    insert into public.push_token (account_id, platform, environment, bundle_id, token_hex)
    values (v_account_id, p_platform, p_environment, p_bundle_id, v_token)
    on conflict (account_id, platform, environment, bundle_id, token_hex)
    do update set
        updated_at = now(),
        last_seen_at = now()
    returning id into v_token_id;

    perform public._backfill_approval_notifications_for_account(v_account_id);

    return v_token_id;
end;
$$;

comment on function public.upsert_push_token(text, text, text, text) is
    'Stores the caller''s APNs routing token for notification delivery. Self-scoped via auth.uid(); after upsert, backfills any outstanding approval-required notifications the account should receive.';

revoke execute on function public._backfill_approval_notifications_for_account(uuid) from public, anon, authenticated;

revoke execute on function public._enqueue_approval_notification_for_admins(uuid, text, uuid, uuid) from public, anon, authenticated;
