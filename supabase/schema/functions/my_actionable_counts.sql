-- public.my_actionable_counts
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0067_inviter_pending_visibility.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0067_inviter_pending_visibility.sql.

create or replace function public.my_actionable_counts()
returns table (
    click_id            uuid,
    pending_admits      integer,
    pending_approvals   integer
)
language sql
stable
security definer
set search_path = ''
as $$
    with admin_clicks as (
        select m.click_id
          from public.membership m
         where m.account_id = auth.uid()
           and m.state = 'active'
           and m.is_admin
    ),
    inviter_clicks as (
        select distinct i.click_id
          from public.invite i
         where i.created_by = auth.uid()
           and i.used_count > 0
    ),
    scoped_clicks as (
        select click_id from admin_clicks
        union
        select click_id from inviter_clicks
    )
    select c.click_id,
           coalesce(adm.cnt, 0)::int as pending_admits,
           case when a.click_id is not null then coalesce(apr.cnt, 0)::int else 0 end as pending_approvals
      from scoped_clicks c
      left join admin_clicks a on a.click_id = c.click_id
      left join (
            select pm.click_id, count(*) as cnt
              from public.membership pm
             where pm.state = 'pending'
             group by pm.click_id
           ) adm on adm.click_id = c.click_id
      left join (
            select po.click_id, count(*) as cnt
              from public.optin po
             where po.state = 'pending'
             group by po.click_id
           ) apr on apr.click_id = c.click_id;
$$;

comment on function public.my_actionable_counts() is
    'Server-blind owed-approval counts per Click: admins get pending_admits + pending_approvals; invite creators with a redeemed invite get pending_admits only on that Click.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Mechanism 2. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.my_actionable_counts() from public, anon;
grant  execute on function public.my_actionable_counts() to authenticated;
