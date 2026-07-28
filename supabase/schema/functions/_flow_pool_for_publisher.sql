-- public._flow_pool_for_publisher
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_pool_for_publisher(account) -> organisation id, or NULL
-- Which pool does this publisher's Flow come out of? An organisation-owned
-- PHOTOGRAPHER seat assigned to them means the organisation pays; anything else
-- (no seat, a personal seat, a streaming-only seat) means they do.
-- A streaming seat is a RECEIVE licence and never redirects publishing.
-- If somebody holds seats from more than one organisation, the oldest assigned
-- photographer seat wins — deterministic, and noted in ADR-0055 as an accepted
-- ambiguity rather than an engineered rule.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._flow_pool_for_publisher(p_account uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select l.organisation_id
      from public.licence l
     where l.assignee_id = p_account
       and l.organisation_id is not null
       and l.product = 'photographer'
     order by l.created_at
     limit 1;
$$;

comment on function public._flow_pool_for_publisher(uuid) is
    'ADR-0055 — resolves the Flow pool a publisher draws from: their organisation when they hold an org photographer seat, otherwise NULL (personal).';

revoke all on function public._flow_pool_for_publisher(uuid) from public, anon, authenticated;
