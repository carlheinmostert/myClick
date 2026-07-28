-- public._organisation_flow_bundled_gb
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_bundled_gb(organisation) -> gigabytes
-- The seat allowance: 200 GB per ASSIGNED photographer seat (ADR-0042). An
-- unassigned seat contributes nothing — the bundle follows the photographer, not
-- the purchase, so a school that has bought ten seats and handed out three has a
-- 600 GB pool until it hands out the rest. A streaming seat contributes nothing
-- at all: it is a receive licence and receiving is not publishing.
-- Internal: no client EXECUTE. The portal reads this through
-- get_organisation_flow_pool, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_bundled_gb(p_organisation_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(count(*), 0) * 200::numeric
      from public.licence l
     where l.organisation_id = p_organisation_id
       and l.product = 'photographer'
       and l.assignee_id is not null;
$$;

comment on function public._organisation_flow_bundled_gb(uuid) is
    'ADR-0042 / ADR-0055 — the organisation Flow bundle: 200 GB per ASSIGNED photographer seat. The denominator every warning, the grace window and the publishing pause are computed against.';

revoke all on function public._organisation_flow_bundled_gb(uuid) from public, anon, authenticated;
