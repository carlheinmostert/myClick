-- public._organisation_flow_grace_window
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_grace_window() -> interval
--
-- ADR-0042 §2.5's grace window, as one literal in one place. SEVEN DAYS from
-- exhausted_at, and changing it means changing this line and nothing else.
--
-- IT EXISTS BECAUSE TWO FUNCTIONS NEED THE SAME NUMBER AND MUST NOT BE ABLE TO
-- DISAGREE. _organisation_flow_admits_publish decides whether a new publish is
-- refused; get_organisation_flow_pool decides whether the gauge reads 'grace' or
-- 'paused' and what date grace_expires_at hands the portal — and it needs the
-- value twice, once for each. Written out as a literal in each place, that is
-- three copies of the same seven days across two functions, and a maintainer who
-- shortened one would have the portal reporting 'grace' while publishing was
-- already being refused, or reporting 'paused' while it still worked. The same
-- single-definition argument as _organisation_flow_pack_available, applied to the
-- other number the pause depends on.
--
-- The same seven days is stated in prose in the slice 1 design §4.4, which is
-- where the rule is explained rather than enforced.
--
-- IMMUTABLE, because it is a constant: the planner may fold it into the predicate
-- once rather than calling it per row.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_grace_window()
returns interval
language sql
immutable
set search_path = ''
as $$
    select interval '7 days';
$$;

comment on function public._organisation_flow_grace_window() is
    'ADR-0042 §2.5 — the Flow overflow grace window: seven days from exhausted_at. The single definition of that number, called by _organisation_flow_admits_publish and by get_organisation_flow_pool so the publishing pause and the portal gauge cannot disagree about when grace ends.';

revoke all on function public._organisation_flow_grace_window() from public, anon, authenticated;
