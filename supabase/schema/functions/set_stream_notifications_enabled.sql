-- public.set_stream_notifications_enabled
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0065_stream_notification_delivery.sql.
-- True-latest definition taken from 0065_stream_notification_delivery.sql.

create or replace function public.set_stream_notifications_enabled(
    p_click_id uuid,
    p_enabled  boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_updated    integer;
begin
    if v_account_id is null then
        raise exception 'set_stream_notifications_enabled: no authenticated principal';
    end if;
    if p_click_id is null or p_enabled is null then
        raise exception 'set_stream_notifications_enabled: click_id and enabled are both required'
            using errcode = '23502';
    end if;

    update public.membership
       set stream_notifications_enabled = p_enabled
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active';

    get diagnostics v_updated = row_count;
    if v_updated = 0 then
        raise exception 'set_stream_notifications_enabled: caller is not an active member of %', p_click_id
            using errcode = '42501';
    end if;
end;
$$;

comment on function public.set_stream_notifications_enabled(uuid, boolean) is
    'Caller-scoped: a member toggles their OWN Stream push poke preference for a Click. Does not change receive_scope or another member''s row.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_stream_notifications_enabled(uuid, boolean) from public, anon;
grant execute on function public.set_stream_notifications_enabled(uuid, boolean) to authenticated;
