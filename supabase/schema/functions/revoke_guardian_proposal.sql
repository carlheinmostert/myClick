-- public.revoke_guardian_proposal
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0030_guardian_proposal_two_sided_consent.sql.
-- True-latest definition taken from 0030_guardian_proposal_two_sided_consent.sql.

-- ===========================================================================
-- 4. revoke_guardian_proposal — let an existing guardian withdraw a proposal
-- ===========================================================================
--
-- Completes the lifecycle so a mistaken / stale invite can be withdrawn before
-- acceptance. Gated on the caller being a guardian of the child (the same right
-- that lets them propose). Idempotent: no live proposal -> no-op.
create or replace function public.revoke_guardian_proposal(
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
        raise exception 'revoke_guardian_proposal: no authenticated principal';
    end if;
    if not public.is_guardian(p_person_id) then
        raise exception 'revoke_guardian_proposal: caller is not a guardian of %', p_person_id;
    end if;

    update public.guardian_proposal
       set state = 'revoked', resolved_at = now()
     where person_id           = p_person_id
       and proposed_account_id = p_proposed_account_id
       and state               = 'pending';
end;
$$;

comment on function public.revoke_guardian_proposal(uuid, uuid) is
    'data-model.md §7.3 [2] — an existing guardian withdraws a pending co-guardian proposal (is_guardian-gated, idempotent; migration 0030).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_guardian_proposal(uuid, uuid)  from public, anon;
grant execute on function public.revoke_guardian_proposal(uuid, uuid)   to authenticated;
