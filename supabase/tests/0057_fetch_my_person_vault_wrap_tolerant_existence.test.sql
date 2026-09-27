-- 0057_fetch_my_person_vault_wrap_tolerant_existence.test.sql
--
-- Coverage for the non-throwing existence probe behaviour introduced in
-- migration 0057. The fix changed fetch_my_person_vault_wrap so it raises
-- ONLY when an EXISTING person is not guarded by the caller — a brand-new
-- person (no row yet) returns NULL instead of raising. This is what makes
-- CryptoCore.personHasServerRecord a non-throwing probe for the MINT-vs-REUSE
-- decision during enrolment (#496/#507). NOT a migration — run against a
-- throwaway branch DB AFTER 0001-0057 are applied.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0057_fetch_my_person_vault_wrap_tolerant_existence.test.sql
--
-- Contract under test (migration 0057):
--   A. NONEXISTENT person → NULL (no raise). The non-throwing existence probe
--      path: any caller asking about a UUID that has no person row gets NULL.
--      This is the critical fix — previously it raised 'caller is not a guardian'
--      for new enrolments.
--   B. OWNED person with no vault wrap → NULL. A person the caller guards but
--      which has no content_key_wrap row with wrapped_under='vault_key' returns
--      NULL (existing behaviour, must still hold).
--   C. OWNED person with a vault wrap → the wrap's base64 ciphertext. The happy
--      path: the caller is a guardian and a vault wrap exists.
--   D. AUTH GATE (existing person, foreign caller) → RAISES. An existing person
--      whose guardian is a DIFFERENT account must still raise for any other caller
--      (the real authz violation that was preserved in the fix).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_guardian   uuid := gen_random_uuid();  -- legitimate owner
    v_stranger   uuid := gen_random_uuid();  -- no relationship
    v_person     uuid := gen_random_uuid();  -- child enrolled by v_guardian
    v_phantom    uuid := gen_random_uuid();  -- UUID with NO person row at all
    v_wrap_bytes bytea := 'FAKEWRAPCIPHERTEXT'::bytea;
    v_result     text;
    v_err        text;
    v_gkv        uuid;
begin
    -- ---- Seed two real principals ----
    insert into auth.users (id, email) values
        (v_guardian, 'guardian@test.local'),
        (v_stranger, 'stranger@test.local');

    perform pg_temp.become(v_guardian);
    perform public.create_account('guardian@test.local');
    perform pg_temp.become(v_stranger);
    perform public.create_account('stranger@test.local');

    -- Guardian creates the child person (guardianship is minted by create_person).
    perform pg_temp.become(v_guardian);
    perform public.create_person(
        v_person,
        encode('sealed-name'::bytea, 'base64'),
        false,
        null
    );

    -- =====================================================================
    -- CASE A — NONEXISTENT person UUID → NULL (the non-throwing probe fix).
    -- Before migration 0057 this raised 'caller is not a guardian'; after it
    -- should return NULL silently so personHasServerRecord works on new enrolments.
    -- =====================================================================
    perform pg_temp.become(v_guardian);
    v_result := public.fetch_my_person_vault_wrap(v_phantom);
    if v_result is not null then
        raise exception 'CASE A FAILED: expected NULL for nonexistent person, got %', v_result;
    end if;

    -- Also verify a STRANGER asking about a nonexistent person also gets NULL (not a raise).
    perform pg_temp.become(v_stranger);
    v_result := public.fetch_my_person_vault_wrap(v_phantom);
    if v_result is not null then
        raise exception 'CASE A (stranger) FAILED: expected NULL for nonexistent person, got %', v_result;
    end if;

    -- =====================================================================
    -- CASE B — OWNED person with NO vault wrap → NULL.
    -- =====================================================================
    perform pg_temp.become(v_guardian);
    v_result := public.fetch_my_person_vault_wrap(v_person);
    if v_result is not null then
        raise exception 'CASE B FAILED: expected NULL for person with no vault wrap, got %', v_result;
    end if;

    -- =====================================================================
    -- CASE C — OWNED person WITH a vault wrap → base64 ciphertext.
    -- Insert a synthetic content_key_wrap row (vault_key wrap) directly since
    -- the full enrol_person call would require a live CoreML model + group key.
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, wrapped_content_key)
    values (v_person, 'vault_key', v_wrap_bytes);

    perform pg_temp.become(v_guardian);
    v_result := public.fetch_my_person_vault_wrap(v_person);
    if v_result is null then
        raise exception 'CASE C FAILED: expected base64 wrap, got NULL';
    end if;
    if v_result <> encode(v_wrap_bytes, 'base64') then
        raise exception 'CASE C FAILED: wrap mismatch — expected %, got %',
            encode(v_wrap_bytes, 'base64'), v_result;
    end if;

    -- =====================================================================
    -- CASE D — EXISTING person, FOREIGN caller → RAISES (authz violation).
    -- =====================================================================
    begin
        perform pg_temp.become(v_stranger);
        v_result := public.fetch_my_person_vault_wrap(v_person);
        raise exception 'CASE D FAILED: stranger call on existing person should have raised';
    exception when others then
        v_err := sqlerrm;
        if v_err not ilike '%not a guardian%' then
            raise exception 'CASE D FAILED: unexpected error: %', v_err;
        end if;
    end;

    raise notice 'All fetch_my_person_vault_wrap cases passed.';
end;
$$;

rollback;
