-- public.accrue_organisation_commission
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accrue_organisation_commission(org, period_start, period_end, net_revenue)
--   -> accrual id, or NULL when nobody is assigned
-- OPERATOR ONLY — granted to NOBODY. Writes ONE immutable ledger row per
-- (organisation, period), stamping the rate and the discounted revenue at the
-- time. Idempotent: re-running the same period returns the existing row rather
-- than double-paying.
-- p_net_revenue is revenue net of processor fees, BEFORE the organisation
-- discount; the discount is applied here so the ledger records what the
-- organisation was actually billed.
-- ---------------------------------------------------------------------------
create or replace function public.accrue_organisation_commission(
    p_organisation_id uuid,
    p_period_start    date,
    p_period_end      date,
    p_net_revenue     numeric
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sales    uuid;
    v_discount numeric;
    v_rate     numeric;
    v_override numeric;
    v_billed   numeric;
    v_id       uuid;
begin
    select o.salesperson_account_id, o.discount_percent, o.commission_rate_override
      into v_sales, v_discount, v_override
      from public.organisation o where o.id = p_organisation_id;

    if v_sales is null then
        return null;   -- nobody assigned: accrues to nobody
    end if;

    select a.id into v_id
      from public.commission_accrual a
     where a.organisation_id = p_organisation_id
       and a.period_start = p_period_start
       and a.period_end = p_period_end;
    if v_id is not null then
        return v_id;   -- idempotent
    end if;

    v_rate := coalesce(v_override,
                       (select s.default_rate_percent from public.salesperson s
                         where s.account_id = v_sales));
    if v_rate is null then
        raise exception 'accrue_organisation_commission: no rate for salesperson %', v_sales;
    end if;

    v_billed := p_net_revenue * (1 - coalesce(v_discount, 0) / 100);

    insert into public.commission_accrual
        (organisation_id, salesperson_account_id, period_start, period_end,
         net_revenue, rate_percent, amount)
    values
        (p_organisation_id, v_sales, p_period_start, p_period_end,
         v_billed, v_rate, round(v_billed * v_rate / 100, 2))
    returning id into v_id;

    return v_id;
end;
$$;

comment on function public.accrue_organisation_commission(uuid, date, date, numeric) is
    'ADR-0055 §2.5 — writes one immutable commission accrual per organisation period, stamping the rate and discounted revenue at the time. Granted to nobody; service role only.';

revoke all on function public.accrue_organisation_commission(uuid, date, date, numeric) from public, anon, authenticated;
