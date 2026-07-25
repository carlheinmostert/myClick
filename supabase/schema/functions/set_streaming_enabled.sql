-- public.set_streaming_enabled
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
-- 2. set_streaming_enabled(click_id, enabled) — admin-gated; NOT for family Clicks
-- ===========================================================================
--
-- Turns a Click's photo streaming on or off. Admin-gated (only governance may
-- flip a Click's streaming posture). A FAMILY Click is rejected fail-loud: a
-- family photo goes to Apple Photos only and never enters a stream, so enabling
-- streaming on one is a category error, not a no-op (CLAUDE.md "no silent
-- fallbacks" / "fail loud"). The category is read from the click row itself.
-- Mirrors update_click's admin-gate template (0007); errcodes are explicit per
-- the streaming-settings spec (42501 insufficient_privilege, 23502 not_null_violation).
create or replace function public.set_streaming_enabled(
    p_click_id uuid,
    p_enabled  boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    -- Reject null args fail-loud (no exception-driven control flow downstream).
    if p_click_id is null or p_enabled is null then
        raise exception 'set_streaming_enabled: click_id and enabled are both required'
            using errcode = '23502';   -- not_null_violation
    end if;

    -- Resolve the Click + its category in one read; absent ⇒ raise (not silent).
    select category into v_category
      from public.click
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;

    -- Admin-gate (only governance flips the streaming posture).
    if not public.is_admin(p_click_id) then
        raise exception 'set_streaming_enabled: caller is not an admin of %', p_click_id
            using errcode = '42501';   -- insufficient_privilege
    end if;

    -- A family Click does NOT stream — a family photo goes to Apple Photos only.
    -- Reject fail-loud rather than silently no-op.
    if v_category = 'family' then
        raise exception 'set_streaming_enabled: family Clicks do not stream (a family photo goes to Apple Photos only)';
    end if;

    update public.click
       set streaming_enabled = p_enabled
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_streaming_enabled(uuid, boolean) is
    'data-model.md §7.4 / PROTOCOL.md §11 — turns a Click''s photo streaming on/off (is_admin-gated). Rejects a FAMILY-category Click fail-loud: a family photo goes to Apple Photos only and never streams. Null args raise 23502; non-admin raises 42501.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 7. EXECUTE grants — authenticated only; revoke public + anon (0005/0007/0024/0027/0028 style).
-- ===========================================================================
revoke execute on function public.set_streaming_enabled(uuid, boolean)        from public, anon;
grant  execute on function public.set_streaming_enabled(uuid, boolean)         to authenticated;
