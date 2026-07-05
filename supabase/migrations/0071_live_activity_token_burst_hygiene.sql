-- 0071_live_activity_token_burst_hygiene.sql
--
-- Clear stale per-activity update tokens when a new push-to-start burst window opens,
-- keep one update token per Click on upsert, and return update tokens newest-first.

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

        delete from public.live_activity_push_token lat
         where lat.account_id = p_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update';

        return 'start';
    end if;

    if v_prev > v_now - v_gap then
        v_event := 'update';
    else
        v_event := 'start';

        delete from public.live_activity_push_token lat
         where lat.account_id = p_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update';
    end if;

    update public.live_activity_push_session
       set last_poked_at = v_now
     where account_id = p_account_id
       and click_id = p_click_id;

    return v_event;
end;
$$;

create or replace function public.upsert_live_activity_push_token(
    p_token_hex    text,
    p_environment  text,
    p_bundle_id    text,
    p_token_role   text,
    p_click_id     uuid default null,
    p_activity_id  text default null,
    p_platform     text default 'ios'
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
        raise exception 'upsert_live_activity_push_token: no authenticated principal';
    end if;

    if p_platform <> 'ios' then
        raise exception 'upsert_live_activity_push_token: unsupported platform %', p_platform;
    end if;

    if p_environment not in ('sandbox', 'production') then
        raise exception 'upsert_live_activity_push_token: unsupported environment %', p_environment;
    end if;

    if p_token_role not in ('push_to_start', 'update') then
        raise exception 'upsert_live_activity_push_token: unsupported role %', p_token_role;
    end if;

    if p_token_role = 'update' and p_click_id is null then
        raise exception 'upsert_live_activity_push_token: update role requires click_id';
    end if;

    if v_token is null or v_token = '' or v_token !~ '^[0-9a-f]+$' then
        raise exception 'upsert_live_activity_push_token: token must be lowercase hex';
    end if;

    if p_token_role = 'update' then
        delete from public.live_activity_push_token lat
         where lat.account_id = v_account_id
           and lat.click_id = p_click_id
           and lat.token_role = 'update'
           and lat.token_hex <> v_token;
    end if;

    insert into public.live_activity_push_token (
        account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id
    )
    values (
        v_account_id, p_platform, p_environment, p_bundle_id, v_token, p_token_role, p_click_id, p_activity_id
    )
    on conflict (account_id, platform, environment, bundle_id, token_hex)
    do update set
        token_role = excluded.token_role,
        click_id = excluded.click_id,
        activity_id = excluded.activity_id,
        updated_at = now(),
        last_seen_at = now()
    returning id into v_token_id;

    return v_token_id;
end;
$$;

create or replace function public.list_live_activity_tokens_for_recipient(
    p_account_id uuid,
    p_click_id   uuid,
    p_token_role text default null
)
returns table (
    token_hex   text,
    environment text,
    bundle_id   text,
    token_role  text,
    click_id    uuid,
    activity_id text
)
language sql
stable
security definer
set search_path = ''
as $$
    select lat.token_hex,
           lat.environment,
           lat.bundle_id,
           lat.token_role,
           lat.click_id,
           lat.activity_id
      from public.live_activity_push_token lat
     where lat.account_id = p_account_id
       and (p_token_role is null or lat.token_role = p_token_role)
       and (
            lat.token_role = 'push_to_start'
            or (lat.token_role = 'update' and lat.click_id = p_click_id)
       )
     order by
           case when lat.token_role = 'update' then lat.last_seen_at end desc nulls last,
           lat.token_role;
$$;

comment on function public.resolve_live_activity_push_event(uuid, uuid, integer) is
    'Service-role helper: returns start|update for the next Live Activity push, clears stale update tokens on start, and advances the burst window.';
