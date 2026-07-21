-- public.archive_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0007_clicks_membership_optin.sql.
-- True-latest definition taken from 0007_clicks_membership_optin.sql.

-- ---------------------------------------------------------------------------
-- archive_click(click_id) / delete_click(click_id)
--   Archives / deletes a Click (§7.4). Admin-gated. Archive stamps archived_at
--   (idempotent). Delete removes the row (cascades to memberships, opt-ins,
--   group-key versions, premises by the FKs in 0001-0003).
-- ---------------------------------------------------------------------------
create or replace function public.archive_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'archive_click: caller is not an admin of %', p_click_id;
    end if;
    update public.click set archived_at = now()
     where id = p_click_id and archived_at is null;
end;
$$;

comment on function public.archive_click(uuid) is
    'data-model.md §7.4 — archives a Click (is_admin-gated; idempotent).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.archive_click(uuid)                          from public, anon;
grant execute on function public.archive_click(uuid)                           to authenticated;
