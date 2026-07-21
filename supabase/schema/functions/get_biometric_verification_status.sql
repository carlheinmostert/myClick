-- public.get_biometric_verification_status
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
-- 4. get_biometric_verification_status — the TICK (member-gated, no validator detail)
-- ===========================================================================
--
-- The global verified status of one biometric, for the badge on a roster row. Readable by
-- anyone who legitimately shares a Click with the person (or guards them) — the tick is
-- global, per the spec.
--
-- IT CARRIES NO VALIDATOR IDENTITY, ON PURPOSE. This is the half of the spec's
-- scoped-surfacing rule that stops one Click's parents quietly learning which OTHER school
-- vouched for a child. Members get the tick; only admins get the "who" (see §5).
--
-- `is_verified` is "at least one 'verified' vouch exists". A later 'not_confirmed' does NOT
-- silently drop the tick — how multiple validations on one biometric compose (accumulate?
-- most recent wins? most-trusted wins?) is an OPEN item in the design spec's "open five
-- percent", and inventing a revocation rule here would be inventing policy. So the read
-- reports BOTH: the additive tick, and the latest decision, letting the evidence view show
-- a subsequent not-confirmed without this RPC having pre-judged what it means.
create or replace function public.get_biometric_verification_status(p_person_id uuid)
returns table (
    person_id             uuid,
    is_verified           boolean,
    verified_at           timestamptz,
    last_decision         public.biometric_verification_decision,
    last_confidence_bucket public.biometric_confidence_bucket,
    verification_count    integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'get_biometric_verification_status: no authenticated principal';
    end if;

    -- Gate: the caller must guard the person, or share a live Click with them. A stranger
    -- must not be able to probe whether an arbitrary person id is verified.
    if not (
        public.is_guardian(p_person_id)
        or exists (
            select 1
            from public.optin o
            join public.membership m on m.click_id = o.click_id
            where o.person_id  = p_person_id
              and o.state      = 'approved'
              and m.account_id = v_account_id
              and m.state      = 'active'
        )
    ) then
        raise exception
            'get_biometric_verification_status: caller does not share a Click with person %',
            p_person_id;
    end if;

    return query
    select
        p_person_id,
        exists (select 1 from public.biometric_verification bv
                 where bv.person_id = p_person_id and bv.decision = 'verified'),
        (select max(bv.created_at) from public.biometric_verification bv
          where bv.person_id = p_person_id and bv.decision = 'verified'),
        (select bv.decision from public.biometric_verification bv
          where bv.person_id = p_person_id order by bv.created_at desc limit 1),
        (select bv.confidence_bucket from public.biometric_verification bv
          where bv.person_id = p_person_id order by bv.created_at desc limit 1),
        (select count(*)::integer from public.biometric_verification bv
          where bv.person_id = p_person_id);
end;
$$;

comment on function public.get_biometric_verification_status(uuid) is
    'ADR-0045 — the GLOBAL verified tick for one biometric (spans every Click). Readable by the person''s guardian or any active member of a Click the person is opted into. Deliberately carries NO validator identity: the tick is global but the "who vouched" detail is admin-only (spec §4.3 scoped surfacing). Migration 0080 (issue #814).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.get_biometric_verification_status(uuid)                                                                                     from public, anon;
grant  execute on function public.get_biometric_verification_status(uuid)                                                                                     to authenticated;
