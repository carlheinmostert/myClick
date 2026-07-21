-- public.handover_person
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
-- handover_person(person_id, new_account_id)  [2]
--   Age-16 primary-guardianship re-point (§7.3). Two-sided: the current primary
--   guardian proposes; the new account becomes primary. v1 performs the
--   re-point atomically (the "accept" half is the new owner being the caller of
--   a paired confirm in 2c; here the primary-guardian initiator re-points and
--   the partial unique index guarantees exactly one primary remains).
--   Gated: caller must be the CURRENT primary guardian.
-- ---------------------------------------------------------------------------
create or replace function public.handover_person(
    p_person_id      uuid,
    p_new_account_id uuid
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
        raise exception 'handover_person: no authenticated principal';
    end if;
    -- Only the current PRIMARY guardian may hand over.
    if not exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id
          and g.account_id = v_account_id
          and g.role = 'primary'
    ) then
        raise exception 'handover_person: caller is not the primary guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_account_id and a.closed_at is null) then
        raise exception 'handover_person: target account % does not exist', p_new_account_id;
    end if;

    -- Idempotent: if the new account is already primary, nothing to do.
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = p_new_account_id and g.role = 'primary'
    ) then
        return;
    end if;

    -- Demote the outgoing primary to co (it must vacate the single-primary slot
    -- before the new primary can be set, given the partial unique index).
    update public.guardianship
       set role = 'co'
     where person_id = p_person_id and role = 'primary';

    -- Promote the new account to primary, minting the row if needed.
    insert into public.guardianship (account_id, person_id, role)
    values (p_new_account_id, p_person_id, 'primary')
    on conflict (account_id, person_id) do update set role = 'primary';
end;
$$;

comment on function public.handover_person(uuid, uuid) is
    'data-model.md §7.3 [2] — re-points primary guardianship (age-16 handover); current primary gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.handover_person(uuid, uuid)                  from public, anon;
grant execute on function public.handover_person(uuid, uuid)                   to authenticated;
