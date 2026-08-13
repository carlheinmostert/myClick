-- 0126_organisation_test_rig_flag.sql
--
-- A19 portal E2E — HARD BOUNDARY for reset_test_organisation().
--
-- Same instinct as migration 0100's account.is_test_rig: a destructive reset must
-- be structurally incapable of touching a real Organisation. This migration owns
-- only the DDL (the boolean column). The reset RPC itself is a CANONICAL FUNCTION
-- at supabase/schema/functions/reset_test_organisation.sql (ADR-0050) — deliberately
-- NOT defined here.
--
-- Additive + idempotent: add column if not exists. Default FALSE so every existing
-- and future Organisation is a non-test Organisation unless explicitly promoted by
-- mark_test_organisation (service_role; itself refuse unless the founder account
-- is already is_test_rig).

alter table public.organisation
  add column if not exists is_test_rig boolean not null default false;

comment on column public.organisation.is_test_rig is
  'A19 portal E2E — TRUE only for throwaway Organisations the portal harness owns. '
  'reset_test_organisation() raises for any Organisation where this is not TRUE, so '
  'the destructive reset can never touch a real school. Set only via '
  'mark_test_organisation (service_role, founder must already be account.is_test_rig); '
  'default FALSE for every real Organisation.';
