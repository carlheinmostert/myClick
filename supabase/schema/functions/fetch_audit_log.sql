-- public.fetch_audit_log
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0011_approvals_audit.sql.
-- True-latest definition taken from 0011_approvals_audit.sql.

-- ---------------------------------------------------------------------------
-- fetch_audit_log(click_id, filters)
--   Returns the activity feed (§7.9). Admin-gated. filters is an optional jsonb
--   object; supported keys: { "action": text, "since": timestamptz, "limit": int }.
--   ASSUMPTION: §7.9 leaves the filter shape open; a small jsonb filter keeps the
--   signature stable while the UI's needs settle.
--
-- ---------------------------------------------------------------------------
-- A41: THE CLICK GATE IS NOW STATED, NOT INFERRED
-- ---------------------------------------------------------------------------
-- audit_log holds Organisation rows since 0133. The reason this function did not
-- return them BEFORE that migration is worth spelling out, because it is not a reason
-- anybody chose: organisation rows carried click_id = NULL, `a.click_id = p_click_id`
-- is NULL when either side is NULL, and NULL is not true. Every organisation row was
-- excluded by the null comparison rather than by a rule.
--
-- That was safe by accident and would stay safe only for as long as nothing wrote a
-- row carrying both a Click and an Organisation. Nothing does today. "Today" is not a
-- gate, so the two lines below make it one:
--
--   audience = 'click'         this row is FOR a Click's admins. An operator-audience
--                              row that happens to carry a click_id is not.
--   organisation_id is null    and it is about no Organisation. Belt to the audience
--                              braces, and the one the founder asked for by name,
--                              because it holds even if a future audience value is
--                              added and mis-assigned.
--
-- A Click admin therefore cannot reach an Organisation row BY CONSTRUCTION. If one is
-- ever written with both ids set, this returns nothing rather than leaking it, and the
-- bug surfaces as a missing row instead of as a disclosure.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_audit_log(
    p_click_id uuid,
    p_filters  jsonb default '{}'::jsonb
)
returns table (
    id          uuid,
    actor_id    uuid,
    action      text,
    target_kind text,
    target_id   uuid,
    detail      jsonb,
    created_at  timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_action text   := p_filters ->> 'action';
    v_since  timestamptz := nullif(p_filters ->> 'since', '')::timestamptz;
    v_limit  integer := coalesce(nullif(p_filters ->> 'limit', '')::integer, 500);
begin
    if not public.is_admin(p_click_id) then
        raise exception 'fetch_audit_log: caller is not an admin of %', p_click_id;
    end if;

    return query
        select a.id, a.actor_id, a.action, a.target_kind, a.target_id, a.detail, a.created_at
          from public.audit_log a
         where a.click_id        = p_click_id
           and a.audience        = 'click'
           and a.organisation_id is null
           and (v_action is null or a.action = v_action)
           and (v_since  is null or a.created_at >= v_since)
         order by a.created_at desc
         limit v_limit;
end;
$$;

comment on function public.fetch_audit_log(uuid, jsonb) is
    'data-model.md §7.9 / A41 — returns a Click''s audit feed with optional filters (is_admin-gated). Since audit_log became the ONLY audit log (0133) this states the Click gate instead of inheriting it from a null comparison: it requires audience = ''click'' AND organisation_id IS NULL, so a Click admin cannot reach an Organisation row by construction. Before A41 the exclusion was an accident of `click_id = p_click_id` never matching a NULL, which was safe only while nothing wrote a row carrying both ids.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_audit_log(uuid, jsonb)       from public, anon;
grant execute on function public.fetch_audit_log(uuid, jsonb)        to authenticated;
