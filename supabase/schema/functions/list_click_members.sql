-- public.list_click_members
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0027_member_display_names.sql, 0052_streaming_click_settings.sql, 0058_capture_request_and_approve.sql, 0065_stream_notification_delivery.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0065_stream_notification_delivery.sql.

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id                   uuid,
    is_admin                     boolean,
    can_capture                  boolean,
    member_name_ciphertext       text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version          integer,
    receive_scope                public.receive_scope,
    capture_request_state        text,     -- none | requested | approved | declined (ADR-0025)
    stream_notifications_enabled boolean   -- (0065) per-member APNs poke preference
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope,
           m.capture_request_state,
           m.stream_notifications_enabled
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture, receive_scope, capture_request_state, stream_notifications_enabled) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. capture_request_state (none|requested|approved|declined) exposes the photographer request-and-approve status. stream_notifications_enabled (0065) is the member''s own APNs poke preference for Stream publishes. is_member-gated inside the query: a non-member gets an empty result.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- 0089_revoke_public_anon_execute.sql
--
-- ACL HYGIENE -- revoke EXECUTE from PUBLIC and anon on eight SECURITY DEFINER
-- functions whose grants drifted open. Tracked as issue #891.
--
-- Migration 0089 was REVOKE-ONLY: it created, dropped, replaced or altered no
-- function -- no body, no signature, no SECURITY DEFINER flag, no search_path.
-- In THIS canonical file only the EXECUTE ACL for public.list_click_members
-- (defined above) is restated from it. See "Why revoke-only" below -- that
-- constraint was the point of the migration, not an incidental property of it.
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
-- The two statements below restate the house ACL for public.list_click_members
-- from 0032: revoke from both grantees, then grant to authenticated.
-- `authenticated` already holds an explicit EXECUTE (verified on staging), and
-- the function is called from application code -- the grants are restated so the
-- intended end state is readable in one place, not to widen anything.

-- Mechanism 1. Observed: `=X/postgres | anon=X/postgres` both present.
revoke execute on function public.list_click_members(uuid) from public, anon;
grant  execute on function public.list_click_members(uuid) to authenticated;
