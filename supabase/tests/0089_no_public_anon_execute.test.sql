-- 0089_no_public_anon_execute.test.sql
--
-- STANDING ACL GUARD -- asserts that no function in the `public` or `private`
-- schemas is executable by PUBLIC or by anon, outside an explicit allowlist.
--
-- Run against a throwaway/local database after migrations through 0089:
--
--   psql "$LOCAL_DB_URL" -f supabase/tests/0089_no_public_anon_execute.test.sql
--
-- NOTE ON WHEN THIS ACTUALLY RUNS: this note used to say CI never executed
-- supabase/tests/ and that this file could not block a PR. That is STALE, and the
-- correction matters. .github/workflows/supabase-sql-tests.yml has since merged:
-- it runs on every `pull_request` with NO path filter, replays the migration chain
-- from zero, re-applies supabase/schema/functions/ (ADR-0050), then globs
-- supabase/tests/*.test.sql and refuses to report success on an empty glob. So
-- THIS FILE IS A LIVE GATE and a grant regression fails the PR.
--
-- That matters beyond tidiness. Migration 0112 drops and recreates
-- list_organisation_members to widen its return type, which resets the ACL to the
-- PostgreSQL default -- the exact 0018 shape that left create_account executable
-- by public and anon until 0032 repaired it. 0112 restates the revoke/grant in the
-- same statement block and asserts the outcome inline; this file is the standing
-- second brace against that shape recurring anywhere else.
--
-- ---------------------------------------------------------------------------
-- WHY THIS TEST IS SHAPED THIS WAY -- effective privilege, not pattern matching
-- ---------------------------------------------------------------------------
-- The obvious version of this guard greps migration text for `revoke execute ...
-- from public, anon`. That version does not work, and migration 0089's header
-- documents exactly why: mechanism 3 is a revoke statement that is syntactically
-- valid, executes without error, and changes nothing observable. Two migrations
-- in this repo (0044:542 and 0070:97) contain revokes that a text scanner scores
-- as correct and that left their functions executable by anon.
--
-- So this test asks the catalog, via has_function_privilege(), what is ACTUALLY
-- true. That is the only representation that cannot lie, and it is why this
-- guard catches all four mechanisms in 0089's header at once -- plus any fifth
-- mechanism nobody has found yet, because it never enumerates mechanisms. It
-- only enumerates outcomes.
--
-- ---------------------------------------------------------------------------
-- WHY PUBLIC AND anon ARE CHECKED SEPARATELY
-- ---------------------------------------------------------------------------
-- They are independent routes and each has failed alone in this repo:
--
--   has_function_privilege('public', ...) is true only if PUBLIC itself holds
--       the grant. This is the route left open by a `revoke ... from anon`.
--   has_function_privilege('anon',   ...) is true if anon holds it directly OR
--       inherits it via PUBLIC. This is the route left open by a
--       `revoke ... from public`, because Supabase's default privileges grant
--       EXECUTE to anon explicitly on every new function in `public`.
--
-- Collapsing them into one check would hide which half is broken, and a fix
-- aimed at the wrong half would still report green.

begin;

do $$
declare
    v_missing_roles text;
    v_offenders     text;
    v_count         integer;
begin
    -- Fail loud if the rig is wrong. A missing anon role would make every
    -- has_function_privilege('anon', ...) call below error out; silently
    -- skipping the check instead would be the exact failure mode this guard
    -- exists to prevent.
    select string_agg(r.expected, ', ')
      into v_missing_roles
      from (values ('anon'), ('authenticated')) as r(expected)
     where not exists (select 1 from pg_roles g where g.rolname = r.expected);

    if v_missing_roles is not null then
        raise exception
            'TEST RIG INVALID: role(s) % do not exist in this database. This guard must run '
            'against a Supabase-shaped stack (supabase db reset), not a bare postgres instance.',
            v_missing_roles;
    end if;

    -- The allowlist. Any function that legitimately needs pre-authentication
    -- reach goes here, as schema / name / identity-args, WITH a comment saying
    -- why. It is currently empty: as of migration 0089 nothing in `public` or
    -- `private` is intended to be callable by an unauthenticated caller. Every
    -- RPC is authenticated-only and gated on auth.uid().
    --
    -- Adding a row here is a deliberate act that widens the pre-auth attack
    -- surface. It should be reviewed as such, and the function behind it must
    -- be safe with auth.uid() NULL by design rather than by accident.
    create temporary table allowed_public_exec (
        schema_name text not null,
        func_name   text not null,
        ident_args  text not null
    ) on commit drop;

    -- A20: org-invite landing page peeks the Organisation name before sign-in.
    -- Token possession is the authorisation; organisation names are plaintext
    -- outside the encryption boundary (ADR-0055). accept stays authenticated-only.
    insert into allowed_public_exec (schema_name, func_name, ident_args) values
        ('public', 'peek_organisation_invitation', 'p_invitation_token text');

    select count(*),
           string_agg(
               format('%s.%s(%s)  [PUBLIC=%s anon=%s secdef=%s]',
                      t.schema_name, t.func_name, t.ident_args,
                      t.public_exec, t.anon_exec, t.secdef),
               E'\n  ' order by t.schema_name, t.func_name)
      into v_count, v_offenders
      from (
          select n.nspname                                            as schema_name,
                 p.proname                                            as func_name,
                 pg_get_function_identity_arguments(p.oid)            as ident_args,
                 has_function_privilege('public', p.oid, 'EXECUTE')   as public_exec,
                 has_function_privilege('anon',   p.oid, 'EXECUTE')   as anon_exec,
                 p.prosecdef                                          as secdef
            from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace
           where n.nspname in ('public', 'private')
             and (has_function_privilege('public', p.oid, 'EXECUTE')
                  or has_function_privilege('anon', p.oid, 'EXECUTE'))
      ) t
     where not exists (
          select 1 from allowed_public_exec a
           where a.schema_name = t.schema_name
             and a.func_name   = t.func_name
             and a.ident_args  = t.ident_args
      );

    if v_count > 0 then
        raise exception
            E'ACL GUARD FAILED: % function(s) in public/private are executable by PUBLIC or anon '
            'and are not on the allowlist:\n  %\n\n'
            'Fix with a REVOKE-ONLY migration -- never a drop-and-recreate, which is what caused '
            'this defect class in the first place (see 0089 header). Write BOTH grantees:\n'
            '  revoke execute on function <schema>.<fn>(<args>) from public, anon;\n'
            'Revoking only one of the two is a half-fix that reads as a whole one.',
            v_count, v_offenders;
    end if;

    raise notice 'PASS 0089: no function in public/private is executable by PUBLIC or anon';
end $$;

rollback;
