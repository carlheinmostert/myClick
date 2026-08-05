-- public.set_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_salesperson(account_id, default_rate_percent, active)
-- OPERATOR ONLY — granted to NOBODY. Reachable with the service role and no
-- other way. Never self-serve: being a salesperson is a commercial arrangement.
-- Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.set_salesperson(
    p_account_id           uuid,
    p_default_rate_percent numeric,
    p_active               boolean default true
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_default_rate_percent < 0 or p_default_rate_percent > 100 then
        raise exception 'set_salesperson: rate must be between 0 and 100';
    end if;

    insert into public.salesperson (account_id, default_rate_percent, state)
    values (p_account_id, p_default_rate_percent,
            case when p_active then 'active' else 'inactive' end::public.salesperson_state)
    on conflict (account_id) do update
        set default_rate_percent = excluded.default_rate_percent,
            state                = excluded.state;
end;
$$;

comment on function public.set_salesperson(uuid, numeric, boolean) is
    'ADR-0055 — operator flags an account as a salesperson and sets its default rate. Granted to nobody; service role only.';

revoke all on function public.set_salesperson(uuid, numeric, boolean) from public, anon, authenticated;
