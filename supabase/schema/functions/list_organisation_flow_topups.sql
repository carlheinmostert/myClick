-- public.list_organisation_flow_topups
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_flow_topups(organisation) -> newest first, empty for anybody else
--
-- THE TOP-UP HISTORY. Each Flow Expansion Pack this Organisation has bought: when,
-- how big, what it cost, and the runway as it then stood.
--
-- WHY THE HISTORY HAS TO BE READ OUT OF THE AUDIT LOG. public.organisation_flow_pack
-- is ONE ROW PER ORGANISATION -- organisation_id is the primary key -- carrying one
-- balance_gb and one expires_at, and every credit OVERWRITES the expiry rather than
-- accumulating it, because a balance has one runway and the newest purchase sets it
-- (credit_organisation_flow_pack's own header). So the pack row physically cannot
-- answer "what did we buy, and when": the previous purchase's size and runway are
-- gone the instant the next one lands.
--
-- The design document went looking for a per-pack ledger and rejected one
-- (docs/organisation-licences-page-design.md §9): per-pack FIFO needs per-purchase
-- rows AND a draw-down pointer, which is the second, finer ledger ADR-0042 §4 refuses
-- -- a stored per-row balance is a second copy of a truth that goes stale silently,
-- and the pointer is an invariant that has to be right in five places and will
-- eventually be right in four. What the ADR permits instead is a LABEL BESIDE the
-- accumulator: immutable history of what was purchased, with nothing computing an
-- entitlement from it. That is exactly this.
--
-- credit_organisation_flow_pack already writes it. Since 2026-08-14 it appends an audit
-- row carrying gb, expires_at and the settled balance_gb, and that row exists for this
-- table's sake. This function reads it and nothing else.
--
-- ---------------------------------------------------------------------------
-- A41: WHY `audience = 'organisation'` IS THE LOAD-BEARING LINE IN THIS QUERY
-- ---------------------------------------------------------------------------
-- organisation_audit_log was merged into public.audit_log and dropped (0133), so this
-- reads the one log. That single-table read is the whole change to WHERE the history
-- lives, and it would have been quietly wrong without the audience predicate.
--
-- credit_organisation_flow_pack used to append TWICE under the SAME action string —
-- 'organisation.flow_pack_credited' — once operator-side and once Organisation-side, and
-- it was not alone; pairing the two logs is what every organisation writer did. Both
-- halves now sit in one table for the same organisation_id. A query filtering on
-- organisation and action alone would therefore return TWO rows for every historical
-- top-up: the Size column would be right, the Paid column would be right, and the school
-- would be looking at a history claiming it bought twice as many packs as it did, with
-- one of each pair missing balance_after_gb because the operator half never carried it.
--
-- The audience filter is what keeps that to one row per purchase. It is not defence in
-- depth here and must not be removed as redundant: it is the correctness of the figures.
--
-- ---------------------------------------------------------------------------
-- "PAID" IS DERIVED, AND NOTHING STORES IT
-- ---------------------------------------------------------------------------
-- Pack pricing is FLAT and strictly proportional at R0.50/GB, with no volume curve --
-- ADR-0042 §2.6 and §3 refuse a regressive per-GB rate in as many words -- and the
-- negotiated discount is SEATS ONLY (founder decision, 2026-08-15). Both halves are
-- load-bearing here. Together they make the Paid column exactly gb x the flat rate,
-- so it is computed from the rate card at read time and no amount is stored anywhere.
-- Had the discount reached packs, this figure would have been non-derivable and the
-- credit path would have needed a money column, an ordinal and a migration.
--
-- IT IS COMPUTED HERE AND NOT IN THE CONSOLE for the same reason every other figure
-- on this page is: the browser renders money, it does not work it out. It comes off
-- _list_price so a rate change lands in one place, and it carries the VAT lines
-- beside it because the school's finance office reclaims the tax and the page must
-- never print an ex-VAT figure under a word that means total.
--
-- ---------------------------------------------------------------------------
-- WHAT IT DELIBERATELY DOES NOT SHOW
-- ---------------------------------------------------------------------------
-- IT IS NOT AN ENTITLEMENT READ. Nothing here says what is left; that is
-- get_organisation_dashboard's pack_available_gb, derived from the single balance.
-- Summing this list would give the total ever bought, which is not the same number
-- and must never be printed as one -- which is precisely the second-accumulator trap
-- ADR-0042 §4 refuses.
--
-- expires_at is THE RUNWAY THIS CREDIT SET, not the runway now. Reading that a 500 GB
-- purchase in March ran to March 2027 and a 100 GB purchase in August moved the whole
-- balance out to August 2027 is the clearest possible statement of what topping up
-- does, and it is the reason the column is worth keeping at all.
--
-- ADMIN-GATED INSIDE THE QUERY, empty rather than an error. An Organisation that has
-- never topped up returns an empty list, which is a legitimate state.
--
-- STABLE, security definer, empty search_path. Granted to authenticated.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_flow_topups(p_organisation_id uuid)
returns table (
    credited_at         timestamptz,
    gb                  numeric,
    balance_after_gb    numeric,
    expires_at          timestamptz,
    currency            text,
    vat_treatment       text,
    vat_rate_percent    numeric,
    unit_ex_vat         numeric,
    amount_ex_vat       numeric,
    vat_amount          numeric,
    amount_incl_vat     numeric
)
language sql
stable
security definer
set search_path = ''
as $$
    with rate as (
        select public._list_price('flow_gb')   as unit,
               public._vat_rate_percent()      as vat_rate
    ),
    credited as (
        select
            a.created_at,
            (a.detail->>'gb')::numeric         as gb,
            (a.detail->>'balance_gb')::numeric as balance_after_gb,
            (a.detail->>'expires_at')::timestamptz as expires_at
          from public.audit_log a
         where a.organisation_id = p_organisation_id
           and a.audience        = 'organisation'
           and a.action = 'organisation.flow_pack_credited'
           and public.is_organisation_admin(p_organisation_id)
    ),
    priced as (
        select c.*,
               r.unit,
               r.vat_rate,
               round(c.gb * r.unit, 2) as ex_vat
          from credited c cross join rate r
    )
    select
        p.created_at,
        p.gb,
        -- Null on rows written before credit_organisation_flow_pack started recording
        -- the settled balance. Absent, not zero: a zero here would claim the pack was
        -- emptied by a purchase, which is the opposite of what happened.
        p.balance_after_gb,
        p.expires_at,
        'ZAR'::text,
        'exclusive'::text,
        p.vat_rate,
        p.unit,
        p.ex_vat,
        round(p.ex_vat * p.vat_rate / 100, 2),
        p.ex_vat + round(p.ex_vat * p.vat_rate / 100, 2)
      from priced p
     order by p.created_at desc;
$$;

comment on function public.list_organisation_flow_topups(uuid) is
    'The Flow Expansion Pack top-up history: each purchase with its size, what it cost, the balance it settled to and the RUNWAY IT THEN SET. Read out of the audit log (public.audit_log, the only one since A41/0133) because it can be read nowhere else -- organisation_flow_pack is one row per Organisation with one expiry that every credit overwrites, so the previous purchase is gone the instant the next lands. The design (§9) looked for a per-pack ledger and rejected one: per-pack FIFO needs per-purchase rows AND a draw-down pointer, which is the second finer ledger ADR-0042 §4 refuses; what it permits is a LABEL BESIDE the accumulator, immutable history with nothing computing an entitlement from it, which is exactly this. "PAID" IS DERIVED AND NOTHING STORES IT: pack pricing is flat and strictly proportional at R0.50/GB with no volume curve, and the negotiated discount is SEATS ONLY, so the figure is gb times the rate off the rate card -- had the discount reached packs it would have been non-derivable and the credit path would have needed a money column and a migration. IT IS NOT AN ENTITLEMENT READ: summing this list gives the total ever bought, which is not what is left and must never be printed as one. Admin-gated inside the query; an empty list is a legitimate state. THE audience = ''organisation'' PREDICATE IS THE CORRECTNESS OF THE FIGURES, not defence in depth: credit_organisation_flow_pack used to write the SAME action string to both logs, both halves now live in one table under the same organisation, and without it every historical top-up would be listed twice with the operator half missing balance_after_gb.';

revoke execute on function public.list_organisation_flow_topups(uuid) from public, anon;
grant  execute on function public.list_organisation_flow_topups(uuid)  to authenticated;
