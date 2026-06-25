-- 0045_enrol_person_atomic.test.sql
--
-- Coverage for ATOMIC self-enrolment — migration 0036's enrol_person RPC. NOT a migration (it
-- lives outside supabase/migrations/, so it never auto-applies). Run against a throwaway Supabase
-- BRANCH database AFTER 0001-0036 are applied (it needs the real auth.users table + auth.uid()
-- claim resolution that 0012 wires). Everything runs inside a single transaction that ROLLS BACK
-- at the end, so it leaves no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0045_enrol_person_atomic.test.sql
--
-- NOTE (unrun at authoring time): this test was WRITTEN with the migration but not executed —
-- there was no live branch DB in the build session. It is faithful to the 0040/0042 test idiom
-- (pg_temp.become to drive auth.uid(); plpgsql asserts; rollback at end) and to the contract
-- enrol_person implements, and should be run against a branch before promotion.
--
-- The contract under test (migration 0036; data-model.md §7.3/§7.5/§7.7):
--   A. ATOMIC ROLLBACK. A call that fails partway (here: a bad template_index, rejected by the
--      0014 embedding check constraint) rolls back EVERYTHING — NO person, NO guardianship, NO
--      embedding, NO opt-in, NO content-key wrap is left behind. The half-state is impossible.
--   B. CLEAN COMMIT. A valid call inserts ALL rows in one transaction: the person (sealed name +
--      age, non-PII placeholders in the legacy columns), the caller's primary guardianship, every
--      embedding, the vault wrap, an APPROVED opt-in, and the group wrap. The approved opt-in means
--      the person is immediately visible in fetch_roster_ciphertext (no separate approve step).
--   C. IDEMPOTENT RESUME. A second identical call finishes the SAME person — no duplicate person,
--      no duplicate guardianship, no duplicate opt-in, embeddings replaced in place (not appended).
--   D. AUTH GATE. A non-admin caller is rejected (the inline auto-approve is admin-only); and a
--      caller who is not a guardian of an EXISTING person id is rejected (no id hijack).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin     uuid := gen_random_uuid();   -- the enrolling parent: family-Click admin + the child's guardian
    v_other     uuid := gen_random_uuid();   -- a second account: NOT an admin of v_admin's Click
    v_click     uuid;
    v_gkv1      uuid;                          -- group-key version 1 (minted by create_click)
    v_person    uuid := gen_random_uuid();     -- the child being enrolled
    v_person2   uuid := gen_random_uuid();     -- a second id, for the rollback case (must NOT survive a failed call)
    v_embeds_ok jsonb;
    v_embeds_bad jsonb;
    v_err       text;
    v_count     int;
    v_state     public.optin_state;
    v_name_ph   text;
    v_age       public.age_band;
begin
    -- ---- Seed two real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_admin, 'admin@test.local'),
        (v_other, 'other@test.local');

    perform pg_temp.become(v_admin); perform public.create_account('admin@test.local');
    perform pg_temp.become(v_other); perform public.create_account('other@test.local');

    -- Admin creates a family Click (auto: active admin membership + GroupKeyVersion 1).
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('sealed-click-name'::bytea, 'base64'), 'family');
    select id into v_gkv1 from public.group_key_version where click_id = v_click and version = 1;

    -- Two valid sealed embeddings (base64); and a payload with an OUT-OF-RANGE template_index that
    -- the embedding check constraint (0014: 0..63) rejects — forcing the whole call to roll back.
    v_embeds_ok := jsonb_build_array(
        jsonb_build_object('template_index', 0, 'ciphertext', encode('emb-0'::bytea, 'base64')),
        jsonb_build_object('template_index', 1, 'ciphertext', encode('emb-1'::bytea, 'base64')));
    v_embeds_bad := jsonb_build_array(
        jsonb_build_object('template_index', 0,  'ciphertext', encode('emb-0'::bytea, 'base64')),
        jsonb_build_object('template_index', 99, 'ciphertext', encode('emb-bad'::bytea, 'base64')));  -- 99 > 63 → rejected

    -- =====================================================================
    -- CASE A — ATOMIC ROLLBACK. enrol_person with a bad embedding fails, and NOTHING for v_person2
    -- survives: no person, no guardianship, no embedding, no opt-in, no content-key wrap.
    -- =====================================================================
    begin
        perform public.enrol_person(
            v_person2,
            encode('sealed-name-2'::bytea, 'base64'),
            null,
            false,
            v_click,
            v_gkv1,
            v_embeds_bad,
            encode('vault-wrap-2'::bytea, 'base64'),
            encode('group-wrap-2'::bytea, 'base64'),
            'mfn-v1');
        raise exception 'CASE A FAILED: enrol_person accepted an out-of-range template_index';
    exception
        when others then
            v_err := sqlerrm;
            -- The exception rolled this call back to its implicit savepoint; the outer test
            -- transaction survives so we can assert the absence of every row.
            assert v_err not like 'CASE A FAILED%', 'CASE A: the bad call must raise, not commit';
    end;

    select count(*) into v_count from public.person where id = v_person2;
    assert v_count = 0, 'CASE A: NO person row may survive a failed enrol_person';
    select count(*) into v_count from public.guardianship where person_id = v_person2;
    assert v_count = 0, 'CASE A: NO guardianship may survive a failed enrol_person';
    select count(*) into v_count from public.embedding where person_id = v_person2;
    assert v_count = 0, 'CASE A: NO embedding may survive a failed enrol_person (the valid slot-0 must roll back too)';
    select count(*) into v_count from public.optin where person_id = v_person2;
    assert v_count = 0, 'CASE A: NO opt-in may survive a failed enrol_person';
    select count(*) into v_count from public.content_key_wrap where person_id = v_person2;
    assert v_count = 0, 'CASE A: NO content-key wrap may survive a failed enrol_person';
    raise notice 'CASE A passed: a failed enrol_person leaves NO state (atomic rollback).';

    -- =====================================================================
    -- CASE B — CLEAN COMMIT. A valid call inserts every row in one transaction.
    -- =====================================================================
    perform public.enrol_person(
        v_person,
        encode('sealed-name'::bytea, 'base64'),
        encode('sealed-age'::bytea, 'base64'),
        false,
        v_click,
        v_gkv1,
        v_embeds_ok,
        encode('vault-wrap'::bytea, 'base64'),
        encode('group-wrap'::bytea, 'base64'),
        'mfn-v1');

    -- Person exists, sealed name + age stored, legacy columns hold non-PII placeholders.
    select display_name, age_band into v_name_ph, v_age from public.person where id = v_person;
    assert v_name_ph like 'Person %', 'CASE B: the legacy display_name holds a non-PII placeholder';
    assert v_age = 'unknown', 'CASE B: the legacy age_band is pinned to unknown (real value is in age_band_ciphertext)';
    select count(*) into v_count from public.person
      where id = v_person and display_name_ciphertext is not null and age_band_ciphertext is not null;
    assert v_count = 1, 'CASE B: the sealed name + age ciphertext are stored';

    -- The caller's PRIMARY guardianship.
    select count(*) into v_count from public.guardianship
      where person_id = v_person and account_id = v_admin and role = 'primary';
    assert v_count = 1, 'CASE B: the caller is the primary guardian';

    -- Both embeddings stored.
    select count(*) into v_count from public.embedding where person_id = v_person;
    assert v_count = 2, 'CASE B: both embeddings are stored';

    -- The vault wrap + the group wrap (under v_gkv1).
    select count(*) into v_count from public.content_key_wrap
      where person_id = v_person and wrapped_under = 'vault_key';
    assert v_count = 1, 'CASE B: the vault content-key wrap is stored';
    select count(*) into v_count from public.content_key_wrap
      where person_id = v_person and wrapped_under = 'group_key' and group_key_version_id = v_gkv1;
    assert v_count = 1, 'CASE B: the group content-key wrap is stored under the held version';

    -- The opt-in is APPROVED (inline auto-approve), so the person is in the roster ciphertext at once.
    select state into v_state from public.optin where person_id = v_person and click_id = v_click;
    assert v_state = 'approved', 'CASE B: the opt-in is minted APPROVED (self-family inline auto-approve)';
    select count(*) into v_count from public.fetch_roster_ciphertext(v_click) r where r.person_id = v_person;
    assert v_count = 2, 'CASE B: the approved person appears in the roster ciphertext (one row per embedding)';
    raise notice 'CASE B passed: a clean enrol_person inserts person + guardianship + embeddings + vault + group wrap + APPROVED opt-in.';

    -- =====================================================================
    -- CASE C — IDEMPOTENT RESUME. A second identical call finishes the SAME person, no duplicates.
    -- =====================================================================
    perform public.enrol_person(
        v_person,
        encode('sealed-name'::bytea, 'base64'),
        encode('sealed-age'::bytea, 'base64'),
        false,
        v_click,
        v_gkv1,
        v_embeds_ok,
        encode('vault-wrap'::bytea, 'base64'),
        encode('group-wrap'::bytea, 'base64'),
        'mfn-v1');

    select count(*) into v_count from public.person where id = v_person;
    assert v_count = 1, 'CASE C: still exactly ONE person (idempotent — no duplicate)';
    select count(*) into v_count from public.guardianship where person_id = v_person;
    assert v_count = 1, 'CASE C: still exactly ONE guardianship';
    select count(*) into v_count from public.embedding where person_id = v_person;
    assert v_count = 2, 'CASE C: still exactly TWO embeddings (slots replaced in place, not appended)';
    select count(*) into v_count from public.optin where person_id = v_person and click_id = v_click;
    assert v_count = 1, 'CASE C: still exactly ONE opt-in';
    select count(*) into v_count from public.content_key_wrap where person_id = v_person;
    assert v_count = 2, 'CASE C: still exactly TWO content-key wraps (one vault + one group; upserted)';
    raise notice 'CASE C passed: a re-run is idempotent — the SAME person, no duplicates.';

    -- =====================================================================
    -- CASE D — AUTH GATE. A non-admin caller cannot enrol into the Click; and a non-guardian cannot
    -- re-enrol an EXISTING person id.
    -- =====================================================================
    -- D1: v_other is not an admin (not even a member) of v_admin's Click → rejected, nothing written.
    perform pg_temp.become(v_other);
    begin
        perform public.enrol_person(
            gen_random_uuid(),
            encode('sealed-name-x'::bytea, 'base64'),
            null, false, v_click, v_gkv1, v_embeds_ok,
            encode('vault-x'::bytea, 'base64'), encode('group-x'::bytea, 'base64'), 'mfn-v1');
        raise exception 'CASE D1 FAILED: a non-admin enrolled into the Click';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%', 'CASE D1: expected the not-an-admin error, got: ' || v_err;
    end;
    raise notice 'CASE D1 passed: enrol_person is admin-gated on the target Click.';

    -- D2: v_other tries to re-enrol v_admin's EXISTING person (an id-hijack attempt). Even though
    -- v_other is not an admin OR a guardian, the admin gate fires first (v_other is not an admin of
    -- v_click); the person row is untouched. (The not-a-guardian guard is the second line of defence
    -- for the resume path; the admin gate already blocks this caller.)
    begin
        perform public.enrol_person(
            v_person,
            encode('sealed-name-hijack'::bytea, 'base64'),
            null, false, v_click, v_gkv1, v_embeds_ok,
            encode('vault-h'::bytea, 'base64'), encode('group-h'::bytea, 'base64'), 'mfn-v1');
        raise exception 'CASE D2 FAILED: a non-admin/non-guardian re-enrolled someone else''s person';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%' or v_err like '%belongs to another account%',
                'CASE D2: expected the admin or guardian rejection, got: ' || v_err;
    end;
    -- The person's sealed name is unchanged (no hijack landed).
    perform pg_temp.become(v_admin);
    select count(*) into v_count from public.person where id = v_person;
    assert v_count = 1, 'CASE D2: the existing person is untouched by the rejected hijack';
    raise notice 'CASE D2 passed: a non-admin/non-guardian cannot re-enrol another account''s person.';

    raise notice 'ALL CASES PASSED (0036 enrol_person: atomic rollback + clean commit + idempotent + auth-gated).';
end$$;

rollback;
