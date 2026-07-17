-- 0080_biometric_verification_record.test.sql
--
-- Privacy-contract + gating coverage for the biometric identity verification record
-- (migration 0080, ADR-0045, issue #814). NOT a migration. Run against a throwaway
-- Supabase BRANCH after 0001-0080 are applied. Single transaction, ROLLBACK at end.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0080_biometric_verification_record.test.sql
--
-- NOTE ON STYLE: this suite follows the house convention for supabase/tests — a plain
-- transactional psql script with plpgsql `assert` and a pg_temp.become() impersonation
-- helper (see 0044 / 0045 / 0061 / 0062). The repo does not use pgTAP anywhere and has
-- no pgtap extension or runner, so a pgTAP file could not actually be run here.
--
-- The contract under test (design spec docs/design/biometric-identity-validation-spec.md):
--   A. An admin of a Click the child is on CAN record a verification receipt.
--   B. The write is IDEMPOTENT on the client-supplied id (a retry never double-vouches).
--   C. WRITE GATING — a non-admin member cannot vouch; a stranger cannot vouch.
--   D. ROSTER GATING — an admin cannot vouch for a child who is not on THEIR Click's roster.
--   E. GLOBAL PER BIOMETRIC — a vouch made by the 7B teacher is visible from the
--      whole-school Click. This is the delegation property the whole design rests on.
--   F. SCOPED SURFACING — a plain member sees the TICK but NOT the validator detail.
--   G. READ GATING — a stranger cannot probe whether an arbitrary person id is verified.
--   H. The admin evidence read carries the validator + the Click they vouched under.
--   I. METADATA ONLY — the table has NO image / embedding / sample / raw-score column,
--      and no unexpected column at all.
--   J. FAIL-CLOSED — a 'not_confirmed' receipt records, and does NOT raise the tick.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_owner        uuid := gen_random_uuid();   -- the child's guardian; a member of both Clicks
    v_school_admin uuid := gen_random_uuid();   -- admin of the whole-school Click
    v_teacher      uuid := gen_random_uuid();   -- admin of the 7B Click (the delegated validator)
    v_member       uuid := gen_random_uuid();   -- an active, NON-admin member of the school Click
    v_stranger     uuid := gen_random_uuid();   -- no membership anywhere
    v_school       uuid;                        -- the whole-school Click
    v_class        uuid;                        -- the 7B Click
    v_empty        uuid;                        -- a Click the child is NOT on
    v_invite       text;
    v_person       uuid := gen_random_uuid();   -- the child, opted into BOTH Clicks
    v_person2      uuid := gen_random_uuid();   -- a second child, only ever not_confirmed
    v_vid          uuid := gen_random_uuid();   -- the client-supplied verification id
    v_vid2         uuid := gen_random_uuid();
    v_returned     uuid;
    v_err          text;
    v_count        int;
    v_bool         boolean;
    v_decision     public.biometric_verification_decision;
    v_bucket       public.biometric_confidence_bucket;
    v_validator    uuid;
    v_via          uuid;
begin
    -- ---- Seed five principals ----
    insert into auth.users (id, email) values
        (v_owner,        'owner@test.local'),
        (v_school_admin, 'schooladmin@test.local'),
        (v_teacher,      'teacher@test.local'),
        (v_member,       'member@test.local'),
        (v_stranger,     'stranger@test.local');

    perform pg_temp.become(v_owner);        perform public.create_account('owner@test.local');
    perform pg_temp.become(v_school_admin); perform public.create_account('schooladmin@test.local');
    perform pg_temp.become(v_teacher);      perform public.create_account('teacher@test.local');
    perform pg_temp.become(v_member);       perform public.create_account('member@test.local');
    perform pg_temp.become(v_stranger);     perform public.create_account('stranger@test.local');

    -- The school admin owns the whole-school Click; the teacher owns 7B. Two separate
    -- admins on two separate Clicks is the delegation shape the spec describes.
    perform pg_temp.become(v_school_admin);
    v_school := public.create_click(encode('sealed-school'::bytea, 'base64'), 'school');
    v_empty  := public.create_click(encode('sealed-empty'::bytea, 'base64'), 'school');

    perform pg_temp.become(v_teacher);
    v_class := public.create_click(encode('sealed-7b'::bytea, 'base64'), 'school');

    -- The guardian joins BOTH Clicks (fresh invite per join).
    perform pg_temp.become(v_school_admin); v_invite := public.create_invite(v_school);
    perform pg_temp.become(v_owner);        perform public.join_click(v_invite);
    perform pg_temp.become(v_school_admin); perform public.admit_member(v_school, v_owner);

    perform pg_temp.become(v_teacher);      v_invite := public.create_invite(v_class);
    perform pg_temp.become(v_owner);        perform public.join_click(v_invite);
    perform pg_temp.become(v_teacher);      perform public.admit_member(v_class, v_owner);

    -- A plain, non-admin member of the school Click.
    perform pg_temp.become(v_school_admin); v_invite := public.create_invite(v_school);
    perform pg_temp.become(v_member);       perform public.join_click(v_invite);
    perform pg_temp.become(v_school_admin); perform public.admit_member(v_school, v_member);

    -- The guardian's child, opted into BOTH Clicks. opt_in_person mints 'approved'
    -- directly since 0053 (guardian opt-in is immediate; admin curates by removal).
    perform pg_temp.become(v_owner);
    perform public.create_person(v_person, encode('sealed-name'::bytea, 'base64'), false, null);
    perform public.opt_in_person(v_school, v_person, null);
    perform public.opt_in_person(v_class,  v_person, null);
    -- A second child, on the school Click only.
    perform public.create_person(v_person2, encode('sealed-name-2'::bytea, 'base64'), false, null);
    perform public.opt_in_person(v_school, v_person2, null);

    -- =====================================================================
    -- CASE A — the 7B teacher (an admin of a Click the child is on) records a vouch.
    -- =====================================================================
    perform pg_temp.become(v_teacher);
    v_returned := public.record_biometric_verification(v_vid, v_person, v_class, 'verified', 'high');
    assert v_returned = v_vid, 'CASE A: the RPC must return the client-supplied verification id';

    select count(*) into v_count from public.biometric_verification where id = v_vid;
    assert v_count = 1, 'CASE A: exactly one receipt should exist';

    select validator_account_id, validated_via_click_id, decision, confidence_bucket
      into v_validator, v_via, v_decision, v_bucket
      from public.biometric_verification where id = v_vid;
    assert v_validator = v_teacher, 'CASE A: the validator must be the calling admin (auth.uid())';
    assert v_via = v_class, 'CASE A: the receipt must record the Click the vouch was made under';
    assert v_decision = 'verified', 'CASE A: the decision must round-trip';
    assert v_bucket = 'high', 'CASE A: the coarse confidence bucket must round-trip';
    raise notice 'CASE A passed: an entitled admin records a metadata-only vouch.';

    -- =====================================================================
    -- CASE B — IDEMPOTENT on the client-supplied id (a retry never double-vouches).
    -- =====================================================================
    v_returned := public.record_biometric_verification(v_vid, v_person, v_class, 'verified', 'high');
    assert v_returned = v_vid, 'CASE B: a replay must return the same id, not raise';
    select count(*) into v_count from public.biometric_verification where person_id = v_person;
    assert v_count = 1, 'CASE B: a replayed write must NOT mint a second vouch';
    raise notice 'CASE B passed: the write is idempotent on the client-supplied id.';

    -- =====================================================================
    -- CASE C — WRITE GATING. A non-admin member cannot vouch; nor can a stranger.
    -- =====================================================================
    perform pg_temp.become(v_member);
    begin
        perform public.record_biometric_verification(gen_random_uuid(), v_person, v_school, 'verified', 'high');
        raise exception 'CASE C FAILED: a non-admin member recorded a verification';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%',
                'CASE C: expected the not-an-admin error, got: ' || v_err;
    end;

    perform pg_temp.become(v_stranger);
    begin
        perform public.record_biometric_verification(gen_random_uuid(), v_person, v_school, 'verified', 'high');
        raise exception 'CASE C FAILED: a stranger recorded a verification';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%',
                'CASE C: expected the not-an-admin error for a stranger, got: ' || v_err;
    end;

    select count(*) into v_count from public.biometric_verification where person_id = v_person;
    assert v_count = 1, 'CASE C: no extra receipt should exist after the rejected writes';
    raise notice 'CASE C passed: only an admin may vouch.';

    -- =====================================================================
    -- CASE D — ROSTER GATING. An admin cannot vouch for a child who is not on
    -- THEIR Click's roster (person ids are not secret, so admin-ness alone is not enough).
    -- =====================================================================
    perform pg_temp.become(v_school_admin);
    begin
        perform public.record_biometric_verification(gen_random_uuid(), v_person, v_empty, 'verified', 'high');
        raise exception 'CASE D FAILED: an admin vouched for a child not on their Click roster';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not on the recognition roster%',
                'CASE D: expected the not-on-the-roster error, got: ' || v_err;
    end;
    raise notice 'CASE D passed: a vouch requires the child to be on the admin''s Click roster.';

    -- =====================================================================
    -- CASE E — GLOBAL PER BIOMETRIC. The 7B teacher's vouch is visible from the
    -- WHOLE-SCHOOL Click, which is the delegation property the design rests on:
    -- validated once by whoever knows the child, counts everywhere she lives.
    -- =====================================================================
    perform pg_temp.become(v_school_admin);
    select s.is_verified, s.verification_count, s.last_decision
      into v_bool, v_count, v_decision
      from public.get_biometric_verification_status(v_person) s;
    assert v_bool, 'CASE E: a vouch made under 7B must show as verified from the school Click';
    assert v_count = 1, 'CASE E: the status must count the vouch';
    assert v_decision = 'verified', 'CASE E: the latest decision must surface';
    raise notice 'CASE E passed: verification is global per biometric (7B vouch counts school-wide).';

    -- =====================================================================
    -- CASE F — SCOPED SURFACING. A plain member sees the TICK...
    -- =====================================================================
    perform pg_temp.become(v_member);
    select s.is_verified into v_bool from public.get_biometric_verification_status(v_person) s;
    assert v_bool, 'CASE F: an active member sharing a Click must see the global tick';

    -- ...but NOT the validator detail (that would quietly tell one Click's parents which
    -- OTHER school vouched for the child).
    begin
        select count(*) into v_count from public.list_biometric_verifications(v_person, v_school);
        raise exception 'CASE F FAILED: a non-admin member read the validator detail';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%',
                'CASE F: expected the not-an-admin error on the detail read, got: ' || v_err;
    end;
    raise notice 'CASE F passed: the tick is member-visible; the validator detail is admin-only.';

    -- =====================================================================
    -- CASE G — READ GATING. A stranger cannot probe an arbitrary person id.
    -- =====================================================================
    perform pg_temp.become(v_stranger);
    begin
        select count(*) into v_count from public.get_biometric_verification_status(v_person);
        raise exception 'CASE G FAILED: a stranger probed a person''s verification status';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%does not share a Click%',
                'CASE G: expected the does-not-share-a-Click error, got: ' || v_err;
    end;
    raise notice 'CASE G passed: a stranger cannot probe verification status.';

    -- =====================================================================
    -- CASE H — the admin evidence read carries the validator + the Click vouched under,
    -- and spans Clicks (the row surfaced under the school Click was made under 7B).
    -- =====================================================================
    perform pg_temp.become(v_school_admin);
    select count(*) into v_count from public.list_biometric_verifications(v_person, v_school);
    assert v_count = 1, 'CASE H: the admin evidence read must return the vouch';

    select r.validator_account_id, r.validated_via_click_id, r.decision
      into v_validator, v_via, v_decision
      from public.list_biometric_verifications(v_person, v_school) r;
    assert v_validator = v_teacher, 'CASE H: the evidence view must name who vouched';
    assert v_via = v_class, 'CASE H: the evidence view must name the Click vouched under (the org)';
    assert v_decision = 'verified', 'CASE H: the evidence view must carry the decision';
    raise notice 'CASE H passed: the admin evidence read carries validator + org, across Clicks.';

    -- =====================================================================
    -- CASE I — METADATA ONLY. The receipt must carry no face, no fingerprint, no score.
    -- =====================================================================
    assert to_regclass('public.biometric_verification') is not null,
        'CASE I: the verification table must exist';

    -- No column whose NAME suggests a face, a fingerprint, or a fine-grained score.
    select count(*) into v_count
      from information_schema.columns
     where table_schema = 'public'
       and table_name   = 'biometric_verification'
       and (column_name like '%image%'      or column_name like '%photo%'
         or column_name like '%embedding%'  or column_name like '%template%'
         or column_name like '%sample%'     or column_name like '%crop%'
         or column_name like '%frame%'      or column_name like '%thumb%'
         or column_name like '%ciphertext%' or column_name like '%blob%'
         or column_name like '%score%'      or column_name like '%similarity%'
         or column_name like '%cosine%'     or column_name like '%vector%');
    assert v_count = 0,
        'CASE I: biometric_verification must carry NO image/embedding/sample/raw-score column';

    -- Stronger: NO unexpected column at all. If someone adds one, this fails loudly and
    -- the metadata-only claim gets re-reviewed rather than silently eroding.
    select count(*) into v_count
      from information_schema.columns
     where table_schema = 'public'
       and table_name   = 'biometric_verification'
       and column_name not in ('id', 'person_id', 'validator_account_id',
                               'validated_via_click_id', 'decision',
                               'confidence_bucket', 'created_at');
    assert v_count = 0,
        'CASE I: an unexpected column appeared on biometric_verification — the record must stay metadata-only (ADR-0045)';

    -- And no bytea anywhere on the table (the shape a face or a fingerprint would take).
    select count(*) into v_count
      from information_schema.columns
     where table_schema = 'public'
       and table_name   = 'biometric_verification'
       and data_type = 'bytea';
    assert v_count = 0, 'CASE I: biometric_verification must carry no bytea column';
    raise notice 'CASE I passed: the receipt is metadata-only (no face, no fingerprint, no raw score).';

    -- =====================================================================
    -- CASE J — FAIL-CLOSED. A 'not_confirmed' receipt records, and does NOT raise a tick.
    -- =====================================================================
    perform pg_temp.become(v_school_admin);
    v_returned := public.record_biometric_verification(v_vid2, v_person2, v_school, 'not_confirmed', 'low');
    assert v_returned = v_vid2, 'CASE J: a not-confirmed receipt must record';

    select s.is_verified, s.last_decision, s.last_confidence_bucket, s.verification_count
      into v_bool, v_decision, v_bucket, v_count
      from public.get_biometric_verification_status(v_person2) s;
    assert not v_bool, 'CASE J: a not-confirmed vouch must NOT raise the verified tick';
    assert v_decision = 'not_confirmed', 'CASE J: the latest decision must surface as not_confirmed';
    assert v_bucket = 'low', 'CASE J: the coarse bucket must round-trip';
    assert v_count = 1, 'CASE J: the not-confirmed attempt is still counted';
    raise notice 'CASE J passed: not_confirmed records without ever greening the tick.';

    raise notice 'ALL CASES PASSED (0080 biometric verification record: gating, global-per-biometric, metadata-only, fail-closed).';
end$$;

rollback;
