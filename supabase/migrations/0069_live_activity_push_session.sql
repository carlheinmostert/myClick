-- 0069_live_activity_push_session.sql
--
-- Server-side Live Activity burst window (ADR-0029): one push-to-start per
-- (recipient, Click) quiet gap; subsequent pokes in-window send update instead.

create table if not exists public.live_activity_push_session (
    account_id    uuid not null references public.account (id) on delete cascade,
    click_id      uuid not null references public.click (id) on delete cascade,
    last_poked_at timestamptz not null default now(),
    primary key (account_id, click_id)
);

alter table public.live_activity_push_session enable row level security;

comment on table public.live_activity_push_session is
    'Server burst window for Live Activity push: one start per quiet gap per recipient+Click; routing only.';

create or replace function public.resolve_live_activity_push_event(
    p_account_id          uuid,
    p_click_id            uuid,
    p_quiet_gap_seconds   integer default 900
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_now timestamptz := now();
    v_prev timestamptz;
    v_gap interval := make_interval(secs => greatest(1, coalesce(p_quiet_gap_seconds, 900)));
    v_event text;
begin
    select s.last_poked_at
      into v_prev
      from public.live_activity_push_session s
     where s.account_id = p_account_id
       and s.click_id = p_click_id
     for update;

    if not found then
        insert into public.live_activity_push_session (account_id, click_id, last_poked_at)
        values (p_account_id, p_click_id, v_now);
        return 'start';
    end if;

    if v_prev > v_now - v_gap then
        v_event := 'update';
    else
        v_event := 'start';
    end if;

    update public.live_activity_push_session
       set last_poked_at = v_now
     where account_id = p_account_id
       and click_id = p_click_id;

    return v_event;
end;
$$;

comment on function public.resolve_live_activity_push_event(uuid, uuid, integer) is
    'Service-role helper: returns start|update for the next Live Activity push and advances the burst window.';

revoke execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) from public, anon, authenticated;
grant execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) to service_role;
