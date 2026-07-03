-- 0063_approval_notification_delivery.sql
--
-- Backend APNs delivery path for approval-required app notifications.
--
-- Privacy posture: the server stores/sends only Apple routing tokens plus opaque
-- approval routing identifiers (kind, click_id, optional request_id). No names,
-- photos, biometrics, or approve/reject actions are ever placed in APNs payloads.

create table if not exists public.approval_notification_delivery (
    id                uuid primary key default gen_random_uuid(),
    push_token_id     uuid not null references public.push_token (id) on delete cascade,
    target_account_id uuid not null references public.account (id) on delete cascade,
    kind              text not null,
    click_id          uuid not null references public.click (id) on delete cascade,
    request_id        uuid,
    state             text not null default 'pending',
    attempt_count     integer not null default 0,
    available_at      timestamptz not null default now(),
    locked_at         timestamptz,
    sent_at           timestamptz,
    last_error        text,
    created_at        timestamptz not null default now(),
    updated_at        timestamptz not null default now(),
    constraint approval_notification_delivery_kind_check
        check (kind in ('member-request', 'capture-request')),
    constraint approval_notification_delivery_state_check
        check (state in ('pending', 'sending', 'sent', 'failed'))
);

alter table public.approval_notification_delivery enable row level security;

create index if not exists approval_notification_delivery_pending_idx
    on public.approval_notification_delivery (state, available_at, created_at)
    where state = 'pending';

create index if not exists approval_notification_delivery_token_idx
    on public.approval_notification_delivery (push_token_id);

create index if not exists approval_notification_delivery_target_idx
    on public.approval_notification_delivery (target_account_id);

-- Suppress duplicate live pushes for the same device and approval target while
-- keeping the sent/failed history. NULL request_id is normal for queue-level routes.
create unique index if not exists approval_notification_delivery_live_unique
    on public.approval_notification_delivery (
        push_token_id,
        kind,
        click_id,
        coalesce(request_id, '00000000-0000-0000-0000-000000000000'::uuid)
    )
    where state in ('pending', 'sending');

comment on table public.approval_notification_delivery is
    'APNs outbox for approval-required notifications. Stores only routing tokens and opaque route ids; no readable names/photos/biometrics/content.';

create or replace function public._enqueue_approval_notification_for_admins(
    p_click_id   uuid,
    p_kind       text,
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
           m.account_id,
           p_kind,
           p_click_id,
           p_request_id
      from public.membership m
      join public.push_token pt on pt.account_id = m.account_id
     where m.click_id = p_click_id
       and m.state = 'active'
       and m.is_admin = true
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

comment on function public._enqueue_approval_notification_for_admins(uuid, text, uuid) is
    'Internal helper: enqueues content-light APNs approval notifications for active admins with registered push tokens. Payload route only: kind, click_id, optional opaque request_id.';

drop function if exists public.claim_approval_notification_deliveries(integer);

create or replace function public.claim_approval_notification_deliveries(p_limit integer default 50)
returns table (
    delivery_id uuid,
    token_hex   text,
    environment text,
    bundle_id   text,
    kind        text,
    click_id    uuid,
    request_id  uuid
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select d.id
          from public.approval_notification_delivery d
         where (
                (d.state = 'pending' and d.available_at <= now())
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
         order by d.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.approval_notification_delivery d
           set state = 'sending',
               locked_at = now(),
               attempt_count = d.attempt_count + 1,
               updated_at = now()
          from claimed
         where d.id = claimed.id
         returning d.id,
                   d.push_token_id,
                   d.kind,
                   d.click_id,
                   d.request_id
    )
    select u.id,
           pt.token_hex,
           pt.environment,
           pt.bundle_id,
           u.kind,
           u.click_id,
           u.request_id
      from updated u
      join public.push_token pt on pt.id = u.push_token_id
     order by u.id;
end;
$$;

comment on function public.claim_approval_notification_deliveries(integer) is
    'Service-role RPC for the send-approval-notifications edge function. Claims pending APNs deliveries and returns only token routing plus opaque approval route ids.';

drop function if exists public.mark_approval_notification_delivery(uuid, text, text);

create or replace function public.mark_approval_notification_delivery(
    p_delivery_id uuid,
    p_state       text,
    p_error       text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_approval_notification_delivery: unsupported state %', p_state;
    end if;

    update public.approval_notification_delivery
       set state = case
               when p_state = 'pending' and attempt_count >= 5 then 'failed'
               else p_state
           end,
           sent_at = case when p_state = 'sent' then now() else sent_at end,
           locked_at = null,
           last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           available_at = case
               when p_state = 'pending' and attempt_count < 5 then
                   now() + (least(60, 5 * greatest(attempt_count, 1)) * interval '1 minute')
               else available_at
           end,
           updated_at = now()
     where id = p_delivery_id
       and state = 'sending'
     returning state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_approval_notification_delivery(uuid, text, text) is
    'Service-role RPC for the APNs sender to mark a claimed approval notification sent, failed, or pending for bounded retry, returning the final outbox state. Pending retries back off by attempt count and fail after five attempts.';

-- join_click override: enqueue member-request pushes only when a fresh/rejoined
-- membership creates new admin work. Retry joins against an already-pending row
-- do not emit duplicate notifications.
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
            v_membership_id
        );
    end if;

    return v_membership_id;
end;
$$;

comment on function public.join_click(text) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 — joins a Click via a durable invite token; mints a PENDING membership and enqueues content-light member-request APNs notifications for active admins with registered push tokens.';

-- request_capture override: enqueue photographer/capturer request pushes only
-- when the state actually transitions to requested.
create or replace function public.request_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'request_capture: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'request_capture: caller is not an active member of %', p_click_id;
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
    'data-model.md §7.4 / ADR-0025 — the MEMBER asks to become a photographer in a Click; on a new outstanding request, enqueues content-light capture-request APNs notifications for active admins with registered push tokens.';

revoke execute on function public._enqueue_approval_notification_for_admins(uuid, text, uuid) from public, anon, authenticated;

revoke execute on function public.claim_approval_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_approval_notification_deliveries(integer) to service_role;

revoke execute on function public.mark_approval_notification_delivery(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mark_approval_notification_delivery(uuid, text, text) to service_role;

revoke execute on function public.join_click(text) from public, anon;
grant execute on function public.join_click(text) to authenticated;

revoke execute on function public.request_capture(uuid) from public, anon;
grant execute on function public.request_capture(uuid) to authenticated;
