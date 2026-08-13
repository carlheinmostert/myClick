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
-- DISAGREE. _flow_admits_publish decides whether a new publish is refused;
-- list_organisation_member_rows decides whether a photographer's row reads 'grace'
-- or 'paused' and what date grace ends — and it needs the value twice, once for
-- each. Written out as a literal in each place, that is three copies of the same
-- seven days across two functions, and a maintainer who shortened one would have
-- the console reporting 'grace' while publishing was already being refused, or
-- reporting 'paused' while it still worked. The same single-definition argument as
-- _organisation_flow_pack_available, applied to the other number the pause depends
-- on.
--
-- THE NAME NOW UNDER-DESCRIBES IT, AND THE NAME IS DELIBERATELY KEPT (ADR-0055 §2.3,
-- amended 2026-08-09). Since the amendment this window clocks a PHOTOGRAPHER's
-- grace, not an organisation's, so _flow_grace_window would read more honestly.
-- Renaming it costs a drop-and-create, three call sites and a config.toml
-- regeneration for exactly zero change in behaviour, in a wave already carrying ten
-- function changes. The house rule is that comments track the code; this comment is
-- how that rule is satisfied here, and the rename stays cheap to do later.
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
    'ADR-0042 §2.5 — the Flow overflow grace window: seven days from exhausted_at. The single definition of that number, called by _flow_admits_publish and by list_organisation_member_rows so the publishing pause and the console cannot disagree about when grace ends. Since ADR-0055 §2.3''s 2026-08-09 amendment this clocks a PHOTOGRAPHER''s grace rather than an organisation''s; the name is kept deliberately, because renaming it would buy no behaviour.';

revoke all on function public._organisation_flow_grace_window() from public, anon, authenticated;
