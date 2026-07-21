-- public.get_my_clicks_hub_revision
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0070_get_my_clicks_hub_revision.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0070_get_my_clicks_hub_revision.sql.

create or replace function public.get_my_clicks_hub_revision()
returns table (
    revision    text,
    changed_at  timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    with my_memberships as (
        select m.click_id,
               m.can_capture,
               m.is_admin,
               m.state::text as membership_state,
               m.created_at as membership_created_at,
               c.category::text as click_category,
               coalesce(c.streaming_enabled, false) as streaming_enabled,
               coalesce(c.stream_ttl_days, 0) as stream_ttl_days,
               c.created_at as click_created_at,
               coalesce((
                   select max(gkv.version)
                     from public.group_key_version gkv
                    where gkv.click_id = m.click_id
               ), 0) as group_key_version_max,
               coalesce((
                   select count(*)::integer
                     from public.premises p
                    where p.click_id = m.click_id
               ), 0) as premises_count,
               coalesce((
                   select count(*)::integer
                     from public.optin o
                    where o.click_id = m.click_id
                      and o.state = 'approved'
               ), 0) as approved_optin_count,
               coalesce((
                   select count(*)::integer
                     from public.optin o
                    where o.click_id = m.click_id
                      and o.state = 'pending'
               ), 0) as pending_optin_count
          from public.membership m
          join public.click c on c.id = m.click_id
         where m.account_id = auth.uid()
           and m.state in ('active', 'pending')
           and c.archived_at is null
    ),
    digest_input as (
        select coalesce(
            string_agg(
                click_id::text
                || ':' || membership_state
                || ':' || can_capture::text
                || ':' || is_admin::text
                || ':' || click_category
                || ':' || streaming_enabled::text
                || ':' || stream_ttl_days::text
                || ':' || group_key_version_max::text
                || ':' || premises_count::text
                || ':' || approved_optin_count::text
                || ':' || pending_optin_count::text,
                ',' order by click_id
            ),
            ''
        ) as payload,
        greatest(
            coalesce(max(membership_created_at), 'epoch'::timestamptz),
            coalesce(max(click_created_at), 'epoch'::timestamptz)
        ) as changed_at
          from my_memberships
    )
    select encode(extensions.digest(payload, 'sha256'), 'hex') as revision,
           changed_at
      from digest_input;
$$;

comment on function public.get_my_clicks_hub_revision() is
    'data-model.md §7.10 — opaque hub-bundle revision for offline sync; membership-scoped via auth.uid().';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.get_my_clicks_hub_revision() from public;
grant execute on function public.get_my_clicks_hub_revision() to authenticated;
-- Mechanism 3, anon side. Observed: no PUBLIC entry (0070:97 removed it),
-- `anon=X/postgres` still present. The `from anon` below is the operative half.
revoke execute on function public.get_my_clicks_hub_revision() from public, anon;
grant  execute on function public.get_my_clicks_hub_revision() to authenticated;
