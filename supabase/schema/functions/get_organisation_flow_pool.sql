-- public.get_organisation_flow_pool
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_flow_pool(organisation) -> exactly one row
--
-- THE PORTAL'S MOST IMPORTANT SCREEN. The design says so plainly: a school
-- publishing a sports day to four hundred parents watches this number move, and
-- the gauge is what it watches. Everything it needs is here — what the pool is
-- allowed, what it has used, what is left, the percentage the ADR-0042 warnings
-- are stated in, and a single state word the UI can render without doing
-- arithmetic of its own.
--
-- ALWAYS ONE ROW, even before anything has been published. A school that has just
-- bought seats must see "0 of 0 GB until it hands the seats out", not an empty
-- screen, so this reads FROM the organisation and LEFT JOINs the period; the
-- coalesces below are what make the no-row case answer honestly rather than not
-- answer at all. The figure is 0 rather than 400 because the bundle follows the
-- ASSIGNED photographer seat and not the purchased one — the same rule
-- _organisation_flow_bundled_gb states and case G.1 asserts.
--
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_organisation_members and list_organisation_seats.
--
-- THE DERIVED FIELDS, and why each is derived rather than stored:
--   pack_balance_gb  the balance REMAINING, not the balance bought. The pack lives
--                    on its own per-organisation row and its headroom for THIS
--                    period comes from _organisation_flow_pack_available — the
--                    balance bought, less what earlier periods drew. The pack is
--                    drawn down only after the bundle, so what is left is
--                    greatest(available - greatest(consumed - bundled, 0), 0). An
--                    expired pack contributes zero.
--   allowance_gb     bundled_gb plus the live pack. The denominator.
--   remaining_gb     allowance minus consumption, floored at zero.
--   utilisation_percent  consumption over the allowance. A zero allowance cannot
--                    be divided by, so it reports 0 when nothing has been used
--                    and 100 when something has — which is the truthful reading
--                    of "you have used everything you were allowed, and you were
--                    allowed nothing".
--   state            ok < 80%, warning >= 80%, critical >= 90%, grace once the
--                    allowance is crossed, paused once the grace window has run
--                    out. grace and paused are keyed on exhausted_at rather than
--                    on the percentage, because the percentage moves when a pack
--                    is credited and the grace clock must not restart when it
--                    does.
--   grace_expires_at when publishing pauses. NULL while the pool is not exhausted.
--
-- state AND grace_expires_at BOTH TAKE THE WINDOW FROM
-- _organisation_flow_grace_window(), which is the same helper
-- _organisation_flow_admits_publish uses. This function needs the number twice and
-- the enforcer needs it once; three literals is how the screen comes to say
-- 'grace' while a publish is already being refused. One helper, one number.
--
-- pack_expires_at IS THE ONE FIELD THAT DOES NOT COME THROUGH THE HELPER, and it
-- is the only place in the slice that reads organisation_flow_pack directly. It is
-- projected raw off the joined row, so a lapsed pack still reports the instant it
-- lapsed rather than NULL — which is what lets the gauge say "your pack expired on
-- 3 May" instead of going blank. Nothing that decides money reads it: the
-- allowance, the remaining balance, the utilisation percent and the pause all come
-- from _organisation_flow_pack_available, which returns zero for a lapsed pack. The
-- table comment on organisation_flow_pack names this read so the accessor list on
-- that table stays true.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_flow_pool(p_organisation_id uuid)
returns table (
    period_start        date,
    period_end          date,
    bundled_gb          numeric,
    consumed_gb         numeric,
    pack_balance_gb     numeric,
    pack_expires_at     timestamptz,
    allowance_gb        numeric,
    remaining_gb        numeric,
    utilisation_percent numeric,
    state               text,
    exhausted_at        timestamptz,
    grace_expires_at    timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    with pool as (
        select
            coalesce(p.period_start, date_trunc('month', now())::date)                    as period_start,
            coalesce(p.period_end, (date_trunc('month', now()) + interval '1 month')::date) as period_end,
            coalesce(p.bundled_gb, public._organisation_flow_bundled_gb(o.id))            as bundled_gb,
            coalesce(p.consumed_gb, 0)                                                    as consumed_gb,
            -- The pack is a per-organisation row, so the gauge asks the shared
            -- helper what THIS period may draw on rather than reading a per-month
            -- copy that would be zero in every month but the one it was bought in.
            public._organisation_flow_pack_available(o.id, date_trunc('month', now())::date)
                                                                                          as pack_available_gb,
            k.expires_at                                                                  as pack_expires_at,
            p.exhausted_at                                                                as exhausted_at
        from public.organisation o
        left join public.organisation_flow_period p
               on p.organisation_id = o.id
              and p.period_start = date_trunc('month', now())::date
        left join public.organisation_flow_pack k
               on k.organisation_id = o.id
        where o.id = p_organisation_id
          and public.is_organisation_admin(p_organisation_id)
    ),
    computed as (
        select
            pool.*,
            greatest(pool.pack_available_gb
                     - greatest(pool.consumed_gb - pool.bundled_gb, 0), 0) as pack_left_gb,
            pool.bundled_gb + pool.pack_available_gb                       as allowance_gb
        from pool
    )
    select
        c.period_start,
        c.period_end,
        c.bundled_gb,
        c.consumed_gb,
        c.pack_left_gb,
        c.pack_expires_at,
        c.allowance_gb,
        greatest(c.allowance_gb - c.consumed_gb, 0),
        case when c.allowance_gb <= 0
             then (case when c.consumed_gb <= 0 then 0::numeric else 100::numeric end)
             else round(c.consumed_gb * 100 / c.allowance_gb, 2) end,
        case
            when c.exhausted_at is not null
                 and c.exhausted_at + public._organisation_flow_grace_window() <= now() then 'paused'
            when c.exhausted_at is not null                      then 'grace'
            when c.allowance_gb <= 0 and c.consumed_gb > 0       then 'critical'
            when c.allowance_gb <= 0                             then 'ok'
            when c.consumed_gb * 100 / c.allowance_gb >= 90      then 'critical'
            when c.consumed_gb * 100 / c.allowance_gb >= 80      then 'warning'
            else 'ok'
        end,
        c.exhausted_at,
        case when c.exhausted_at is null then null
             else c.exhausted_at + public._organisation_flow_grace_window() end
      from computed c;
$$;

comment on function public.get_organisation_flow_pool(uuid) is
    'ADR-0042 / ADR-0055 — the portal Flow gauge: allowance, consumption, remaining, utilisation percent and a state of ok / warning / critical / grace / paused for the organisation''s current billing period. Always returns exactly one row, including before anything has been published. Admin-gated inside the query; non-admins get an empty result, not an error.';

revoke execute on function public.get_organisation_flow_pool(uuid) from public, anon;
grant execute on function public.get_organisation_flow_pool(uuid)  to authenticated;
