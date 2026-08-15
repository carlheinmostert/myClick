-- public.list_my_organisations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_my_organisations()
-- The Organisation console's front door: every Organisation the caller is an
-- ACTIVE member of, carrying enough to render both the picker and the
-- Organisation header without a second read. Mirrors list_my_clicks() on the
-- Click side, which solves exactly this problem for Clicks.
--
-- ACTIVE ONLY, deliberately. list_organisation_members applies no state filter and
-- leaves filtering to the caller; here filtering is NOT the caller's job, because
-- enumerating an Organisation you were expelled from is a disclosure rather than a
-- display concern. A29 makes the filter belt-and-braces rather than load-bearing --
-- removal deletes the membership row, so an expelled account matches nothing here
-- either way -- and it stays, because a guard that only matters for residue is
-- exactly the guard that gets deleted and then needed.
--
-- No admin gate: an ordinary member may list the Organisations they belong to,
-- and learns nothing beyond the name and three counts. The per-Organisation
-- reads (list_organisation_members, list_organisation_seats,
-- get_organisation_flow_pool) keep their own admin gates.
-- ---------------------------------------------------------------------------

create or replace function public.list_my_organisations()
returns table (
    organisation_id     uuid,
    name                text,
    role                public.organisation_role,
    state               public.organisation_state,
    member_count        integer,
    seat_count          integer,
    assigned_seat_count integer,
    held_seat_count     integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select o.id    as organisation_id,
           o.name  as name,
           m.role  as role,
           o.state as state,
           (select count(*)::integer
              from public.organisation_membership m2
             where m2.organisation_id = o.id
               and m2.state = 'active')            as member_count,
           (select count(*)::integer
              from public.licence l
             where l.organisation_id = o.id)       as seat_count,
           (select count(*)::integer
              from public.licence l
             where l.organisation_id = o.id
               and l.assignee_id is not null)      as assigned_seat_count,
           -- Seats reserved for people who have been invited and have not arrived
           -- (0117). A SEPARATE number, not folded into assigned_seat_count, for
           -- 0116's reason: "assigned" means assigned to an account. Out of the
           -- pool is assigned + held, so a caller rendering "N of M seats used"
           -- must add the two — and this column existing is what stops that caller
           -- silently under-counting and offering a seat that is already spoken for.
           (select count(*)::integer
              from public.licence l
             where l.organisation_id = o.id
               and l.held_for_invitation_id is not null
               and public._organisation_invitation_is_live(l.held_for_invitation_id))
                                                   as held_seat_count
      from public.organisation_membership m
      join public.organisation o on o.id = m.organisation_id
     where m.account_id = auth.uid()
       and m.state = 'active'
     order by o.name;
$$;

comment on function public.list_my_organisations() is
    'ADR-0055 — the Organisation console front door. Every Organisation the caller is an ACTIVE member of, with the name, the caller''s role, the Organisation state and four counts, so the picker and the Organisation header render from one read. held_seat_count (0117) is seats reserved for people who have been invited and have not arrived; it is separate from assigned_seat_count rather than folded into it, because "assigned" means assigned to an account, and a caller rendering seats-in-use must add the two. Active-only: a removed member enumerates nothing, because listing an Organisation you were expelled from is a disclosure. Since A29 removal deletes the membership row, so that filter guards residue rather than a reachable state.';

-- EXECUTE posture. Never widen these.
-- ===========================================================================
revoke execute on function public.list_my_organisations() from public, anon;
grant  execute on function public.list_my_organisations()  to authenticated;
