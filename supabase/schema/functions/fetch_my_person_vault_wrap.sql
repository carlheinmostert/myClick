-- public.fetch_my_person_vault_wrap
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0029_fetch_my_person_vault_wrap.sql, 0057_fetch_my_person_vault_wrap_tolerant_existence.sql.
-- True-latest definition taken from 0057_fetch_my_person_vault_wrap_tolerant_existence.sql.

-- 0057_fetch_my_person_vault_wrap_tolerant_existence.sql
--
-- Make fetch_my_person_vault_wrap a NON-THROWING existence probe for a NONEXISTENT person.
--
-- WHY (the bug, #496/#507 track-1). The re-import "reuse the content key" fix (ADR-0020) added
-- CryptoCore.personHasServerRecord, which calls fetch_my_person_vault_wrap to decide MINT-vs-REUSE.
-- For a BRAND-NEW enrolment the person row does not exist on the server yet, so is_guardian() is
-- false and the RPC RAISED 'caller is not a guardian' -> it propagated and broke EVERY new
-- enrolment ("Couldn't save to your Click"). The simulator mock returned nil, so the test suite
-- never saw it; only an on-device enrolment did.
--
-- THE FIX. Raise ONLY when the person EXISTS but the caller is not its guardian (a real authz
-- violation). A person that does NOT exist has no owned record and no vault wrap -> return NULL,
-- exactly as the function already does for an existing person with no vault wrap. Behaviour for
-- the rename/backfill / recover callers (which only call it for OWNED persons) is unchanged.
-- Transport/transient errors still surface as errors, so personHasServerRecord still fails loud
-- on an un-answerable check and never mints over an existing content key.

create or replace function public.fetch_my_person_vault_wrap(p_person_id uuid)
returns text   -- base64 of the vault_key wrapped_content_key, or null if none / nonexistent
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_wrap bytea;
begin
    -- Raise ONLY for an EXISTING person the caller does not guard (a real authz violation). A
    -- nonexistent person (a brand-new enrolment the device has not yet written) falls through to
    -- the NULL return below, so this read can serve as a non-throwing existence probe.
    if exists (select 1 from public.person p where p.id = p_person_id)
       and not public.is_guardian(p_person_id) then
        raise exception 'fetch_my_person_vault_wrap: caller is not a guardian of %', p_person_id;
    end if;

    select ckw.wrapped_content_key
      into v_wrap
      from public.content_key_wrap ckw
     where ckw.person_id = p_person_id
       and ckw.wrapped_under = 'vault_key'
     limit 1;   -- the partial unique index guarantees at most one vault wrap per person (0002)

    if v_wrap is null then
        return null;   -- no vault wrap (unconverted/foreign/nonexistent person) -> caller falls back
    end if;
    return encode(v_wrap, 'base64');
end;
$$;

comment on function public.fetch_my_person_vault_wrap(uuid) is
  'Owned person vault_key content-key wrap (base64), or NULL when the person has no vault wrap OR does not exist. Raises only when an EXISTING person is not guarded by the caller. is_guardian-gated; doubles as a non-throwing existence probe for personHasServerRecord (#496/#507).';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.fetch_my_person_vault_wrap(uuid) from public, anon;
grant execute on function public.fetch_my_person_vault_wrap(uuid) to authenticated;
