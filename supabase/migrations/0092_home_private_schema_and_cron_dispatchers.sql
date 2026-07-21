-- 0092_home_private_schema_and_cron_dispatchers.sql
--
-- Home the `private` schema and its orphaned cron dispatchers into git.
--
-- ---------------------------------------------------------------------------------------------
-- WHAT IS WRONG AND WHY IT MATTERS
-- ---------------------------------------------------------------------------------------------
-- Three functions live in the `private` schema on staging. Only ONE of them exists in git:
--
--   private.drain_stream_blob_r2_deletions_from_cron()   created by 0075  -- in git
--   private.dispatch_stream_notifications_from_cron()    ORPHAN           -- named only in a
--                                                                           comment in 0075 and
--                                                                           in a revoke in 0089
--   private.dispatch_approval_notifications_from_cron()  ORPHAN           -- absent from git
--                                                                           entirely
--
-- And no migration anywhere issues `create schema private`. The schema itself was created out of
-- band, so git has never described the container these functions live in.
--
-- That is the ADR-0043 class: changes applied straight to the database and never written down.
-- The consequence is not theoretical -- a from-zero replay cannot reproduce this database, so
-- the one test that would catch a whole category of defect cannot be run at all.
--
-- ---------------------------------------------------------------------------------------------
-- PROVENANCE -- THE LIVE DATABASE IS THE ONLY SOURCE
-- ---------------------------------------------------------------------------------------------
-- The two dispatcher bodies below were NOT reconstructed, inferred, or written from the edge
-- functions they call. They were read out of pg_proc.prosrc on STAGING (gjwsgizrruxhviuffhqj)
-- on 2026-07-21 and transcribed byte-for-byte via base64:
--
--   private.dispatch_approval_notifications_from_cron   md5 60a61c49652ba0cb7f1d233d3eab8be3
--   private.dispatch_stream_notifications_from_cron     md5 32754828e1df0f56daf73d09d5f857eb
--
-- Be clear about what that does and does not establish. It records WHAT IS RUNNING. It does not
-- establish that what is running is what anyone intended, because there is no written intent to
-- compare it against. The approval dispatcher in particular is stored as a single squashed line
-- with a trailing space -- the shape of something typed into a SQL console, not authored in a
-- file -- and it is preserved that way here deliberately: reflowing it to look tidy would make
-- this file stop matching the database it claims to describe, which is the exact failure
-- ADR-0050 exists to end. It gets tidied by EDITING ITS CANONICAL FILE, in a diff a reviewer can
-- read, not by being quietly retyped during the act of writing it down.
--
-- ---------------------------------------------------------------------------------------------
-- WHY THE BODIES ARE IN A MIGRATION AT ALL, GIVEN ADR-0050
-- ---------------------------------------------------------------------------------------------
-- ADR-0050 says function changes belong in supabase/schema/functions/, not in migrations. This
-- migration is not a change -- it is the act of homing something that was never written down, so
-- that it enters git at the same tier as the other 141 functions: extracted from migration text,
-- then verified against live. Once this lands, `sql_functions.py extract` writes the canonical
-- files, those become the source of truth, and the bodies here become inert history exactly like
-- every other pre-conversion migration.
--
-- ---------------------------------------------------------------------------------------------
-- WHAT THIS MIGRATION DOES NOT FIX -- READ BEFORE ASSUMING A REPLAY NOW WORKS
-- ---------------------------------------------------------------------------------------------
-- A from-zero `supabase db reset` still fails, EARLIER than this file, and nothing at ordinal
-- 0092 can change that. Measured on postgres:15, not assumed:
--
--   0075:60   `create or replace function private.drain_...`
--             -> ERROR: schema "private" does not exist
--   0089:207  `revoke execute on function private.dispatch_stream_notifications_from_cron()...`
--             -> ERROR: function private.dispatch_stream_notifications_from_cron() does not exist
--
-- Both need their prerequisite to exist BEFORE they run, and this file runs after both. Fixing
-- the replay therefore requires editing 0075 and 0089 in place, which rewrites migrations that
-- have already been reviewed and applied. A letter-suffixed ordinal (0074a) is not an escape
-- hatch: the Supabase CLI derives the version from the leading digits and SILENTLY SKIPS a
-- non-conforming name, which scripts/check-migration-ordinals.py exists to prevent.
--
-- That is a judgement call about rewriting applied history, so it is left for a human and
-- recorded in supabase/schema/README.md rather than taken silently here. (The replay is already
-- blocked before either of those points by the known 0065 ordinal collision, #757.)
--
-- ---------------------------------------------------------------------------------------------
-- IDEMPOTENCE AND ACL SAFETY
-- ---------------------------------------------------------------------------------------------
-- Every statement is additive and a second apply is a clean no-op. Verified on postgres:15:
--   - `create schema if not exists private` -> NOTICE, no change
--   - `revoke all on schema private from public, anon` materialises the implicit default and
--     removes nothing, landing on exactly `postgres=UC/postgres` -- byte-identical to the live
--     staging nspacl. It is a VERIFIED no-op there, read before it was written.
--   - `create or replace function` preserves the existing ACL and OID. There is no DROP in this
--     file, deliberately: a DROP discards the ACL and recreation restores the stock
--     EXECUTE-TO-PUBLIC default, which is the defect class 0089 had to clean up eight instances
--     of.
--   - each revoke names BOTH `public` AND `anon`. Supabase's bootstrap grants EXECUTE to anon
--     explicitly AND PostgreSQL defaults to EXECUTE TO PUBLIC -- two independent routes, so
--     closing one leaves the other open. 0089 documents this at length; this file follows it.
--
-- Live EXECUTE ACL for all three private functions is `postgres=X/postgres` -- no public, no
-- anon, no service_role. The revokes below reproduce that exactly and change nothing on staging.
-- On a FRESH database they are load-bearing rather than decorative: a newly created function
-- starts with the stock EXECUTE-TO-PUBLIC default, and 0089 never revokes the approval
-- dispatcher (it only notes in a comment that the function "already sits" locked down, which was
-- true of staging and is not true of a new database).
-- ---------------------------------------------------------------------------------------------

-- 1. The container. Owned by postgres, no USAGE for anyone else; `private` is deliberately not a
--    PostgREST-exposed schema, which is what keeps these cron entry points off the public API.
create schema if not exists private;

revoke all on schema private from public, anon;

-- 2. private.dispatch_approval_notifications_from_cron()
--    Fires the send-approval-notifications edge function on a pg_cron tick. Reads the dispatch
--    secret from Vault and fails loud if it is missing, rather than silently not notifying.
--    Body preserved verbatim from live, including its single-line shape -- see PROVENANCE above.
create or replace function private.dispatch_approval_notifications_from_cron()
 returns bigint
 language plpgsql
 security definer
 set search_path to ''
as $function$ declare v_secret text; v_request_id bigint; begin select ds.decrypted_secret into v_secret from vault.decrypted_secrets ds where ds.name = 'APP_NOTIFICATION_DISPATCH_SECRET' limit 1; if v_secret is null or length(btrim(v_secret)) = 0 then raise exception 'APP_NOTIFICATION_DISPATCH_SECRET is missing from Vault'; end if; select net.http_post(url := 'https://gjwsgizrruxhviuffhqj.supabase.co/functions/v1/send-approval-notifications', body := jsonb_build_object('limit', 50), params := '{}'::jsonb, headers := jsonb_build_object('Content-Type', 'application/json', 'x-dispatch-secret', v_secret), timeout_milliseconds := 10000) into v_request_id; return v_request_id; end; $function$;

-- 3. private.dispatch_stream_notifications_from_cron()
--    The Stream-side sibling of the above: same Vault secret, same fail-loud contract, pointed at
--    the send-stream-notifications edge function. 0075 already names this function as the pattern
--    its R2 drain was modelled on, and 0089 already revokes on it -- both referenced a function
--    that git never defined until now.
create or replace function private.dispatch_stream_notifications_from_cron()
 returns bigint
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_secret text;
  v_request_id bigint;
begin
  select ds.decrypted_secret into v_secret
    from vault.decrypted_secrets ds
   where ds.name = 'APP_NOTIFICATION_DISPATCH_SECRET'
   limit 1;

  if v_secret is null or length(btrim(v_secret)) = 0 then
    raise exception 'APP_NOTIFICATION_DISPATCH_SECRET is missing from Vault';
  end if;

  select net.http_post(
    url := 'https://gjwsgizrruxhviuffhqj.supabase.co/functions/v1/send-stream-notifications',
    body := jsonb_build_object('limit', 50),
    params := '{}'::jsonb,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-dispatch-secret', v_secret
    ),
    timeout_milliseconds := 10000
  ) into v_request_id;

  return v_request_id;
end;
$function$;

-- 4. EXECUTE posture for the two functions this file creates. Never widen these.
--
--    Scoped deliberately to the two dispatchers above and NOT extended to the third private
--    function, private.drain_stream_blob_r2_deletions_from_cron(). Re-asserting that one looks
--    like harmless belt-and-braces and is not: this file would then depend on 0075 having
--    already run, and 0075 is documented as HELD FROM STAGING UNTIL CUTOVER. Applying 0092 to a
--    database that has not taken 0075 yet would fail on a line that was never load-bearing --
--    measured, not assumed: `ERROR: function private.drain_stream_blob_r2_deletions_from_cron()
--    does not exist`. 0089 already owns that revoke, and any database where the function exists
--    has necessarily passed 0089. A revoke belongs with the statement that creates the function,
--    not with whatever migration happens to be discussing the schema.
revoke execute on function private.dispatch_approval_notifications_from_cron() from public, anon;
revoke execute on function private.dispatch_stream_notifications_from_cron() from public, anon;
