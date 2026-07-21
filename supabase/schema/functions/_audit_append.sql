-- public._audit_append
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
-- _audit_append(...) — internal append helper. SECURITY DEFINER, search_path-
-- pinned, no client grant. The single writer of audit_log.
-- ---------------------------------------------------------------------------
create or replace function public._audit_append(
    p_click_id    uuid,
    p_action      text,
    p_target_kind text default null,
    p_target_id   uuid default null,
    p_detail      jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.audit_log (click_id, actor_id, action, target_kind, target_id, detail)
    values (p_click_id, auth.uid(), p_action, p_target_kind, p_target_id, coalesce(p_detail, '{}'::jsonb));
end;
$$;

comment on function public._audit_append(uuid, text, text, uuid, jsonb) is
    'data-model.md §7.1 — internal audit append (the only writer of audit_log); no client grant.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _audit_append is internal: revoked from all client roles.
-- ===========================================================================
revoke execute on function public._audit_append(uuid, text, text, uuid, jsonb)  from public, anon, authenticated;
