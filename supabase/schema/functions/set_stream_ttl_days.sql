-- public.set_stream_ttl_days
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0052_streaming_click_settings.sql.
-- True-latest definition taken from 0052_streaming_click_settings.sql.

-- ===========================================================================
-- 3. set_stream_ttl_days(click_id, days) — admin-gated; 7..90 re-validated
-- ===========================================================================
--
-- Sets how many days a streamed photo lives before it expires. Admin-gated.
-- The 7..90 bound is re-validated IN THE BODY fail-loud even though the
-- click.stream_ttl_days column carries a CHECK (7..90) — the RPC is the named
-- entry point and should reject a bad value with a clear message + errcode
-- rather than surfacing a raw constraint violation. Mirrors update_click's
-- admin-gate; errcodes explicit per the spec (42501, 23502, 23514).
create or replace function public.set_stream_ttl_days(
    p_click_id uuid,
    p_days     int
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- Reject null args fail-loud.
    if p_click_id is null or p_days is null then
        raise exception 'set_stream_ttl_days: click_id and days are both required'
            using errcode = '23502';   -- not_null_violation
    end if;

    -- Admin-gate (only governance changes the stream TTL).
    if not public.is_admin(p_click_id) then
        raise exception 'set_stream_ttl_days: caller is not an admin of %', p_click_id
            using errcode = '42501';   -- insufficient_privilege
    end if;

    -- Re-validate the 7..90 bound fail-loud (the column CHECK is the backstop;
    -- this gives a clear message + check_violation rather than a raw constraint hit).
    if p_days < 7 or p_days > 90 then
        raise exception 'set_stream_ttl_days: days must be between 7 and 90 (got %)', p_days
            using errcode = '23514';   -- check_violation
    end if;

    update public.click
       set stream_ttl_days = p_days
     where id = p_click_id;
    if not found then
        raise exception 'set_stream_ttl_days: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_stream_ttl_days(uuid, int) is
    'data-model.md §7.4 / PROTOCOL.md §11 — sets a Click''s stream TTL in days (is_admin-gated). Re-validates the 7..90 bound fail-loud (the column CHECK is the backstop): out of range raises 23514, null args 23502, non-admin 42501.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_stream_ttl_days(uuid, int)              from public, anon;
grant  execute on function public.set_stream_ttl_days(uuid, int)               to authenticated;
