-- public.assign_organisation_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- assign_organisation_salesperson(organisation_id, account_id)
-- OPERATOR ONLY — granted to NOBODY. Points FUTURE accruals at a salesperson.
-- Passing NULL clears the assignment, after which the organisation accrues to
-- nobody. Never touches existing commission_accrual rows.
--
-- IT NEVER REPORTS SUCCESS FOR A WRITE THAT DID NOT HAPPEN. A bare UPDATE against
-- a mistyped or stale organisation id matches zero rows and returns void, which is
-- indistinguishable from success — and the organisation then goes on accruing to
-- whoever was assigned before, or to nobody. That is the same silent-fallback
-- defect set_organisation_role and remove_organisation_member were hardened
-- against, and credit_organisation_flow_pack — an operator-only function in this
-- same slice — already sets the standard by raising on an unknown organisation.
-- ---------------------------------------------------------------------------
create or replace function public.assign_organisation_salesperson(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_changed integer;
begin
    if p_account_id is not null
       and not exists (select 1 from public.salesperson s
                        where s.account_id = p_account_id and s.state = 'active') then
        raise exception 'assign_organisation_salesperson: % is not an active salesperson', p_account_id;
    end if;

    update public.organisation
       set salesperson_account_id = p_account_id
     where id = p_organisation_id;

    get diagnostics v_changed = row_count;
    if v_changed = 0 then
        raise exception 'assign_organisation_salesperson: organisation % does not exist', p_organisation_id;
    end if;
end;
$$;

comment on function public.assign_organisation_salesperson(uuid, uuid) is
    'ADR-0055 — operator points future accruals at a salesperson (NULL clears). Forward-only; never rewrites history. Raises on an unknown organisation rather than reporting success for a write that matched no rows.';

revoke all on function public.assign_organisation_salesperson(uuid, uuid) from public, anon, authenticated;
