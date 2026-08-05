-- public.list_organisation_seats
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_seats(organisation_id)
-- Admin-gated inside the query: a non-admin gets an empty result.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_seats(p_organisation_id uuid)
returns table (
    licence_id  uuid,
    product     public.licence_product,
    assignee_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select l.id, l.product, l.assignee_id
      from public.licence l
     where l.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by l.product, l.created_at;
$$;

comment on function public.list_organisation_seats(uuid) is
    'ADR-0055 — the admin seat inventory. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_seats(uuid) from public, anon;
grant execute on function public.list_organisation_seats(uuid)  to authenticated;
