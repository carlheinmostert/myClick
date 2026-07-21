-- public.get_click_purposes
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0078_click_purpose_set.sql.
-- True-latest definition taken from 0078_click_purpose_set.sql.

-- ===========================================================================
-- 5. get_click_purposes(click_id) — the member-gated read-back of the set
-- ===========================================================================
-- Returns the Click's declared purpose set to an ENTITLED member (is_member-gated; a non-member is
-- REFUSED fail-loud, mirroring list_click_recognised_people's gate, 0052). This is what the About
-- display and the later enforcement gates (#780 slices, #782/#783) consume. Server-blind: it returns
-- opaque enum tokens; names resolve on-device. An empty set (existing / family Click) yields no rows.
create or replace function public.get_click_purposes(p_click_id uuid)
returns table (purpose public.click_purpose_kind)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'get_click_purposes: caller is not a member of %', p_click_id;
    end if;

    return query
        select cp.purpose
          from public.click_purpose cp
         where cp.click_id = p_click_id
         order by cp.purpose;
end;
$$;

comment on function public.get_click_purposes(uuid) is
    'data-model.md §7.4 — returns a Click''s IMMUTABLE purpose set (migration 0078 / consent-purposes-spec §6.2) to an ENTITLED member; is_member-gated (a non-member is refused fail-loud). Server-blind: opaque enum tokens only, names resolve on-device. An empty set (existing / family Click) yields no rows.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.get_click_purposes(uuid) from public, anon;
grant  execute on function public.get_click_purposes(uuid)  to authenticated;
