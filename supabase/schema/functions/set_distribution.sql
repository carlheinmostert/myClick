-- public.set_distribution
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0045_withdrawal_and_reblur_rpcs.sql.
-- True-latest definition taken from 0045_withdrawal_and_reblur_rpcs.sql.

-- ---------------------------------------------------------------------
-- set_distribution — the per-child, per-Click distribution-consent write.
-- Re-enabling (true) is a PURE FORWARD write: it does NOT touch the revoked marker.
-- Disabling (false) here writes the flag; the STOP marker flip is withdraw_distribution.
-- ---------------------------------------------------------------------
create or replace function public.set_distribution(
  p_person_id uuid,
  p_click_id  uuid,
  p_distribute boolean
) returns void
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
declare
  v_account uuid := auth.uid();
  v_rows    int;
begin
  if v_account is null then
    raise exception 'set_distribution: no authenticated account';
  end if;
  if p_distribute is null then
    raise exception 'set_distribution: distribute must be non-null (mandatory consent)'
      using errcode = '23502';
  end if;
  if not public.is_guardian(p_person_id := p_person_id) then
    raise exception 'set_distribution: caller is not a guardian of person %', p_person_id
      using errcode = '42501';
  end if;

  -- Write the consent flag on the existing opt-in. No schema default exists, so the
  -- mandatory-to-answer consent is structurally enforced at the optin row.
  update public.optin
    set distribute = p_distribute
  where person_id = p_person_id and click_id = p_click_id;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'set_distribution: no opt-in for person % in click % to set distribution on',
      p_person_id, p_click_id
      using errcode = 'no_data_found';
  end if;

  -- Re-enabling true is FORWARD-ONLY: it deliberately does NOT lower or clear the
  -- distribution-revoked marker. Only future Publishes (sealed at a higher
  -- consent_epoch under the re-enabled consent) clear the standing gate; pre-
  -- withdrawal copies stay denied forever (PROTOCOL.md §11.7, ADR-0016 §2.6).
  -- => intentionally no touch of public.distribution_revocation here.
end;
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.set_distribution(uuid, uuid, boolean) from public;
grant execute on function public.set_distribution(uuid, uuid, boolean) to authenticated;
revoke execute on function public.set_distribution(uuid, uuid, boolean) from anon;
