-- public.accept_guardian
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

-- ===========================================================================
-- 3. accept_guardian — REWRITE: requires a matching live proposal, consumes it
-- ===========================================================================
--
-- The caller (auth.uid()) must be the proposed_account_id of an UNCONSUMED
-- ('pending') proposal for p_person_id. Only then is the active co-guardianship
-- minted and the proposal stamped 'accepted' (consumed). No matching pending
-- proposal addressed to the caller -> raise exception (fail loud; mint NOTHING).
-- This is the gate that closes the self-mint bug.
create or replace function public.accept_guardian(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id  uuid := auth.uid();
    v_proposal_id uuid;
begin
    if v_account_id is null then
        raise exception 'accept_guardian: no authenticated principal';
    end if;

    -- Idempotent re-accept: if the caller ALREADY guards the person, this is a
    -- no-op. (Covers a retried accept after the proposal was already consumed.)
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = v_account_id
    ) then
        return;
    end if;

    -- Find the live proposal addressed to THIS caller for THIS person. Lock it so
    -- a concurrent accept cannot double-consume. No row -> the caller was never
    -- proposed; fail loud and mint nothing.
    select gp.id
      into v_proposal_id
      from public.guardian_proposal gp
     where gp.person_id           = p_person_id
       and gp.proposed_account_id = v_account_id
       and gp.state               = 'pending'
     for update;

    if v_proposal_id is null then
        raise exception
            'accept_guardian: no pending guardian proposal for caller over person % (a co-guardian must be proposed by an existing guardian first)',
            p_person_id;
    end if;

    -- Mint the co-guardianship. The (account, person) unique (0001) makes this
    -- safe; the pre-check above already handled the already-guardian case.
    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_person_id, 'co')
    on conflict (account_id, person_id) do nothing;

    -- Consume the proposal (state-stamp; one accept per proposal).
    update public.guardian_proposal
       set state = 'accepted', resolved_at = now()
     where id = v_proposal_id;
end;
$$;

comment on function public.accept_guardian(uuid) is
    'data-model.md §7.3 [2] — the PROPOSED co-parent accepts. Requires a live guardian_proposal addressed to the caller for the person; mints the co-Guardianship and consumes the proposal. No matching proposal -> raise (mints nothing). Closes the 0006 self-mint bug (migration 0030).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_guardian(uuid)                        from public, anon;
grant execute on function public.accept_guardian(uuid)                         to authenticated;
revoke execute on function public.accept_guardian(uuid)                 from public, anon;
grant execute on function public.accept_guardian(uuid)                  to authenticated;
