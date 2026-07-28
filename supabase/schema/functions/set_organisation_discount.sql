-- public.set_organisation_discount
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_discount(organisation_id, discount_percent)
-- OPERATOR ONLY — granted to NOBODY. There is no published volume curve
-- (ADR-0055 §3); a discount is a negotiated field. Commission is computed AFTER
-- it, so a discount reduces the salesperson's share too.
--
-- IT NEVER REPORTS SUCCESS FOR A WRITE THAT DID NOT HAPPEN, and here the cost of
-- that is permanent. discount_percent is NOT NULL DEFAULT 0, so a zero-row update
-- silently leaves it at 0; accrue_organisation_commission then computes the period
-- on undiscounted revenue and writes ONE immutable ledger row per (organisation,
-- period). There is no update or delete path on commission_accrual anywhere in the
-- slice, and re-running the accrual after the operator fixes the discount returns
-- the existing stale row rather than correcting it. An over-accrual is forever.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_discount(
    p_organisation_id  uuid,
    p_discount_percent numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_changed integer;
begin
    if p_discount_percent < 0 or p_discount_percent > 100 then
        raise exception 'set_organisation_discount: discount must be between 0 and 100';
    end if;

    update public.organisation
       set discount_percent = p_discount_percent
     where id = p_organisation_id;

    get diagnostics v_changed = row_count;
    if v_changed = 0 then
        raise exception 'set_organisation_discount: organisation % does not exist', p_organisation_id;
    end if;
end;
$$;

comment on function public.set_organisation_discount(uuid, numeric) is
    'ADR-0055 — operator sets a negotiated discount. Raises on an unknown organisation: a silent no-op here would be accrued against undiscounted revenue into an immutable ledger row that nothing can correct. Granted to nobody; service role only.';

revoke all on function public.set_organisation_discount(uuid, numeric) from public, anon, authenticated;
