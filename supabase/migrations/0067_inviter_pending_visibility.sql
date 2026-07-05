-- 0067_inviter_pending_visibility.sql
--
-- 0066 enqueued member-request APNs for the invite creator, but list_pending_members and
-- my_actionable_counts stayed admin-only — so a non-admin hub sharer got a push (or backfill
-- row) with nowhere useful to land in-app, and backfill missed pending joins when the invite
-- was already redeemed (used_count > 0) but not revoked. This migration widens read surfaces
-- for invite creators without granting admit_member (still admin-gated).

-- Helper: caller created an invite on this Click that has been redeemed at least once.
create or replace function public._is_inviter_with_used_invite(p_click_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
          from public.invite i
         where i.click_id = p_click_id
           and i.created_by = auth.uid()
           and i.used_count > 0
    );
$$;

comment on function public._is_inviter_with_used_invite(uuid) is
    'Internal predicate: true when the caller created an invite on this Click that has been redeemed at least once (used_count > 0).';

-- list_pending_members: admins see the full queue; invite creators see pending joins they sourced.
drop function if exists public.list_pending_members(uuid);

create or replace function public.list_pending_members(p_click_id uuid)
returns table (
    account_id              uuid,
    joined_at               timestamptz,
    pending_name_ciphertext text
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.created_at,
           encode(m.pending_name_ciphertext, 'base64') as pending_name_ciphertext
      from public.membership m
     where m.click_id = p_click_id
       and m.state = 'pending'
       and (
           public.is_admin(p_click_id)
           or public._is_inviter_with_used_invite(p_click_id)
       )
     order by m.created_at;
$$;

comment on function public.list_pending_members(uuid) is
    'Lists accounts awaiting admission (state=pending). Admins see the full queue; an invite creator with a redeemed invite on this Click also sees pending joins they sourced. admit_member remains admin-gated.';

-- my_actionable_counts: include inviter-sourced pending admits alongside admin Click counts.
drop function if exists public.my_actionable_counts();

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

revoke execute on function public._is_inviter_with_used_invite(uuid) from public, anon, authenticated;
