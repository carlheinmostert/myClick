-- public.reenroll_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0006_accounts_persons.sql.
-- True-latest definition taken from 0006_accounts_persons.sql.

-- ---------------------------------------------------------------------------
-- reenroll_person(person_id)
--   Supersedes stale templates; new ciphertext is stored via family 6 (§7.3).
--   This RPC's job is the app-domain marker: it clears the person's existing
--   embedding rows so store_embedding (family 6) can write the fresh template
--   set into clean slots. The cryptographic re-wrap is family 6's concern.
--   Guardian-gated. Idempotent: clearing already-clear slots is a no-op.
-- ---------------------------------------------------------------------------
create or replace function public.reenroll_person(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'reenroll_person: caller is not a guardian of %', p_person_id;
    end if;

    -- Drop superseded templates; the device re-stores six fresh ones via
    -- store_embedding (family 6). Content-key wraps are re-put alongside.
    delete from public.embedding where person_id = p_person_id;
end;
$$;

comment on function public.reenroll_person(uuid) is
    'data-model.md §7.3 — supersedes a person''s templates ahead of a fresh store_embedding set (family 6); is_guardian-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.reenroll_person(uuid)                        from public, anon;
grant execute on function public.reenroll_person(uuid)                         to authenticated;
