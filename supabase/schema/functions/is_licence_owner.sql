-- public.is_licence_owner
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
-- is_licence_owner(licence_id) — may the caller assign / revoke / transfer it?
-- Two arms (ADR-0055):
--   personal seat — the caller IS the owner account
--   organisation seat — the caller is an ACTIVE ADMIN of the owning organisation
-- A plain organisation member is not an owner.
-- ---------------------------------------------------------------------------
create or replace function public.is_licence_owner(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and (
                l.owner_id = auth.uid()
             or (l.organisation_id is not null
                 and public.is_organisation_admin(l.organisation_id))
          )
    );
$$;

comment on function public.is_licence_owner(uuid) is
    'data-model.md §8.2 / ADR-0055 — true when the caller owns the seat: the owning account, or an active admin of the owning organisation.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_licence_owner(uuid)    from public, anon;
grant execute on function public.is_licence_owner(uuid)     to authenticated;
