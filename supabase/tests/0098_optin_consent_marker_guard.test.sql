-- 0098_optin_consent_marker_guard.test.sql
--
-- Transactional contract test for DUP-1 (ADR-0052): opt_in_person's consent_ref SHAPE GUARD.
-- Canonical function: supabase/schema/functions/opt_in_person.sql; DDL restatement:
-- supabase/migrations/0098_optin_consent_marker_guard.sql.
--
-- THE CONTRACT UNDER TEST. consent_ref is stored in the clear, so opt_in_person must accept only values
-- that carry no PII:
--   1. NULL                                   -> ACCEPTED (every legacy caller passes nil).
--   2. inline-consent-v1:<valid ISO8601>      -> ACCEPTED (the live client's identity-free marker) and
--                                                persisted verbatim on the optin row.
--   3. 'John Smith, room 4' (free-text PII)   -> REJECTED (raises).
--   4. 'inline-consent-v1:not-a-timestamp'    -> REJECTED (malformed marker; fails the strict regex).
--   5. 'inline-consent-v1:2026-13-45T99:99:99Z' -> REJECTED (regex-shaped but an impossible instant; the
--                                                timestamptz cast raises).
-- Migration 0025 rejected ALL non-null values; 0053 silently dropped the guard; this restores it
-- shape-scoped to the marker.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with the migration chain applied:
--
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0098_optin_consent_marker_guard.test.sql
--
-- TEST-RIG CHOICES:
--   1. The canonical function is applied INSIDE this transaction (idempotent CREATE OR REPLACE), so the
--      test asserts the canonical text regardless of what body the harness built from the migration chain.
--   2. Principals are seeded by DIRECT insert (auth.users + account + guardianship) rather than via the
--      account-creation RPCs, to keep the test self-contained. pg_temp.become() sets the jwt sub claim so
--      auth.uid() / is_guardian resolve.
--   3. Everything runs in ONE transaction that ROLLS BACK at the end — no residue.

begin;

\i supabase/schema/functions/opt_in_person.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_guardian uuid := gen_random_uuid();
    v_child    uuid := gen_random_uuid();
    v_click    uuid := gen_random_uuid();
    v_marker   text := 'inline-consent-v1:' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
    v_optin_id uuid;
    v_stored   text;
    v_state    public.optin_state;
    v_raised   boolean;
begin
    -- ---- Fixture: one guardian, one guarded child, one live (non-archived) Click ----
    insert into auth.users (id, email) values (v_guardian, 'dup1-guardian@test.local');
    insert into public.account (id, auth_ref) values (v_guardian, 'dup1-guardian@test.local');
    insert into public.click (id, name, category) values (v_click, 'DUP1 Family Click', 'family');
    insert into public.person (id, display_name) values (v_child, 'DUP1 Child');
    insert into public.guardianship (account_id, person_id, role) values (v_guardian, v_child, 'primary');

    perform pg_temp.become(v_guardian);

    -- ===================================================================
    -- CASE 1 — NULL consent_ref is ACCEPTED
    -- ===================================================================
    v_optin_id := public.opt_in_person(v_click, v_child, null);
    select o.state, o.consent_ref into v_state, v_stored
      from public.optin o where o.id = v_optin_id;
    if v_optin_id is null then
        raise exception 'CASE 1 FAILED: null consent_ref should be accepted, got null optin id';
    end if;
    if v_state <> 'approved' then
        raise exception 'CASE 1 FAILED: expected state approved (immediate opt-in), got %', v_state;
    end if;
    if v_stored is not null then
        raise exception 'CASE 1 FAILED: expected stored consent_ref NULL, got %', v_stored;
    end if;
    raise notice 'CASE 1 PASS: null consent_ref accepted; state=approved; consent_ref NULL';

    -- ===================================================================
    -- CASE 2 — the identity-free marker is ACCEPTED and PERSISTED verbatim
    -- ===================================================================
    v_optin_id := public.opt_in_person(v_click, v_child, v_marker);
    select o.consent_ref into v_stored from public.optin o where o.id = v_optin_id;
    if v_stored is distinct from v_marker then
        raise exception 'CASE 2 FAILED: marker % should persist verbatim, stored %', v_marker, v_stored;
    end if;
    raise notice 'CASE 2 PASS: marker accepted + persisted verbatim: %', v_stored;

    -- ===================================================================
    -- CASE 3 — free-text PII is REJECTED (raises)
    -- ===================================================================
    v_raised := false;
    begin
        perform public.opt_in_person(v_click, v_child, 'John Smith, room 4');
    exception when others then
        v_raised := true;
    end;
    if not v_raised then
        raise exception 'CASE 3 FAILED: free-text PII consent_ref should have been rejected';
    end if;
    raise notice 'CASE 3 PASS: free-text PII rejected';

    -- ===================================================================
    -- CASE 4 — a malformed marker (bad timestamp portion) is REJECTED
    -- ===================================================================
    v_raised := false;
    begin
        perform public.opt_in_person(v_click, v_child, 'inline-consent-v1:not-a-timestamp');
    exception when others then
        v_raised := true;
    end;
    if not v_raised then
        raise exception 'CASE 4 FAILED: malformed marker should have been rejected';
    end if;
    raise notice 'CASE 4 PASS: malformed marker rejected';

    -- ===================================================================
    -- CASE 5 — a regex-shaped but IMPOSSIBLE instant is REJECTED (timestamptz cast raises)
    -- ===================================================================
    v_raised := false;
    begin
        perform public.opt_in_person(v_click, v_child, 'inline-consent-v1:2026-13-45T99:99:99Z');
    exception when others then
        v_raised := true;
    end;
    if not v_raised then
        raise exception 'CASE 5 FAILED: impossible-instant marker should have been rejected';
    end if;
    raise notice 'CASE 5 PASS: impossible-instant marker rejected';

    raise notice 'ALL 5 CASES PASSED';
end $$;

rollback;
