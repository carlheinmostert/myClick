-- 0089_revoke_public_anon_execute.sql
--
-- ACL HYGIENE -- revoke EXECUTE from PUBLIC and anon on eight SECURITY DEFINER
-- functions whose grants drifted open. Tracked as issue #891.
--
-- This migration is REVOKE-ONLY. It does not create, drop, replace or alter a
-- single function. No body, no signature, no SECURITY DEFINER flag, no
-- search_path is touched. See "Why revoke-only" below -- that constraint is the
-- point of the migration, not an incidental property of it.
--
-- ---------------------------------------------------------------------------
-- SEVERITY, STATED ACCURATELY
-- ---------------------------------------------------------------------------
-- This is EXPOSURE and a defence-in-depth failure. It is NOT a live breach.
--
-- Every function listed here carries its own internal auth.uid()-derived gate
-- (public.is_member / public.is_admin, or a `where account_id = auth.uid()`
-- scope). For an unauthenticated PostgREST caller auth.uid() is NULL, the
-- equality never holds, and the caller gets an empty set or a zero count rather
-- than data.
--
-- It is still worth a migration, because that internal gate is the ONLY thing
-- standing between anon and per-member ciphertext, the admin/capture ACL and the
-- roster -- and there is nothing behind it. list_click_members alone returns
-- member_name_ciphertext, is_admin, can_capture, receive_scope and
-- capture_request_state. One future edit that weakens or drops a gate becomes
-- instantly internet-reachable pre-auth, with no second line of defence. The
-- house ACL (documented in 0032) exists so that the gate is never load-bearing
-- on its own.
--
-- Do not inflate this into an active membership-table breach. Do not deflate it
-- into cosmetics either.
--
-- ---------------------------------------------------------------------------
-- HOW THE LIST WAS BUILT -- empirically, not by reading SQL
-- ---------------------------------------------------------------------------
-- The function list below came from has_function_privilege() run against every
-- function in the `public` and `private` schemas on staging
-- (project ref gjwsgizrruxhviuffhqj), NOT from reading migration text and NOT
-- from the list in #891.
--
-- That distinction is load-bearing. Reading the SQL cannot tell you the answer:
-- MECHANISM 3 below is a revoke statement that runs, succeeds, and changes
-- nothing. Effective privilege is the only source of truth.
--
-- The enumeration corrects #891 in two places:
--   * #891 lists get_my_clicks_hub_revision under "grant without a paired
--     revoke". Wrong -- 0070:97 DOES revoke from public, correctly. It is
--     exposed for a different reason (mechanism 3, anon side).
--   * #891 lists click_purpose_immutable as a trigger function and therefore
--     arguably noise. Confirmed: prorettype IS trigger. It is included here
--     anyway, for the reason given at its statement below.
-- It also adds two functions #891 does not mention (the private cron pair).
--
-- ---------------------------------------------------------------------------
-- MECHANISM 0 -- THE ROOT CAUSE: TWO INDEPENDENT ANON PATHS, NOT ONE
-- ---------------------------------------------------------------------------
-- Supabase's stock bootstrap leaves this in force (confirmed live in
-- pg_default_acl on staging):
--
--   alter default privileges for role postgres in schema public
--     grant execute on functions to anon, authenticated, service_role;
--
-- So every function created in `public` by `postgres` is born with TWO separate
-- routes by which anon can execute it:
--
--   (a) PostgreSQL's own default of EXECUTE TO PUBLIC   -- ACL entry `=X/postgres`
--   (b) an explicit grant to anon from the rule above   -- ACL entry `anon=X/postgres`
--
-- Severing one leaves the other standing. This is the whole reason the house
-- pattern is `from public, anon` -- both grantees, always, in the same
-- statement. A revoke naming only one of them is a half-fix that reads as a
-- whole one.
--
-- ---------------------------------------------------------------------------
-- MECHANISM 1 -- DROP-AND-RECREATE DISCARDS THE REVOKE
-- ---------------------------------------------------------------------------
-- DROP FUNCTION discards the ACL. CREATE FUNCTION then re-applies both defaults
-- from mechanism 0, restoring PUBLIC and anon together.
--
-- The asymmetry that makes this class survive: losing a GRANT fails CLOSED --
-- the app breaks, someone notices in minutes. Losing a REVOKE fails OPEN --
-- nothing breaks, nothing alerts, and it survives indefinitely.
--
--   list_click_members(uuid)   revoked at 0058:374, dropped+recreated at 0065:120,
--                              never re-revoked. (0065's revoke block at L540-550
--                              covers four neighbouring functions and omits this one.)
--   list_pending_members(uuid) revoked at 0027:416, dropped+recreated at 0067:30,
--                              never re-revoked.
--
-- ---------------------------------------------------------------------------
-- MECHANISM 2 -- GRANT WITHOUT A PAIRED REVOKE
-- ---------------------------------------------------------------------------
-- `grant execute ... to authenticated` is purely additive. It does not displace
-- either default path from mechanism 0. Writing the grant without the matching
-- revoke leaves the function open while looking deliberate.
--
--   my_actionable_counts()     created at 0067:60, never revoked from anything.
--
-- ---------------------------------------------------------------------------
-- MECHANISM 3 -- REVOKE AIMED AT THE WRONG GRANTEE (the subtle one)
-- ---------------------------------------------------------------------------
-- This is the mechanism that makes reading the SQL useless, and it cuts BOTH
-- ways. In each case below the statement is syntactically valid, executes
-- without error, and changes nothing that matters. It looks correct in review.
--
--   list_my_published_stream(uuid) -- 0044:542 does `revoke all ... from anon`.
--       That removes the explicit anon entry (a) but CANNOT remove what anon
--       inherits via PUBLIC (b). Observed ACL on staging still carries
--       `=X/postgres` and anon still resolves to EXECUTE.
--
--   get_my_clicks_hub_revision()   -- 0070:97 does `revoke all ... from public`.
--       The exact mirror image. That removes PUBLIC (b) but leaves the explicit
--       `anon=X/postgres` grant (a) untouched. Observed ACL on staging carries
--       no PUBLIC entry and anon STILL resolves to EXECUTE.
--
-- THE CONSEQUENCE FOR ANYONE EDITING THESE GRANTS LATER:
--   revoking from PUBLIC alone is NOT sufficient -- it leaves get_my_clicks_hub_revision
--       exactly as exposed as it is today;
--   revoking from anon alone is NOT sufficient -- it leaves list_my_published_stream
--       exactly as exposed as it is today.
-- Naming both grantees is not belt-and-braces here. On this list each grantee is
-- individually load-bearing for at least one function. Always write both.
--
-- ---------------------------------------------------------------------------
-- WHY REVOKE-ONLY
-- ---------------------------------------------------------------------------
-- Mechanism 1 is the thing this migration repairs. Rebuilding a function from a
-- stale base to "fix" its ACL would reproduce that exact defect, and per the
-- standing repo rule would also silently revert any later security fix folded
-- into the current definition. So: no DROP, no CREATE, no CREATE OR REPLACE
-- anywhere in this file. Grants are the only thing being changed.
--
-- IDEMPOTENCY AND FAILURE POSTURE
-- REVOKE of a privilege that is not held is a no-op in PostgreSQL, and the GRANT
-- restatements below are already-true. The whole file is safe to re-run.
-- There are deliberately NO to_regprocedure() existence guards: migrations apply
-- in ordinal order, so every function named here exists by the time 0089 runs.
-- If one does not, this migration SHOULD fail loudly rather than skip a revoke
-- and report success -- a silently skipped revoke is precisely how the four
-- mechanisms above went unnoticed.

-- ---------------------------------------------------------------------------
-- public schema -- reachable by anon over PostgREST (anon holds USAGE on public)
-- ---------------------------------------------------------------------------
-- The five statements below restate the full house ACL from 0032: revoke from
-- both grantees, then grant to authenticated. `authenticated` already holds an
-- explicit EXECUTE on all five (verified on staging), and all five are called
-- from application code -- the grants are restated so the intended end state is
-- readable in one place, not to widen anything.

-- Mechanism 1. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.list_click_members(uuid) from public, anon;
grant  execute on function public.list_click_members(uuid) to authenticated;

-- Mechanism 1. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.list_pending_members(uuid) from public, anon;
grant  execute on function public.list_pending_members(uuid) to authenticated;

-- Mechanism 2. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.my_actionable_counts() from public, anon;
grant  execute on function public.my_actionable_counts() to authenticated;

-- Mechanism 3, PUBLIC side. Observed: no anon entry (0044:542 removed it),
-- `=X/postgres` still present. The `from public` below is the operative half.
revoke execute on function public.list_my_published_stream(uuid) from public, anon;
grant  execute on function public.list_my_published_stream(uuid) to authenticated;

-- Mechanism 3, anon side. Observed: no PUBLIC entry (0070:97 removed it),
-- `anon=X/postgres` still present. The `from anon` below is the operative half.
revoke execute on function public.get_my_clicks_hub_revision() from public, anon;
grant  execute on function public.get_my_clicks_hub_revision() to authenticated;

-- click_purpose_immutable() is a TRIGGER function (prorettype = trigger).
-- PostgREST does not expose trigger functions, and a direct call raises
-- "trigger functions can only be called as triggers" before the body runs, so
-- this grant is not a live vector. It is revoked anyway for two reasons: it
-- keeps the schema clean against the blanket assertion in
-- 0089_no_public_anon_execute.test.sql, and it costs nothing.
--
-- Verified on a throwaway PostgreSQL 15 instance that this does NOT break the
-- trigger: PostgreSQL checks EXECUTE on a trigger function at CREATE TRIGGER
-- time, not at fire time, so an unprivileged role's INSERT still fires the
-- trigger after EXECUTE is revoked from PUBLIC. No grant to authenticated --
-- nothing should ever call this directly.
revoke execute on function public.click_purpose_immutable() from public, anon;

-- ---------------------------------------------------------------------------
-- private schema -- NOT reachable by anon; lower severity, listed for completeness
-- ---------------------------------------------------------------------------
-- These two are not in #891. They were found by the same enumeration.
--
-- They are SECURITY DEFINER with proacl IS NULL -- never revoked at all, so
-- PostgreSQL's EXECUTE TO PUBLIC default is fully in force. (No `anon=X` entry:
-- the mechanism-0 default-privileges rule covers schema `public`, not `private`.)
--
-- They are NOT anon-reachable, and this is the real gate: anon, authenticated
-- and PUBLIC all lack USAGE on schema `private` (verified on staging), so the
-- function-level grant is unreachable regardless. This is hygiene, not exposure.
--
-- Their sibling private.dispatch_approval_notifications_from_cron() already sits
-- at `postgres=X/postgres`, which is the intended end state; these two drifted
-- from that pattern. Both are invoked only by pg_cron jobs running as `postgres`
-- (cron.job rows 3 and 4, username=postgres), which is also their owner, so the
-- owner's EXECUTE survives the revoke and the jobs are unaffected. Neither is
-- referenced anywhere in application code. No grant to authenticated.
revoke execute on function private.dispatch_stream_notifications_from_cron() from public, anon;
revoke execute on function private.drain_stream_blob_r2_deletions_from_cron() from public, anon;
