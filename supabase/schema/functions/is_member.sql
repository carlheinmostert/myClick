-- public.is_member
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0005_predicates.sql.
-- True-latest definition taken from 0005_predicates.sql.

-- ---------------------------------------------------------------------------
-- is_member(click_id) — is the caller an active member of the Click? (§8.2)
-- Gates fetch roster ciphertext, fetch my group-key wraps.
-- "Member" for access purposes means a live membership (state = 'active'); a
-- 'pending' join has not yet been admitted, and 'left'/'removed' are gone.
-- ---------------------------------------------------------------------------
create or replace function public.is_member(p_click_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.membership m
        where m.click_id = p_click_id
          and m.account_id = auth.uid()
          and m.state = 'active'
    );
$$;

comment on function public.is_member(uuid) is
    'data-model.md §8.2 — true when the caller holds an active membership of the Click.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_member(uuid)           from public, anon;
grant execute on function public.is_member(uuid)            to authenticated;
