-- public.disarm_account_purge
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.
-- DDL for public.account_purge_control lives in supabase/migrations/0135_purge_closed_accounts.sql.

-- ---------------------------------------------------------------------------
-- disarm_account_purge() -> void
--
-- The way back, and it takes no confirmation phrase. Arming expires on its own after an hour,
-- so this is not the mechanism that keeps the purge safe -- it is the one that lets an operator
-- who has changed their mind stop waiting for the clock. Anything that makes deletion HARDER is
-- allowed to be easy; that asymmetry is the point.
--
-- Idempotent: disarming an already-disarmed control is a no-op success, and it deliberately
-- writes no audit row in that case, because "somebody disarmed nothing" is not an event.
-- armed_reason and armed_at are LEFT IN PLACE -- armed_until going null is what disarms, and
-- those two columns are the record of when the switch was last thrown and why.
-- ---------------------------------------------------------------------------
create or replace function public.disarm_account_purge()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_was timestamptz;
begin
    select c.armed_until into v_was
      from public.account_purge_control c
     where c.id
       for update;

    if not found then
        raise exception
            'disarm_account_purge: public.account_purge_control has no row. Migration 0135 seeds exactly one.';
    end if;

    if v_was is null then
        return;   -- already disarmed; nothing happened, so nothing is recorded
    end if;

    update public.account_purge_control c
       set armed_until = null
     where c.id;

    perform public._audit_append(
        null,
        'account_purge.disarmed',
        'account_purge_control',
        null,
        pg_catalog.jsonb_build_object('was_armed_until', v_was),
        'operator'::public.audit_audience);
end;
$$;

comment on function public.disarm_account_purge() is
    'Clears the arming on public.account_purge_control so purge_closed_accounts(p_execute => true) refuses again. No confirmation phrase: an arming expires by itself within the hour, so this only saves waiting, and anything that makes deletion harder is allowed to be easy. Idempotent, and silent when there was nothing to disarm. Leaves armed_reason and armed_at as the record of the last arming. No client grant.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.disarm_account_purge() from public, anon, authenticated;
