-- public.resolve_live_activity_push_event
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0069_live_activity_push_session.sql, 0071_live_activity_token_burst_hygiene.sql.
-- True-latest definition taken from 0071_live_activity_token_burst_hygiene.sql.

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

comment on function public.resolve_live_activity_push_event(uuid, uuid, integer) is
    'Service-role helper: returns start|update for the next Live Activity push, clears stale update tokens on start, and advances the burst window.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) from public, anon, authenticated;
grant execute on function public.resolve_live_activity_push_event(uuid, uuid, integer) to service_role;
