-- public.claim_approval_notification_deliveries
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0063_approval_notification_delivery.sql.
-- True-latest definition taken from 0063_approval_notification_delivery.sql.

create or replace function public.claim_approval_notification_deliveries(p_limit integer default 50)
returns table (
    delivery_id uuid,
    token_hex   text,
    environment text,
    bundle_id   text,
    kind        text,
    click_id    uuid,
    request_id  uuid
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select d.id
          from public.approval_notification_delivery d
         where (
                (d.state = 'pending' and d.available_at <= now())
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
         order by d.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.approval_notification_delivery d
           set state = 'sending',
               locked_at = now(),
               attempt_count = d.attempt_count + 1,
               updated_at = now()
          from claimed
         where d.id = claimed.id
         returning d.id,
                   d.push_token_id,
                   d.kind,
                   d.click_id,
                   d.request_id
    )
    select u.id,
           pt.token_hex,
           pt.environment,
           pt.bundle_id,
           u.kind,
           u.click_id,
           u.request_id
      from updated u
      join public.push_token pt on pt.id = u.push_token_id
     order by u.id;
end;
$$;

comment on function public.claim_approval_notification_deliveries(integer) is
    'Service-role RPC for the send-approval-notifications edge function. Claims pending APNs deliveries and returns only token routing plus opaque approval route ids.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.claim_approval_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_approval_notification_deliveries(integer) to service_role;
