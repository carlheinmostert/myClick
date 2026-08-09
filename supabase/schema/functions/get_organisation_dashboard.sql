-- public.get_organisation_dashboard
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_dashboard(organisation) -> EXACTLY ONE ROW
--
-- THE CONSOLE'S OPENING SCREEN. It answers the three questions an administrator
-- arrives with — what do I own, how much have I handed out, what is my Flow
-- situation — plus whatever seat change they have already asked for, in one read.
-- It replaces get_organisation_flow_pool, which 0113 drops: every column that
-- function returned other than the pack and the period described an ORGANISATION
-- allowance and an ORGANISATION exhaustion that ADR-0055 §2.3's amendment abolished.
--
-- ALWAYS EXACTLY ONE ROW for an admin of an ACTIVE organisation, and ZERO for
-- anybody else. A school that has just bought seats must see honest zeros, not an
-- empty screen, so this reads FROM the organisation and LEFT JOINs everything
-- else; the coalesces are what make the nothing-yet case answer rather than not
-- answer. web/console/api.js asserts the cardinality, inheriting the assertion that
-- guarded the function this replaces.
--
-- Admin-gated INSIDE the query, matching list_organisation_members and
-- list_organisation_seats: a non-admin, and an admin of a SUSPENDED organisation,
-- get an empty result rather than an error.
--
-- IT RETURNS NO SUMMED ALLOWANCE, AND THAT ABSENCE IS THE POINT. The obvious
-- missing column is "the organisation's Flow allowance", and there is no such
-- quantity any more: sum(bundled_gb) across photographers is not an allowance,
-- because no photographer may spend another's share of it. Returning that sum under
-- that name would recreate the pooled reading in the browser, which is exactly what
-- the amendment reverses. What IS organisation-wide is the pack and the total
-- consumed, and those are here.
--
-- THE COUNTS ARE OWNED AND ASSIGNED, NOT OWNED AND SPARE. The console subtracts,
-- so it can render "3 of 8 handed out" and the stepper floor in one pass without a
-- second read. A stepper cannot go below assigned, which is why assigned has to be
-- on this row rather than derived from the members table.
--
-- photographers_over_bundle AND photographers_paused ARE THE HEADLINE FLOW SIGNAL.
-- With allowances private, an aggregate gauge cannot answer "who is about to run
-- out" — ADR-0055 §4 records that as a consequence of the amendment rather than a
-- design preference. These two numbers say how many people are in trouble; the
-- members table says which.
--
-- pack_expires_at IS READ RAW OFF organisation_flow_pack, deliberately, and is the
-- only place this function touches that table directly. Everything that decides
-- money — pack_available_gb — comes through _organisation_flow_pack_available,
-- which returns zero for a lapsed pack. The raw read is what lets the console say
-- "your pack expired on 3 May" instead of going blank.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_dashboard(p_organisation_id uuid)
returns table (
    organisation_id             uuid,
    name                        text,
    role                        public.organisation_role,
    state                       public.organisation_state,
    member_count                integer,
    invited_count               integer,
    photographer_seats_owned    integer,
    photographer_seats_assigned integer,
    streaming_seats_owned       integer,
    streaming_seats_assigned    integer,
    pack_balance_gb             numeric,
    pack_available_gb           numeric,
    pack_expires_at             timestamptz,
    period_start                date,
    period_end                  date,
    org_consumed_gb             numeric,
    photographers_over_bundle   integer,
    photographers_paused        integer,
    request_id                  uuid,
    request_photographer_seats  integer,
    request_streaming_seats     integer,
    request_pack_topup_gb       numeric,
    request_requested_at        timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select
        o.id,
        o.name,
        (select m.role
           from public.organisation_membership m
          where m.organisation_id = o.id
            and m.account_id = auth.uid()),
        o.state,
        (select count(*)::integer
           from public.organisation_membership m
          where m.organisation_id = o.id
            and m.state = 'active'),
        -- Live addressed invitations only. An expired or cancelled one is a row in
        -- the members table with a word explaining itself, not a number here.
        (select count(*)::integer
           from public.organisation_invitation i
          where i.organisation_id = o.id
            and i.addressee_email is not null
            and i.revoked_at is null
            and i.expiry >= now()
            and i.used_count = 0),
        (select count(*)::integer from public.licence l
          where l.organisation_id = o.id and l.product = 'photographer'),
        (select count(*)::integer from public.licence l
          where l.organisation_id = o.id and l.product = 'photographer'
            and l.assignee_id is not null),
        (select count(*)::integer from public.licence l
          where l.organisation_id = o.id and l.product = 'streaming'),
        (select count(*)::integer from public.licence l
          where l.organisation_id = o.id and l.product = 'streaming'
            and l.assignee_id is not null),
        -- What the pack still has for THIS period, after the closed periods since
        -- the last credit drew on it. The single definition, shared with the
        -- reconcile and with the credit, so the screen and the pause agree.
        public._organisation_flow_pack_available(o.id, date_trunc('month', now())::date),
        -- The same figure less what this period has already over-drawn: what a
        -- photographer crossing their bundle right now could still reach.
        greatest(
            public._organisation_flow_pack_available(o.id, date_trunc('month', now())::date)
            - coalesce((select sum(greatest(f.consumed_gb - f.bundled_gb, 0))
                          from public.flow_usage_period f
                         where f.organisation_id = o.id
                           and f.period_start = date_trunc('month', now())::date), 0),
            0),
        k.expires_at,
        date_trunc('month', now())::date,
        (date_trunc('month', now()) + interval '1 month')::date,
        coalesce((select sum(f.consumed_gb)
                    from public.flow_usage_period f
                   where f.organisation_id = o.id
                     and f.period_start = date_trunc('month', now())::date), 0),
        coalesce((select count(*)::integer
                    from public.flow_usage_period f
                   where f.organisation_id = o.id
                     and f.period_start = date_trunc('month', now())::date
                     and f.overflow_started_at is not null), 0),
        coalesce((select count(*)::integer
                    from public.flow_usage_period f
                   where f.organisation_id = o.id
                     and f.period_start = date_trunc('month', now())::date
                     and f.exhausted_at is not null
                     and f.exhausted_at + public._organisation_flow_grace_window() <= now()), 0),
        r.id,
        r.target_photographer_seats,
        r.target_streaming_seats,
        r.flow_pack_topup_gb,
        r.requested_at
      from public.organisation o
      left join public.organisation_flow_pack k
             on k.organisation_id = o.id
      -- At most one open request exists: request_organisation_seat_change withdraws
      -- any prior one before it inserts. The order by is belt and braces so this can
      -- never multiply the row.
      left join lateral (
            select q.id, q.target_photographer_seats, q.target_streaming_seats,
                   q.flow_pack_topup_gb, q.requested_at
              from public.organisation_seat_change_request q
             where q.organisation_id = o.id
               and q.state = 'open'
             order by q.requested_at desc
             limit 1
      ) r on true
     where o.id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id);
$$;

comment on function public.get_organisation_dashboard(uuid) is
    'The Organisation console''s opening read: what the Organisation owns, how much of it is handed out, its prepaid Flow pack position for this period, how many of its photographers are over their own bundle or paused, and the newest open seat-change request. Always EXACTLY ONE row for an admin of an ACTIVE Organisation, including before anything has been bought or published; ZERO rows for everybody else, admin-gated inside the query rather than by raising. Replaces get_organisation_flow_pool, dropped in 0113. It deliberately returns NO summed allowance: under ADR-0055 §2.3 as amended there is no organisation-wide Flow allowance, only per-photographer ones plus the shared pack, and a sum rendered as a denominator would recreate the pooled reading the amendment reverses.';

revoke execute on function public.get_organisation_dashboard(uuid) from public, anon;
grant  execute on function public.get_organisation_dashboard(uuid)  to authenticated;
