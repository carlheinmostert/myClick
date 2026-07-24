-- public.withdraw_distribution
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

-- 0045_withdrawal_and_reblur_rpcs.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625084722 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
-- Merged follow-on (staging version 20260625084813): withdrawal_and_reblur_rpcs_revoke_anon (immediate follow-on ACL hardening).
--

-- =====================================================================
-- Slice E — Streaming relay: withdrawal STOP + restoration CORRECT RPCs
-- PROTOCOL.md §11.7 / §11.9 / §11.12 / §11.15 / §11.17 ; data-model §7.10
--
-- Slice E RPCs (each in its own canonical file; this file defines withdraw_distribution):
--   withdraw_distribution(person, click) -> int   STOP: advance epoch + upsert
--       the per-(person,click) distribution-revoked marker, MONOTONE.
--   set_distribution(person, click, bool)         consent write on optin.distribute;
--       re-enabling true is a PURE FORWARD write, never touches the marker.
--   fetch_for_reblur(blob) -> ciphertext row       entitlement-EXEMPT + standing-
--       withdrawal-EXEMPT; gated on member ∧ guardian-of-a-subject ∧ blob's click;
--       NEVER stamps trial_started_at.
--   republish_stream_blob(...) -> uuid             CORRECT: one CAS minting a
--       successor (state=live, CURRENT consent_epoch) AND nulling+superseding the
--       predecessor; successor preserves the COMPLETE subject/region set and
--       INHERITS the predecessor's expires_at. On CAS failure raises 40001 so the
--       caller re-reads the live successor and re-applies (§11.12 case b).
--
-- All SECURITY DEFINER, search_path pinned, EXECUTE granted to authenticated.
-- =====================================================================

-- ---------------------------------------------------------------------
-- withdraw_distribution — the STOP half (server-side, immediate, unconditional)
-- ---------------------------------------------------------------------
create or replace function public.withdraw_distribution(
  p_person_id uuid,
  p_click_id  uuid
) returns integer
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
declare
  v_account   uuid := auth.uid();
  v_new_epoch int;
begin
  if v_account is null then
    raise exception 'withdraw_distribution: no authenticated account';
  end if;

  -- is_guardian(person): only a guardian of the child may withdraw.
  if not public.is_guardian(p_person_id := p_person_id) then
    raise exception 'withdraw_distribution: caller is not a guardian of person %', p_person_id
      using errcode = '42501';
  end if;

  -- Advance the Click's monotone epoch counter and record it into the marker.
  -- The marker is MONOTONE: greatest(existing, new) guarantees a re-run or a race
  -- can never LOWER it. (_advance_click_epoch only ever increases, so greatest is
  -- belt-and-braces against any out-of-order upsert.)
  v_new_epoch := public._advance_click_epoch(p_click_id);

  insert into public.distribution_revocation (person_id, click_id, revoked_epoch)
    values (p_person_id, p_click_id, v_new_epoch)
  on conflict (person_id, click_id)
    do update set revoked_epoch = greatest(public.distribution_revocation.revoked_epoch,
                                           excluded.revoked_epoch);

  -- Pair the consent-state write: distribution is now OFF for this (person, click).
  -- The optin row must already exist (the child is opted into the Click). If no
  -- optin row exists, the withdrawal of the *marker* still stands (STOP is the
  -- load-bearing half); we update the flag where present.
  update public.optin
    set distribute = false
  where person_id = p_person_id and click_id = p_click_id;

  return v_new_epoch;
end;
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ---------------------------------------------------------------------
-- Grants: withdraw_distribution is authenticated-callable (not server-only here).
-- ---------------------------------------------------------------------
revoke all on function public.withdraw_distribution(uuid, uuid) from public;
grant execute on function public.withdraw_distribution(uuid, uuid) to authenticated;
-- ===========================================================================
-- Merged follow-on from staging version 20260625084813:
-- withdrawal_and_reblur_rpcs_revoke_anon (immediate follow-on ACL hardening)
-- ===========================================================================

-- Follow-up to 0038: explicitly revoke EXECUTE from anon on the four withdrawal/
-- re-blur RPCs (Supabase grants anon EXECUTE by default on new functions; the
-- privacy RPCs must be authenticated-only, matching the Slice D convention for
-- publish_stream_blob / fetch_stream_blob_ciphertext / list_stream). They fail
-- closed for anon regardless (auth.uid() is null -> raise), this is defence-in-depth.
revoke execute on function public.withdraw_distribution(uuid, uuid) from anon;
