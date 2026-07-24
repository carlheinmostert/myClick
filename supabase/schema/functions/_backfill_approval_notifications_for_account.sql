-- public._backfill_approval_notifications_for_account
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0066_member_request_inviter_notifications.sql, 0067_inviter_pending_visibility.sql.
-- True-latest definition taken from 0067_inviter_pending_visibility.sql.

-- Backfill: match redeemed invites, not only still-live ones (token may register after redemption).
create or replace function public._backfill_approval_notifications_for_account(p_account_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_total   integer := 0;
    v_click   record;
    v_pending record;
    v_capture record;
begin
    if p_account_id is null then
        return 0;
    end if;

    for v_click in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state = 'active'
           and m.is_admin = true
    loop
        for v_pending in
            select pm.id as membership_id
              from public.membership pm
             where pm.click_id = v_click.click_id
               and pm.state = 'pending'
        loop
            v_total := v_total + public._enqueue_approval_notification_for_admins(
                v_click.click_id,
                'member-request',
                v_pending.membership_id,
                null
            );
        end loop;

        for v_capture in
            select cm.account_id
              from public.membership cm
             where cm.click_id = v_click.click_id
               and cm.state = 'active'
               and cm.capture_request_state = 'requested'
        loop
            v_total := v_total + public._enqueue_approval_notification_for_admins(
                v_click.click_id,
                'capture-request',
                v_capture.account_id,
                null
            );
        end loop;
    end loop;

    for v_pending in
        select pm.id as membership_id, pm.click_id
          from public.membership pm
         where pm.state = 'pending'
           and exists (
               select 1
                 from public.invite i
                where i.click_id = pm.click_id
                  and i.created_by = p_account_id
                  and (
                      (i.revoked_at is null and i.expiry >= now())
                      or i.used_count > 0
                  )
           )
    loop
        v_total := v_total + public._enqueue_approval_notification_for_admins(
            v_pending.click_id,
            'member-request',
            v_pending.membership_id,
            p_account_id
        );
    end loop;

    return v_total;
end;
$$;

comment on function public._backfill_approval_notifications_for_account(uuid) is
    'Internal helper: after push-token registration, enqueues any outstanding approval-required notifications this account should receive (admin queues + inviter pending joins on live or redeemed invites).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public._backfill_approval_notifications_for_account(uuid) from public, anon, authenticated;
