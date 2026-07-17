-- 0080_biometric_verification_record.sql
--
-- Biometric identity verification — the METADATA-ONLY record (ADR-0045, issue #814,
-- design spec docs/design/biometric-identity-validation-spec.md, slice 797-1).
--
-- WHAT THIS CLOSES. Guardian-email binding (#781) proves WHO consented is a real,
-- school-known guardian. It does not prove WHAT they enrolled. "Sally" is a label a
-- guardian typed — they could enrol any face and call it that. A school acting as
-- controller (POPIA s.34-35 / GDPR Art 8 + the accountability duty) wants confidence
-- that the enrolled set really is its children, correctly named. This is the server
-- half of closing that gap.
--
-- THE MECHANISM, AND WHY THE SERVER SEES SO LITTLE. An admin snaps a FRESH sample of
-- the child. Their OWN DEVICE embeds that sample and compares it to the child's
-- already-enrolled embedding — the comparison happens on the admin's phone, never here.
-- The server CANNOT do this comparison even if it wanted to: it holds only E2EE
-- ciphertext and no key. That is not a limitation we are working around, it is the
-- guarantee that makes the whole feature safe to offer. The enrolled face is never
-- shown to anyone; the fresh sample's photo and embedding are zeroed on-device the
-- instant the decision is taken; no new persistent biometric is created anywhere.
--
-- SO THIS TABLE IS A RECEIPT, NOT EVIDENCE. It stores the OUTCOME of a comparison that
-- already happened somewhere we cannot see. What lands here is exactly:
--   * WHICH person was verified   (person_id)
--   * WHO vouched                 (validator_account_id + validated_via_click_id)
--   * WHEN                        (created_at)
--   * THE DECISION                ('verified' | 'not_confirmed')
--   * A COARSE CONFIDENCE BAND    ('high' | 'medium' | 'low')
-- and NOTHING else. Explicitly NOT stored, now or ever (ADR-0045):
--   * no image, no crop, no frame, no thumbnail of the sample or the enrolled face;
--   * no embedding — not the sample's, not the enrolled one (the sample's embedding is
--     zeroed on-device; the enrolled one already lives, encrypted, in `embedding`);
--   * no RAW similarity score. The raw cosine is a biometric-derived scalar, so only the
--     coarse bucket crosses. A per-child fine-grained similarity is precisely the kind of
--     quiet biometric accretion this product refuses to build.
-- The privacy posture of the row is that a full dump of this table tells an attacker that
-- some account vouched for some person id at some time, and nothing whatsoever about
-- either face.
--
-- SERVER-BLIND VALIDATOR IDENTITY. The spec asks the record to carry "validator name +
-- org". It carries the validator's ACCOUNT ID and the CLICK they acted under; the human
-- name and the Click name are already E2EE ciphertext elsewhere (0023 / 0027) and are
-- resolved CLIENT-side by a reader holding the group key. The server never learns a
-- readable validator name or school name — same server-blind pattern as every other
-- name in the schema.
--
-- GLOBAL PER BIOMETRIC, NOT PER MEMBERSHIP. The record is keyed to `person_id` — the
-- biometric identity — and NOT to a membership. Validate Sally once and the status holds
-- everywhere that biometric lives (7B, whole-school, marketing). That is what lets a big
-- organisation delegate the burden of proof down to whoever actually recognises each
-- child: her 7B teacher validates her once, and it counts across every Click she is in.
-- The read RPCs therefore aggregate across ALL Clicks, deliberately.
--
-- SCOPED SURFACING. The spec is precise that the TICK is global but the validator's
-- DETAIL is not broadcast — otherwise one Click's parents quietly learn which OTHER
-- school validated a child. So there are two reads, and the split is the point:
--   * get_biometric_verification_status — the TICK. Any member who shares a Click with
--     the person (or the person's guardian). Carries NO validator identity.
--   * list_biometric_verifications      — the DETAIL, for admins + the evidence view
--     (#782) only. Carries the validator account + Click.
--
-- Conventions (data-model.md §7.1, mirroring 0030 / 0056 / 0062): additive, idempotent,
-- state-stamped, no exception-driven control flow on the happy path. Genuine
-- authorisation failures fail loud (raise). Every function is SECURITY DEFINER with a
-- pinned empty search_path and schema-qualified identifiers (anti-injection). EXECUTE is
-- authenticated-only. Deny-all RLS; the RPCs are the only door.

-- ===========================================================================
-- 1. Vocabulary
-- ===========================================================================

-- The verdict. TWO states only, and the naming is deliberate: a verification either
-- vouches, or it is 'not_confirmed'. There is no 'failed' and no 'no_match', because
-- "we could not be sure enough" and "this is a different child" must read the SAME to
-- everyone downstream — the product must never imply a certainty it does not have.
-- A borderline comparison fails closed to 'not_confirmed' on the device (spec §5); the
-- server only ever records which of the two came back.
do $$
begin
    -- Schema-qualified existence check (the anti-injection rule of this file): only a
    -- type named biometric_verification_decision IN public counts; a same-named type in
    -- another schema must not suppress creation here.
    if not exists (
        select 1
        from pg_type t
        join pg_namespace n on n.oid = t.typnamespace
        where t.typname = 'biometric_verification_decision'
          and n.nspname = 'public'
    ) then
        create type public.biometric_verification_decision as enum ('verified', 'not_confirmed');
    end if;
end$$;

-- The COARSE confidence band — the only shape of the similarity allowed to leave the
-- device. Three buckets, banded around the (bench-gated) verification threshold on the
-- device: 'high' = cleared the bar with margin (the "matched to high confidence" copy),
-- 'medium' = within a hair of the bar either side, 'low' = plainly not that person.
-- Coarse ON PURPOSE — see the header: the raw cosine never crosses.
do $$
begin
    if not exists (
        select 1
        from pg_type t
        join pg_namespace n on n.oid = t.typnamespace
        where t.typname = 'biometric_confidence_bucket'
          and n.nspname = 'public'
    ) then
        create type public.biometric_confidence_bucket as enum ('high', 'medium', 'low');
    end if;
end$$;

-- ===========================================================================
-- 2. biometric_verification — the metadata-only record
-- ===========================================================================

create table if not exists public.biometric_verification (
    -- CLIENT-SUPPLIED id (the phone owns the id, as in 0013 / create_person / enrol_person),
    -- which is what makes the write idempotent on a retry: a replayed call collides on the
    -- primary key and no-ops instead of minting a duplicate vouch.
    id                     uuid primary key default gen_random_uuid(),
    -- The BIOMETRIC IDENTITY this verification is about. THE key: verification is global
    -- per biometric, so this is a person reference and NOT a membership reference.
    person_id              uuid not null references public.person (id)  on delete cascade,
    -- WHO vouched. An account id, not a name — the readable name is E2EE elsewhere and is
    -- resolved client-side (server-blind).
    validator_account_id   uuid not null references public.account (id) on delete cascade,
    -- The Click the validator acted under: their entitlement to verify at the time, and the
    -- "org" half of "validator name + org" for the evidence view (#782). Nullable + ON DELETE
    -- SET NULL so the record SURVIVES the Click being deleted — the vouch was a real event
    -- and outlives the group it was made in (it is global per biometric, after all).
    validated_via_click_id uuid references public.click (id) on delete set null,
    decision               public.biometric_verification_decision not null,
    confidence_bucket      public.biometric_confidence_bucket not null,
    created_at             timestamptz not null default now()
);

comment on table public.biometric_verification is
    'ADR-0045 / data-model.md — the METADATA-ONLY receipt of an ON-DEVICE biometric identity verification. Keyed to person_id (the biometric identity), so the status is GLOBAL per biometric and spans every Click. Stores who vouched, when, the decision, and a COARSE confidence bucket. NEVER stores an image, a sample, any embedding, or a raw similarity score — the comparison happens on the admin''s device against E2EE embeddings the server cannot decrypt, and the fresh sample is zeroed on-device after the decision. Migration 0080 (issue #814).';

comment on column public.biometric_verification.person_id is
    'The verified biometric identity. Verification is global per biometric, not per membership — one validation counts across every Click this person appears in.';
comment on column public.biometric_verification.validator_account_id is
    'The admin who vouched. Account id only; their readable name is E2EE (0027) and resolves client-side. Surfaced to admins / the evidence view only, never broadcast to every member.';
comment on column public.biometric_verification.validated_via_click_id is
    'The Click the validator acted under — their entitlement at the time and the "org" of the vouch. ON DELETE SET NULL: the record outlives the Click.';
comment on column public.biometric_verification.confidence_bucket is
    'A COARSE band only (high/medium/low), computed on-device around the verification threshold. The raw cosine similarity is a biometric-derived scalar and deliberately never leaves the device (ADR-0045).';

-- The status read aggregates every record for a person, newest first.
create index if not exists biometric_verification_person_idx
    on public.biometric_verification (person_id, created_at desc);

-- The evidence view slices by who vouched.
create index if not exists biometric_verification_validator_idx
    on public.biometric_verification (validator_account_id);

-- Deny-all RLS, like every other table (0001). The only access path is the SECURITY
-- DEFINER RPC surface below.
alter table public.biometric_verification enable row level security;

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

-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon
-- ===========================================================================
revoke execute on function public.record_biometric_verification(uuid, uuid, uuid, public.biometric_verification_decision, public.biometric_confidence_bucket) from public, anon;
revoke execute on function public.get_biometric_verification_status(uuid)                                                                                     from public, anon;
revoke execute on function public.list_biometric_verifications(uuid, uuid)                                                                                    from public, anon;

grant  execute on function public.record_biometric_verification(uuid, uuid, uuid, public.biometric_verification_decision, public.biometric_confidence_bucket) to authenticated;
grant  execute on function public.get_biometric_verification_status(uuid)                                                                                     to authenticated;
grant  execute on function public.list_biometric_verifications(uuid, uuid)                                                                                    to authenticated;
