-- public.list_biometric_verifications
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0080_biometric_verification_record.sql.
-- True-latest definition taken from 0080_biometric_verification_record.sql.

-- ===========================================================================
-- 5. list_biometric_verifications — the DETAIL (admin-gated, evidence view)
-- ===========================================================================
--
-- Every vouch on one biometric WITH the validator identity, for admins and the controller
-- evidence view (#782). Returns rows from EVERY Click (global per biometric — that is the
-- point: an admin can see that the child was validated by her 7B teacher and have that
-- count for the whole-school Click), but the CALLER's entitlement is checked against the
-- one Click they present.
create or replace function public.list_biometric_verifications(
    p_person_id uuid,
    p_click_id  uuid
)
returns table (
    id                     uuid,
    person_id              uuid,
    validator_account_id   uuid,
    validated_via_click_id uuid,
    decision               public.biometric_verification_decision,
    confidence_bucket      public.biometric_confidence_bucket,
    created_at             timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'list_biometric_verifications: no authenticated principal';
    end if;

    -- Admin gate — the validator detail is admin-only (spec §4.3).
    if not public.is_admin(p_click_id) then
        raise exception 'list_biometric_verifications: caller is not an admin of %', p_click_id;
    end if;

    -- ...and the person must be on that Click's roster, so an admin cannot enumerate the
    -- vouch history of a child unrelated to their Click.
    if not exists (
        select 1
        from public.optin o
        where o.person_id = p_person_id
          and o.click_id  = p_click_id
          and o.state     = 'approved'
    ) then
        raise exception
            'list_biometric_verifications: person % is not on the recognition roster of Click %',
            p_person_id, p_click_id;
    end if;

    return query
    select bv.id,
           bv.person_id,
           bv.validator_account_id,
           bv.validated_via_click_id,
           bv.decision,
           bv.confidence_bucket,
           bv.created_at
      from public.biometric_verification bv
     where bv.person_id = p_person_id
     order by bv.created_at desc;
end;
$$;

comment on function public.list_biometric_verifications(uuid, uuid) is
    'ADR-0045 — every vouch on one biometric WITH validator identity, for admins + the controller evidence view (#782). Admin-gated on a Click the person is actually opted into; returns rows across ALL Clicks (global per biometric). Validator names resolve client-side from E2EE ciphertext — the server never holds a readable name. Migration 0080 (issue #814).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_biometric_verifications(uuid, uuid)                                                                                    from public, anon;
grant  execute on function public.list_biometric_verifications(uuid, uuid)                                                                                    to authenticated;
