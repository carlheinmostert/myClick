-- 0079_structured_person_name.test.sql
--
-- Coverage for STRUCTURED NAMES — migration 0079's first name + surname as two independent ciphertexts,
-- captured at the FAMILY and inherited by every other Click (issue #813; guardian-binding spec §5.3).
-- NOT a migration (it lives outside supabase/migrations/, so it never auto-applies). Run against a
-- throwaway Supabase BRANCH database AFTER 0001-0079 are applied (it needs the real auth.users table +
-- the auth.uid() claim resolution 0012 wires). Everything runs inside a single transaction that ROLLS
-- BACK at the end, so it leaves no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0079_structured_person_name.test.sql
--
-- NOTE (unrun at authoring time): written WITH the migration but not executed — there was no live
-- branch DB in the build session (the slice is forbidden from touching a live DB). It is faithful to the
-- 0043/0045 test idiom (pg_temp.become to drive auth.uid(); plpgsql asserts; rollback at end) and to the
-- contract 0079 implements, and MUST be run against a branch before promotion.
--
-- The contract under test (migration 0079; guardian-binding spec §5.3; data-model.md §7.2/§7.3/§7.5):
--   A. FAMILY CAPTURE. enrol_person — the one self-family enrol commit — stores the first name and the
--      surname as TWO SEPARATE ciphertexts, sealed under the person's content key. Neither plaintext
--      lands in any server-readable column; the legacy display_name stays the non-PII id-stub.
--   B. OWNER READ-BACK. fetch_my_persons returns both structured ciphertexts to the guardian, with
--      structured_name_needs_backfill false once a first name exists.
--   C. INHERITANCE. A person opted into a SECOND (school) Click is read there by a member through
--      list_click_recognised_people and carries the SAME family-captured structured name — the school
--      never captured it. This is the "captured once at the family, inherited" invariant.
--   D. PROPAGATION. A surname filled/edited on the FAMILY record via update_person is what the school
--      Click reads on its very next read — with nothing synced and no per-Click copy to drift.
--   E. BACK-COMPAT. A caller that passes NO structured names (the trailing defaulted params) behaves
--      exactly as before: the display-name blob is written, the structured fields stay NULL, and
--      structured_name_needs_backfill reports true so the owning client backfills.
--   F. SURNAME IS OPTIONAL. A first name with no surname is a legitimate, complete capture:
--      structured_name_needs_backfill keys on the FIRST NAME only and stays false.
--   G. PARTIAL UPDATE. Renaming only the display name never wipes a captured surname (and vice versa).
--   H. RESUME NEVER WIPES. A re-enrol / re-import carrying no structured name (an older client, or a
--      biometrics-only re-sync) must NOT erase the surname the family captured — enrol_person's resume
--      path COALESCES the structured pair rather than replacing it.
--   I. ACCOUNT. set_my_display_name stores the account holder's structured first name + surname under
--      the vault key, and a legacy 1-arg call leaves them untouched.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin        uuid := gen_random_uuid();   -- the parent: family-Click admin, school-Click admin, the child's guardian
    v_family       uuid;                        -- the family Click — THE CAPTURE POINT
    v_school       uuid;                        -- a second Click that INHERITS the person
    v_gkv_family   uuid;                        -- family group-key version 1 (minted by create_click)
    v_person       uuid := gen_random_uuid();   -- the child captured at the family
    v_person_legacy uuid := gen_random_uuid();  -- a person minted WITHOUT structured names (back-compat case)
    v_person_nosur uuid := gen_random_uuid();   -- a person with a first name and NO surname (optional case)
    v_optin        uuid;
    v_embeds       jsonb;

    -- The SECRET plaintexts the client seals client-side. The server must never store or return them.
    -- Recognisable sentinels so their absence can be asserted.
    v_first_pt     text := 'Sally-Secret-First';
    v_sur_pt       text := 'Mbeki-Secret-Surname';
    v_sur2_pt      text := 'Nkosi-Corrected-Surname';   -- the guardian corrects the surname on the FAMILY record
    v_display_b64  text := encode(('CIPHERTEXT::Sally Mbeki')::bytea, 'base64');
    v_first_b64    text := encode(('CIPHERTEXT::' || v_first_pt)::bytea, 'base64');
    v_sur_b64      text := encode(('CIPHERTEXT::' || v_sur_pt)::bytea, 'base64');
    v_sur2_b64     text := encode(('CIPHERTEXT::' || v_sur2_pt)::bytea, 'base64');

    v_ct_first     bytea;
    v_ct_sur       bytea;
    v_stored_pl    text;
    v_read_first   text;
    v_read_sur     text;
    v_read_display text;
    v_backfill     boolean;
    v_stub         text;
    v_count        int;
begin
    -- ---- Seed the principal (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values (v_admin, 'parent@test.local');
    perform pg_temp.become(v_admin);
    perform public.create_account('parent@test.local');

    -- The FAMILY Click (auto: active admin membership + GroupKeyVersion 1) — the roster source.
    v_family := public.create_click(encode('sealed-family-name'::bytea, 'base64'), 'family');
    select id into v_gkv_family from public.group_key_version where click_id = v_family and version = 1;

    -- A SCHOOL Click the child will later join. The same account admins it, which is what lets this
    -- single-principal test drive the opt-in + approval; the INHERITANCE being proven is about the
    -- person row and the Click's group wrap, not about who the admin happens to be.
    v_school := public.create_click(encode('sealed-school-name'::bytea, 'base64'), 'school');

    v_embeds := jsonb_build_array(
        jsonb_build_object('template_index', 0, 'ciphertext', encode('emb-0'::bytea, 'base64')),
        jsonb_build_object('template_index', 1, 'ciphertext', encode('emb-1'::bytea, 'base64')));

    -- =====================================================================
    -- CASE A — FAMILY CAPTURE. enrol_person seals first name + surname as TWO ciphertexts.
    -- =====================================================================
    perform public.enrol_person(
        v_person,
        v_display_b64,
        encode('sealed-age'::bytea, 'base64'),
        false,
        v_family,
        v_gkv_family,
        v_embeds,
        encode('vault-wrap'::bytea, 'base64'),
        encode('group-wrap'::bytea, 'base64'),
        'mfn-v1',
        v_first_b64,
        v_sur_b64);

    select first_name_ciphertext, surname_ciphertext, display_name
      into v_ct_first, v_ct_sur, v_stored_pl
      from public.person where id = v_person;

    assert v_ct_first = decode(v_first_b64, 'base64'),
        'CASE A: first_name_ciphertext must hold exactly the client-sealed first-name blob';
    assert v_ct_sur = decode(v_sur_b64, 'base64'),
        'CASE A: surname_ciphertext must hold exactly the client-sealed surname blob';
    assert v_ct_first <> v_ct_sur,
        'CASE A: the first name and surname must be TWO INDEPENDENT ciphertexts, not one blob';

    -- The legacy display_name column is the derived non-PII stub, never a name.
    v_stub := 'Person ' || substr(replace(v_person::text, '-', ''), 1, 4);
    assert v_stored_pl = v_stub,
        'CASE A: legacy display_name must stay the derived non-PII stub (' || v_stub || '), got: ' || coalesce(v_stored_pl, '<null>');

    -- Neither plaintext appears ANYWHERE server-readable on the person row (belt + braces).
    select count(*) into v_count from public.person p
     where p.id = v_person
       and (p.display_name like '%' || v_first_pt || '%'
            or p.display_name like '%' || v_sur_pt || '%');
    assert v_count = 0, 'CASE A: no structured-name plaintext may be stored in any readable column';
    raise notice 'CASE A passed: the family capture seals first name + surname as two separate ciphertexts.';

    -- =====================================================================
    -- CASE B — OWNER READ-BACK via fetch_my_persons (guardian-scoped).
    -- =====================================================================
    select f.first_name_ciphertext, f.surname_ciphertext, f.structured_name_needs_backfill
      into v_read_first, v_read_sur, v_backfill
      from public.fetch_my_persons() f
     where f.person_id = v_person;

    assert decode(v_read_first, 'base64') = decode(v_first_b64, 'base64'),
        'CASE B: fetch_my_persons must return the sealed FIRST NAME to the guardian';
    assert decode(v_read_sur, 'base64') = decode(v_sur_b64, 'base64'),
        'CASE B: fetch_my_persons must return the sealed SURNAME to the guardian';
    assert v_backfill = false,
        'CASE B: structured_name_needs_backfill must be FALSE once a first name is captured';
    raise notice 'CASE B passed: the owner reads both structured ciphertexts back.';

    -- =====================================================================
    -- CASE C — INHERITANCE. The child joins the SCHOOL Click; a member reads the SAME structured name
    -- the FAMILY captured. The school never captures a name of its own.
    -- =====================================================================
    v_optin := public.opt_in_person(v_school, v_person, null::text);
    perform public.approve_optin(v_optin);

    -- NB — no `.group` content-key wrap is seeded under the SCHOOL's group key here, so this read's
    -- wrap columns come back NULL (list_click_recognised_people LEFT JOINs the wrap, so the row still
    -- returns). That is deliberate and does not weaken the case: the wrap is what a member would use to
    -- OPEN the name on-device, and a test using stand-in blobs cannot prove real decryption anyway. What
    -- 0079 changes — and what is asserted — is the structured-name columns, which live on the PERSON row
    -- and reach the read through the person join, not through the wrap.
    select r.first_name_ciphertext, r.surname_ciphertext, r.structured_name_needs_backfill
      into v_read_first, v_read_sur, v_backfill
      from public.list_click_recognised_people(v_school) r
     where r.person_id = v_person;

    assert v_read_first is not null,
        'CASE C: the school Click must see the person (the opt-in is approved)';
    assert decode(v_read_first, 'base64') = decode(v_first_b64, 'base64'),
        'CASE C: the school Click must INHERIT the family-captured FIRST NAME, byte for byte';
    assert decode(v_read_sur, 'base64') = decode(v_sur_b64, 'base64'),
        'CASE C: the school Click must INHERIT the family-captured SURNAME, byte for byte';
    assert v_backfill = false,
        'CASE C: an inherited structured name must not report needing backfill';

    -- The inheritance is STRUCTURAL: exactly ONE person row backs both Clicks. Prove there is no
    -- per-Click copy that could drift.
    select count(*) into v_count from public.person where id = v_person;
    assert v_count = 1,
        'CASE C: inheritance must read ONE person row — a per-Click copy would be able to drift';
    raise notice 'CASE C passed: the school INHERITS the family-captured structured name (one row, no copy).';

    -- =====================================================================
    -- CASE D — PROPAGATION. The guardian corrects the surname on the FAMILY record; the school Click
    -- reads the new value on its next read, with nothing synced.
    -- =====================================================================
    perform public.update_person(v_person, null::text, null::text, null::text, v_sur2_b64);

    select r.first_name_ciphertext, r.surname_ciphertext
      into v_read_first, v_read_sur
      from public.list_click_recognised_people(v_school) r
     where r.person_id = v_person;

    assert decode(v_read_sur, 'base64') = decode(v_sur2_b64, 'base64'),
        'CASE D: a surname edited on the FAMILY record must propagate to the inheriting school Click';
    assert decode(v_read_first, 'base64') = decode(v_first_b64, 'base64'),
        'CASE D: editing the surname must NOT disturb the first name';
    raise notice 'CASE D passed: a family-record surname edit propagates to every inheriting Click.';

    -- =====================================================================
    -- CASE E — BACK-COMPAT. A caller passing NO structured names writes the blob and leaves the
    -- structured fields NULL, reporting needs-backfill. Then update_person backfills them.
    -- =====================================================================
    perform public.create_person(v_person_legacy, encode('CIPHERTEXT::Legacy Blob'::bytea, 'base64'));

    select first_name_ciphertext, surname_ciphertext
      into v_ct_first, v_ct_sur
      from public.person where id = v_person_legacy;
    assert v_ct_first is null and v_ct_sur is null,
        'CASE E: a caller passing no structured names must leave BOTH structured fields NULL';

    select f.structured_name_needs_backfill, f.display_name_ciphertext
      into v_backfill, v_read_display
      from public.fetch_my_persons() f
     where f.person_id = v_person_legacy;
    assert v_backfill = true,
        'CASE E: a row with no first name must report structured_name_needs_backfill = TRUE';
    assert decode(v_read_display, 'base64') = decode(encode('CIPHERTEXT::Legacy Blob'::bytea, 'base64'), 'base64'),
        'CASE E: the legacy display-name blob must still be written and readable (back-compat)';

    -- The client backfills: seal first + surname locally, write them through the rename seam.
    perform public.update_person(v_person_legacy, null::text, null::text, v_first_b64, v_sur_b64);
    select f.structured_name_needs_backfill into v_backfill
      from public.fetch_my_persons() f where f.person_id = v_person_legacy;
    assert v_backfill = false,
        'CASE E: update_person must backfill the structured name in place (needs_backfill clears)';
    raise notice 'CASE E passed: pre-0079 callers keep working, and update_person backfills the structured name.';

    -- =====================================================================
    -- CASE F — SURNAME IS OPTIONAL. A first name with no surname is a complete capture; the backfill
    -- flag keys on the FIRST NAME only, so a missing surname must NOT ask for a backfill.
    -- =====================================================================
    perform public.create_person(
        v_person_nosur, encode('CIPHERTEXT::Just Sally'::bytea, 'base64'), false, null::text, v_first_b64, null::text);

    select f.surname_ciphertext, f.structured_name_needs_backfill
      into v_read_sur, v_backfill
      from public.fetch_my_persons() f
     where f.person_id = v_person_nosur;

    assert v_read_sur is null,
        'CASE F: a person captured without a surname must have a NULL surname (optional by design)';
    assert v_backfill = false,
        'CASE F: a missing SURNAME must NOT report needing backfill — only a missing FIRST NAME does';
    raise notice 'CASE F passed: the surname is optional at family capture; only a missing first name asks for backfill.';

    -- =====================================================================
    -- CASE G — PARTIAL UPDATE. Renaming only the display name must not wipe the captured surname.
    -- =====================================================================
    perform public.update_person(v_person, encode('CIPHERTEXT::Renamed Blob'::bytea, 'base64'), null::text, null::text, null::text);

    select first_name_ciphertext, surname_ciphertext
      into v_ct_first, v_ct_sur
      from public.person where id = v_person;
    assert v_ct_sur = decode(v_sur2_b64, 'base64'),
        'CASE G: a display-name-only rename must NOT wipe the captured surname';
    assert v_ct_first = decode(v_first_b64, 'base64'),
        'CASE G: a display-name-only rename must NOT wipe the captured first name';
    raise notice 'CASE G passed: the partial-update convention protects the structured pair.';

    -- =====================================================================
    -- CASE H — RESUME NEVER WIPES. A re-enrol carrying NO structured name (an older client, or a
    -- biometrics-only re-sync) must leave the family-captured surname intact.
    -- =====================================================================
    perform public.enrol_person(
        v_person,
        v_display_b64,
        encode('sealed-age'::bytea, 'base64'),
        false,
        v_family,
        v_gkv_family,
        v_embeds,
        encode('vault-wrap'::bytea, 'base64'),
        encode('group-wrap'::bytea, 'base64'),
        'mfn-v1');   -- NB: no structured args — the pre-0079 call shape

    select first_name_ciphertext, surname_ciphertext
      into v_ct_first, v_ct_sur
      from public.person where id = v_person;
    assert v_ct_first = decode(v_first_b64, 'base64'),
        'CASE H: a re-enrol without structured names must NOT wipe the captured first name';
    assert v_ct_sur = decode(v_sur2_b64, 'base64'),
        'CASE H: a re-enrol without structured names must NOT wipe the captured surname';

    -- And the inheriting Click still reads it.
    select r.surname_ciphertext into v_read_sur
      from public.list_click_recognised_people(v_school) r where r.person_id = v_person;
    assert decode(v_read_sur, 'base64') = decode(v_sur2_b64, 'base64'),
        'CASE H: the inheriting Click still reads the surname after a structured-less re-enrol';
    raise notice 'CASE H passed: a re-enrol without structured names preserves the captured pair (coalesce, not replace).';

    -- =====================================================================
    -- CASE I — ACCOUNT. The account holder's structured name, sealed under the VAULT key.
    -- =====================================================================
    perform public.set_my_display_name(
        encode('CIPHERTEXT::Parent Blob'::bytea, 'base64'), v_first_b64, v_sur_b64);

    select first_name_ciphertext, surname_ciphertext
      into v_ct_first, v_ct_sur
      from public.account where id = v_admin;
    assert v_ct_first = decode(v_first_b64, 'base64'),
        'CASE I: set_my_display_name must store the account FIRST NAME ciphertext';
    assert v_ct_sur = decode(v_sur_b64, 'base64'),
        'CASE I: set_my_display_name must store the account SURNAME ciphertext';

    -- A legacy 1-arg call must not wipe them (the partial-update convention).
    perform public.set_my_display_name(encode('CIPHERTEXT::Parent Blob v2'::bytea, 'base64'));
    select first_name_ciphertext, surname_ciphertext
      into v_ct_first, v_ct_sur
      from public.account where id = v_admin;
    assert v_ct_first = decode(v_first_b64, 'base64') and v_ct_sur = decode(v_sur_b64, 'base64'),
        'CASE I: a legacy 1-arg set_my_display_name must NOT wipe the account structured name';
    raise notice 'CASE I passed: the account carries a structured name under the vault key; legacy callers do not wipe it.';

    raise notice 'ALL CASES PASSED (0079 structured names: family capture, inheritance, propagation, back-compat, optional surname).';
end$$;

rollback;
