-- public.record_biometric_verification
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
-- 3. record_biometric_verification — write the receipt (admin-gated)
-- ===========================================================================
--
-- Called by an admin AFTER their device has already taken the decision. The server is
-- recording a fact, not deciding one — it has no key and could not re-derive this.
--
-- THE GATE (spec §4.4, "any admin of any Click the person is in"): the caller must be an
-- admin of p_click_id AND the person must actually be on that Click's recognition roster
-- (an APPROVED opt-in). Both halves matter. Admin-of-some-Click alone would let any
-- school admin vouch for any child id they happened to learn — and person ids are NOT
-- secret (they are handed to members by the roster reads; see the 0030 header). Requiring
-- the person to be opted into the very Click the caller admins is what binds the vouch to
-- a real relationship.
--
-- Idempotent on the client-supplied id: a retried call collides on the PK, writes nothing,
-- and returns the same id (no exception-driven control flow on retry).
--
-- NOTE ON GATE ORDERING: the authz gates run BEFORE the idempotency check, deliberately —
-- the opposite of `delete_person` (0056). delete_person must check existence first because
-- after a purge there is nothing left to authorise against, so a retry could not re-pass
-- its gate. Here the Click and the roster still exist on a retry, so a legitimate replay
-- re-passes the gate normally, and gating first means an unentitled caller can never use
-- this RPC to probe whether a given verification id exists.
create or replace function public.record_biometric_verification(
    p_verification_id   uuid,
    p_person_id         uuid,
    p_click_id          uuid,
    p_decision          public.biometric_verification_decision,
    p_confidence_bucket public.biometric_confidence_bucket
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_inserted   uuid;
begin
    if v_account_id is null then
        raise exception 'record_biometric_verification: no authenticated principal';
    end if;
    if p_verification_id is null then
        raise exception 'record_biometric_verification: verification id must not be null';
    end if;
    if p_person_id is null or p_click_id is null then
        raise exception 'record_biometric_verification: person id and click id must not be null';
    end if;

    -- Admin gate: only an admin of the Click may vouch under it.
    if not public.is_admin(p_click_id) then
        raise exception 'record_biometric_verification: caller is not an admin of %', p_click_id;
    end if;

    -- Roster gate: the person must actually be on THIS Click's recognition roster. Stops an
    -- admin vouching for a child who has nothing to do with their Click. Person ids are NOT
    -- secret (the roster reads hand them to members — see the 0030 header), so admin-ness
    -- alone would let any school admin vouch for any child id they happened to learn.
    if not exists (
        select 1
        from public.optin o
        where o.person_id = p_person_id
          and o.click_id  = p_click_id
          and o.state     = 'approved'
    ) then
        raise exception
            'record_biometric_verification: person % is not on the recognition roster of Click %',
            p_person_id, p_click_id;
    end if;

    insert into public.biometric_verification
        (id, person_id, validator_account_id, validated_via_click_id, decision, confidence_bucket)
    values
        (p_verification_id, p_person_id, v_account_id, p_click_id, p_decision, p_confidence_bucket)
    on conflict (id) do nothing
    returning id into v_inserted;

    -- Audit the vouch (append-only; _audit_append is the only writer, 0011). Click-scoped,
    -- because the vouch was made under a specific Click's authority. The detail carries the
    -- decision + coarse bucket only — the same metadata-only bar as the row itself.
    --
    -- Only on a REAL new vouch: `returning ... into` leaves v_inserted NULL when the
    -- on-conflict suppressed the write, so a replay does not stack duplicate audit rows.
    if v_inserted is not null then
        perform public._audit_append(
            p_click_id,
            'biometric.verification.recorded',
            'person',
            p_person_id,
            jsonb_build_object('decision', p_decision::text,
                               'confidence_bucket', p_confidence_bucket::text));
    end if;

    return p_verification_id;
end;
$$;

comment on function public.record_biometric_verification(uuid, uuid, uuid, public.biometric_verification_decision, public.biometric_confidence_bucket) is
    'ADR-0045 — records the METADATA-ONLY receipt of an on-device biometric identity verification (no image, no sample, no embedding, no raw score). Gated: caller must be an admin of p_click_id AND the person must be on that Click''s approved recognition roster. Idempotent on the client-supplied id. Keyed to person_id, so the resulting status is global per biometric. Migration 0080 (issue #814).';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon
-- ===========================================================================
revoke execute on function public.record_biometric_verification(uuid, uuid, uuid, public.biometric_verification_decision, public.biometric_confidence_bucket) from public, anon;
grant  execute on function public.record_biometric_verification(uuid, uuid, uuid, public.biometric_verification_decision, public.biometric_confidence_bucket) to authenticated;
