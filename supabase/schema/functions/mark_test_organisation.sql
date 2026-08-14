-- public.mark_test_organisation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; do NOT add a migration to change it.
--
-- A19 portal E2E — promote an Organisation to the test-rig set so
-- reset_test_organisation may wipe it. Fail-closed: the Organisation's founder
-- (created_by) must already be an account.is_test_rig account. That stops a
-- mis-pointed service-role call from flagging a real school Organisation just
-- because somebody typed the wrong uuid.
--
-- Idempotent: re-marking an already-flagged Organisation is a no-op success.
-- service_role EXECUTE only — the portal harness is the sole caller.

create or replace function public.mark_test_organisation(p_organisation_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_founder uuid;
    v_founder_rig boolean;
begin
    if p_organisation_id is null then
        raise exception 'mark_test_organisation: organisation id must not be null';
    end if;

    select o.created_by into v_founder
      from public.organisation o
     where o.id = p_organisation_id;
    if v_founder is null then
        raise exception
          'mark_test_organisation: organisation % not found (or has no created_by) — refusing to mark',
          p_organisation_id;
    end if;

    select a.is_test_rig into v_founder_rig
      from public.account a
     where a.id = v_founder;
    if v_founder_rig is distinct from true then
        raise exception
          'mark_test_organisation: founder % of organisation % is not a test-rig account (account.is_test_rig is not true) — refusing to mark',
          v_founder, p_organisation_id;
    end if;

    update public.organisation
       set is_test_rig = true
     where id = p_organisation_id;
end;
$$;

comment on function public.mark_test_organisation(uuid) is
    'A19 portal E2E — flag an Organisation as is_test_rig so reset_test_organisation may wipe it. Raises unless the Organisation''s created_by account is already account.is_test_rig. service_role EXECUTE only; idempotent.';

revoke execute on function public.mark_test_organisation(uuid) from public, anon, authenticated;
grant  execute on function public.mark_test_organisation(uuid) to service_role;
