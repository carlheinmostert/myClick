-- 0043_server_blind_pii.test.sql
--
-- Phase-1 privacy-contract coverage for issue #375 — the server-blind PII
-- guarantees across migrations 0020/0025 (person name + age band ciphertext),
-- 0023/0024 (Click name ciphertext, peek_invite no-plaintext-to-non-members).
-- NOT a migration. Run against a throwaway Supabase BRANCH after 0001-0034 are
-- applied. Single transaction, ROLLBACK at end.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0043_server_blind_pii.test.sql
--
-- The contract under test ("the company holding the servers cannot decrypt
-- anything sensitive" — CLAUDE.md):
--   A. create_person stores the name as CIPHERTEXT, not plaintext. The plaintext
--      name passed by the client never lands in any server-readable column; the
--      legacy display_name column holds only a derived non-PII 'Person <id-stub>'.
--   B. update_person re-seals the name as ciphertext; a rename does not leak the
--      new plaintext into any readable column.
--   C. peek_invite (a NON-MEMBER previewer) returns a DERIVED 'Click <id-stub>'
--      placeholder, NEVER the Click''s plaintext name and never the ciphertext.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin       uuid := gen_random_uuid();   -- Click creator/admin (a member)
    v_previewer   uuid := gen_random_uuid();   -- holds an invite token; NOT a member
    v_click       uuid;
    v_invite      text;
    v_person      uuid := gen_random_uuid();
    -- The SECRET plaintext the client seals client-side. The server must never
    -- store or return it. We use a recognisable sentinel and assert its absence.
    v_secret_name text := 'Aurora-Secret-Child-Name';
    v_secret_b64  text := encode(('CIPHERTEXT::' || v_secret_name)::bytea, 'base64');  -- stand-in sealed blob
    v_rename_name text := 'Renamed-Secret-Bob';
    v_rename_b64  text := encode(('CIPHERTEXT::' || v_rename_name)::bytea, 'base64');
    v_stored_pl   text;       -- the legacy display_name placeholder column
    v_stored_ct   bytea;      -- the ciphertext column
    v_count       int;
    v_stub        text;
    v_placeholder text;
begin
    -- ---- Seed two principals ----
    insert into auth.users (id, email) values
        (v_admin,     'admin@test.local'),
        (v_previewer, 'previewer@test.local');

    perform pg_temp.become(v_admin);     perform public.create_account('admin@test.local');
    perform pg_temp.become(v_previewer); perform public.create_account('previewer@test.local');

    -- =====================================================================
    -- CASE A — create_person stores the name as ciphertext, never plaintext.
    -- =====================================================================
    perform pg_temp.become(v_admin);
    perform public.create_person(v_person, v_secret_b64, false, null);

    select display_name, display_name_ciphertext
      into v_stored_pl, v_stored_ct
      from public.person where id = v_person;

    -- The ciphertext column holds exactly the bytes the client sealed.
    assert v_stored_ct = decode(v_secret_b64, 'base64'),
        'CASE A: display_name_ciphertext must hold the client-sealed blob';

    -- The legacy display_name column is the derived non-PII stub, NOT the secret.
    v_stub := 'Person ' || substr(replace(v_person::text, '-', ''), 1, 4);
    assert v_stored_pl = v_stub,
        'CASE A: legacy display_name must be the derived non-PII stub (' || v_stub || '), got: ' || coalesce(v_stored_pl, '<null>');
    assert position(v_secret_name in v_stored_pl) = 0,
        'CASE A: the plaintext name must NOT appear in the legacy display_name column';

    -- The secret plaintext appears NOWHERE readable on the person row (belt + braces).
    select count(*) into v_count from public.person p
     where p.id = v_person
       and (p.display_name = v_secret_name
            or p.display_name like '%' || v_secret_name || '%');
    assert v_count = 0, 'CASE A: the plaintext name must not be stored anywhere readable on the row';
    raise notice 'CASE A passed: create_person stores name as ciphertext; only a derived stub is server-readable.';

    -- =====================================================================
    -- CASE B — update_person re-seals the name as ciphertext (no plaintext leak).
    -- =====================================================================
    perform public.update_person(v_person, v_rename_b64, null);

    select display_name, display_name_ciphertext
      into v_stored_pl, v_stored_ct
      from public.person where id = v_person;

    assert v_stored_ct = decode(v_rename_b64, 'base64'),
        'CASE B: update_person must replace display_name_ciphertext with the new sealed blob';
    assert position(v_rename_name in coalesce(v_stored_pl, '')) = 0,
        'CASE B: the new plaintext name must NOT appear in the legacy display_name column';
    -- The legacy stub is left untouched by a rename (it carries no PII).
    assert v_stored_pl = v_stub,
        'CASE B: the legacy display_name stub is unchanged by a rename';
    raise notice 'CASE B passed: update_person re-seals the name; no plaintext leaks.';

    -- =====================================================================
    -- CASE C — peek_invite returns a DERIVED stub to a non-member, never plaintext.
    -- The Click is created with a sealed name; the previewer is not a member.
    -- =====================================================================
    perform pg_temp.become(v_admin);
    v_click  := public.create_click(encode(('CIPHERTEXT::Greenfield-3B-Secret')::bytea, 'base64'), 'school');
    v_invite := public.create_invite(v_click);

    -- The expected derived stub the non-member should see.
    v_stub := 'Click ' || substr(replace(v_click::text, '-', ''), 1, 4);

    -- The previewer (NOT a member) peeks the invite.
    perform pg_temp.become(v_previewer);

    select pi.click_name_placeholder
      into v_placeholder
      from public.peek_invite(v_invite) pi
     limit 1;

    assert v_placeholder = v_stub,
        'CASE C: peek_invite must return the derived ''Click <id-stub>'' (' || v_stub || '), got: ' || coalesce(v_placeholder, '<null>');
    assert position('Greenfield-3B-Secret' in v_placeholder) = 0,
        'CASE C: peek_invite must NOT leak the Click''s plaintext name to a non-member';

    -- peek_invite''s result shape exposes no ciphertext column at all — assert the
    -- placeholder it does return is the stub and carries no secret substring.
    raise notice 'CASE C passed: peek_invite gives a non-member only a derived id-stub, never the plaintext name.';

    raise notice 'ALL CASES PASSED (0020/0025 PII ciphertext at rest + 0024 peek_invite no-plaintext-to-non-members).';
end$$;

rollback;
