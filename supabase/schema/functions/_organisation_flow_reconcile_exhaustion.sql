-- public._organisation_flow_reconcile_exhaustion
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_reconcile_exhaustion(organisation, period_start)
--
-- THE ONE PLACE "IS THIS POOL OVER ITS ALLOWANCE" IS DECIDED. Both writers call
-- it — _flow_debit after it has rolled bytes in, and credit_organisation_flow_pack
-- after it has added headroom — so the two can never drift into disagreeing about
-- what counts as exhausted. It does two things in one statement:
--
--   1. Recomputes bundled_gb from the CURRENT assigned photographer seats, so a
--      seat handed out mid-period raises the allowance rather than the row
--      carrying whatever the count was when the period opened.
--   2. Stamps exhausted_at when consumption has crossed the allowance, and CLEARS
--      it when it has not. Both directions matter: crediting a pack, or assigning
--      another photographer seat, must lift a paused organisation back out again,
--      and coalesce() is what keeps the ORIGINAL exhaustion instant while it
--      remains exhausted — the grace window runs from the first crossing, not
--      from the most recent delivery.
--
-- p.consumed_gb is the POST-DEBIT figure here: _flow_debit's upsert is a separate,
-- already-completed statement, and consumed_gb is a stored generated column over
-- bytes_used, so it is recomputed with the row.
--
-- THE PACK HEADROOM COMES FROM _organisation_flow_pack_available, NOT FROM THIS
-- ROW. The pack lives on its own per-organisation row (see the migration), so the
-- allowance this period is measured against is its own bundle plus the pack
-- headroom left after earlier periods ran up overflow against it. A pack past its
-- expiry contributes nothing, in this period or any other; that rule is enforced
-- once, inside the helper, for every caller. An expired pack is not deleted — it
-- simply stops counting, so the pack row keeps a truthful record of what was
-- bought.
--
-- The helper sums the overflow of periods STRICTLY BEFORE p_period_start, so it
-- never reads the row this statement is updating, and this UPDATE never has to
-- reason about its own effect on the number it is comparing against.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_reconcile_exhaustion(
    p_organisation_id uuid,
    p_period_start    date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    update public.organisation_flow_period p
       set bundled_gb   = public._organisation_flow_bundled_gb(p.organisation_id),
           exhausted_at = case
               when p.consumed_gb >= public._organisation_flow_bundled_gb(p.organisation_id)
                    + public._organisation_flow_pack_available(p.organisation_id, p.period_start)
                 then coalesce(p.exhausted_at, now())
               else null
             end,
           updated_at   = now()
     where p.organisation_id = p_organisation_id
       and p.period_start    = p_period_start;
end;
$$;

comment on function public._organisation_flow_reconcile_exhaustion(uuid, date) is
    'ADR-0042 §2.5 / ADR-0055 — internal helper: recomputes the seat bundle and stamps or clears exhausted_at for one organisation period, measured against that bundle plus the live pack headroom from _organisation_flow_pack_available. The single definition of "over the allowance"; called by _flow_debit and credit_organisation_flow_pack so they cannot disagree.';

revoke all on function public._organisation_flow_reconcile_exhaustion(uuid, date) from public, anon, authenticated;
