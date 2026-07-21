-- public.propose_guardian
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0006_accounts_persons.sql, 0030_guardian_proposal_two_sided_consent.sql.
-- True-latest definition taken from 0030_guardian_proposal_two_sided_consent.sql.

create or replace function public.propose_guardian(
    p_person_id           uuid,
    p_proposed_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'propose_guardian: no authenticated principal';
    end if;
    -- Only an EXISTING guardian of the child may propose a co-guardian.
    if not public.is_guardian(p_person_id) then
        raise exception 'propose_guardian: caller is not a guardian of %', p_person_id;
    end if;
    if p_proposed_account_id is null then
        raise exception 'propose_guardian: proposed account must not be null';
    end if;
    if not exists (
        select 1 from public.account a
        where a.id = p_proposed_account_id and a.closed_at is null
    ) then
        raise exception 'propose_guardian: proposed account % does not exist', p_proposed_account_id;
    end if;

    -- If the proposed account ALREADY guards the person, there is nothing to
    -- propose — treat as an idempotent no-op (they are already a guardian).
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = p_proposed_account_id
    ) then
        return;
    end if;

    -- WRITE the pending proposal, naming the exact (person, proposed account,
    -- proposer) triple. Idempotent: a re-propose for the same live pair refreshes
    -- the proposer + created_at rather than stacking duplicates (the partial
    -- unique index guards "one live per pair").
    insert into public.guardian_proposal (person_id, proposed_account_id, proposed_by, state)
    values (p_person_id, p_proposed_account_id, v_account_id, 'pending')
    on conflict (person_id, proposed_account_id) where (state = 'pending')
    do update set proposed_by = excluded.proposed_by,
                  created_at  = now();
end;
$$;

comment on function public.propose_guardian(uuid, uuid) is
    'data-model.md §7.3 [2] — an EXISTING guardian proposes a co-guardian; WRITES a durable pending guardian_proposal naming (person, proposed account, proposer). is_guardian-gated, idempotent. accept_guardian consumes it (two-sided consent; migration 0030).';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (changed fns)
-- ===========================================================================
revoke execute on function public.propose_guardian(uuid, uuid)          from public, anon;
grant execute on function public.propose_guardian(uuid, uuid)           to authenticated;
