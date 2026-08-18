-- 0132_revoke_default_table_grants_in_public.sql
--
-- REVOKE ONLY. No DDL, no data, no function bodies, no behaviour change. Every statement in
-- this file removes a privilege that nothing in this product uses, and the last one stops the
-- same privilege being handed out again tomorrow.
--
-- ===========================================================================
-- WHAT WAS FOUND
-- ===========================================================================
-- 31 of the 51 tables in `public` still carry Supabase's stock bootstrap grants for `anon`
-- and `authenticated`. Verified three independent ways on 2026-08-18 -- the live staging
-- catalogue (project gjwsgizrruxhviuffhqj), the migration files on origin/staging, and a
-- local stack -- all three agreeing exactly.
--
-- The grant is EIGHT privileges per role, not the five a table usually suggests:
--
--   anon=arwdDxtm/postgres    authenticated=arwdDxtm/postgres
--
-- which is INSERT, SELECT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, and -- on PG17 --
-- MAINTAIN. `revoke all` is written below precisely because it covers all eight without
-- anybody having to keep that list current.
--
-- The other 20 tables are clean, and they are clean for a reason: the house line
--
--   revoke all on public.<table> from anon, authenticated;
--
-- appears 21 times across the migrations, covering exactly 20 distinct tables (flow_usage_period
-- is revoked twice, at 0076:39 and again at 0113:125). That set of 20 is, table for table, the
-- set of 20 clean tables in the live catalogue. The match is exact in both directions, which is
-- what rules out a third mechanism cleaning tables somewhere out of sight. Nothing is hidden.
--
-- ===========================================================================
-- WHY "TABLES OLDER THAN THE PATTERN" IS THE WRONG FRAME
-- ===========================================================================
-- The pattern first appears at 0040:37, on click_distribution_epoch. The tempting story is
-- that the 31 are simply the tables that predate it. That story is wrong, and acting on it
-- would leave nearly a third of the problem standing:
--
--   22 of the 31 predate 0040.
--    9 were created AFTER it and simply omitted the line --
--      group_key_vault_wrap (0054), push_token (0062), approval_notification_delivery (0063),
--      stream_notification_delivery (0065), live_activity_push_token (0068),
--      live_activity_push_session (0069), click_purpose (0078), biometric_verification (0080),
--      world (0091).
--
-- A convention that has to be remembered on every new table is a convention that will be
-- forgotten again -- nine times already. This file therefore does not merely catch up; the
-- `alter default privileges` at the end is the part that matters, because it removes the need
-- to remember at all.
--
-- ===========================================================================
-- THIS IS NOT A LIVE BREACH. IT IS ONE POLICY AWAY FROM ONE.
-- ===========================================================================
-- Stated honestly, because overstating it would be as bad as missing it: all 31 tables have
-- RLS ENABLED with ZERO policies, and RLS with no policies denies every ROW to a non-owner.
-- No row is readable through `anon` or `authenticated` today. Nothing is leaking.
--
-- What makes it worth a migration is what happens next. The safety here rests entirely on the
-- absence of policies, not on the absence of privileges -- so the day anyone adds the first
-- narrow policy to any of these 31 tables, expecting it to open exactly one row to exactly one
-- reader, they instead open that row to all eight privileges at once, including UPDATE and
-- DELETE, because the table grant was already sitting there waiting. The policy author would
-- have no reason to suspect it. That is a trap laid for a future colleague, and the cost of
-- disarming it now is this file.
--
-- And the "RLS denies everything" claim is not even fully true at the privilege level. Two of
-- the eight are documented as NOT subject to row security at all:
--
--   TRUNCATE   -- RLS does not apply; the privilege alone empties the table.
--   REFERENCES -- lets a role point a foreign key at these tables, which leaks existence and
--                 can block deletes.
--
-- So the accurate summary is: no row leak today, a standing TRUNCATE capability today, and a
-- loaded footgun for the first person to write a policy.
--
-- ===========================================================================
-- WHY THIS CHANGES NO BEHAVIOUR (the claim the whole file rests on)
-- ===========================================================================
-- Nothing legitimate reaches these tables as `anon` or `authenticated`. Re-established here
-- rather than taken on trust, because if it were wrong this migration would break the product:
--
--   * The iOS client never selects from a table. Its only data-access verb is `.rpc(...)`.
--     (The `.from(` occurrences in the Swift tree are value-type constructors -- ZoomCapabilities,
--     ProvenanceStamp, PillNavDepth -- not PostgREST.)
--   * Every edge function that does touch a table directly builds its client with
--     SUPABASE_SERVICE_ROLE_KEY. `service_role` is NOT named in any statement below and keeps
--     all eight privileges, so passkey-*, send-stream-notifications and the rest are untouched.
--   * The one edge function that builds an ANON-key client bound to the caller's JWT --
--     stream-blob-url -- uses it for `.rpc()` only, at both of its call sites
--     (authorize_stream_upload, and the deliver/reblur RPC). It reads no table.
--
-- That is the architecture working as designed: reads and writes go through enumerated
-- SECURITY DEFINER RPCs, which run as their owner and are unaffected by what the CALLER may
-- do to a table. Revoking a privilege nobody exercises removes a capability, not a feature.
--
-- FUNCTION grants are deliberately NOT touched here. Supabase's sibling default --
-- `grant execute on functions to anon, authenticated` -- is a real and separate defect,
-- anatomised at length in 0089's header. It is a different blast radius (it decides which
-- RPCs are callable) and it belongs to its own change, not to this one.
--
-- ===========================================================================
-- IDEMPOTENT
-- ===========================================================================
-- `revoke` is naturally idempotent: revoking a privilege that is not held is a no-op, not an
-- error, so every statement below is safe to re-run and safe to replay from zero. The same is
-- true of `alter default privileges ... revoke`. No statement here is guarded, because none
-- needs to be.

-- ===========================================================================
-- 1. THE 31 TABLES THAT STILL CARRY THE GRANT
-- ===========================================================================
-- Enumerated explicitly rather than looped over the catalogue. A loop would be shorter and
-- would also be unreviewable: a reader could not tell which tables it hit, a future reader
-- could not tell which tables it HAD hit, and the diff would not show up in a blame. This list
-- is the record of what was found on 2026-08-18. The 20 tables already revoked by their own
-- migrations are deliberately absent -- they are clean, and re-revoking them here would blur
-- which file owns which table.

revoke all on public.account                        from anon, authenticated;
revoke all on public.approval_notification_delivery from anon, authenticated;
revoke all on public.audit_log                      from anon, authenticated;
revoke all on public.biometric_verification         from anon, authenticated;
revoke all on public.click                          from anon, authenticated;
revoke all on public.click_purpose                  from anon, authenticated;
revoke all on public.content_key_wrap               from anon, authenticated;
revoke all on public.embedding                      from anon, authenticated;
revoke all on public.event_exclusion                from anon, authenticated;
revoke all on public.group_key_vault_wrap           from anon, authenticated;
revoke all on public.group_key_version              from anon, authenticated;
revoke all on public.group_key_wrap                 from anon, authenticated;
revoke all on public.guardian_proposal              from anon, authenticated;
revoke all on public.guardianship                   from anon, authenticated;
revoke all on public.guardianship_request           from anon, authenticated;
revoke all on public.invite                         from anon, authenticated;
revoke all on public.licence                        from anon, authenticated;
revoke all on public.live_activity_push_session     from anon, authenticated;
revoke all on public.live_activity_push_token       from anon, authenticated;
revoke all on public.membership                     from anon, authenticated;
revoke all on public.optin                          from anon, authenticated;
revoke all on public.person                         from anon, authenticated;
revoke all on public.premises                       from anon, authenticated;
revoke all on public.push_token                     from anon, authenticated;
revoke all on public.stream_notification_delivery   from anon, authenticated;
revoke all on public.subscription                   from anon, authenticated;
revoke all on public.webauthn_account_state         from anon, authenticated;
revoke all on public.webauthn_challenge             from anon, authenticated;
revoke all on public.webauthn_credential            from anon, authenticated;
revoke all on public.webauthn_recovery              from anon, authenticated;
revoke all on public.world                          from anon, authenticated;

-- ===========================================================================
-- 2. THE LINE THAT STOPS IT RECURRING
-- ===========================================================================
-- Section 1 on its own fixes 31 tables and leaves the defect CLASS completely alive. The
-- reason those 31 carry the grant is not that somebody granted it; it is that Supabase's
-- bootstrap leaves a default-privileges rule standing, confirmed live in pg_default_acl on
-- staging:
--
--   postgres / public / r  ->  anon=arwdDxtm/postgres, authenticated=arwdDxtm/postgres
--
-- Every table created in `public` by `postgres` from that point on is BORN with all eight
-- privileges for both client roles. That is the mechanism, and it is why nine tables created
-- after the house pattern existed still ended up on the list: the grant does not have to be
-- written to appear, it only has to not be revoked. Losing a grant fails closed and somebody
-- notices in minutes; losing a revoke fails open and nothing ever says so (0089's header makes
-- the same point about functions).
--
-- This statement removes the rule. Existing tables are unaffected by it -- default privileges
-- apply only at CREATE time, which is exactly why section 1 has to enumerate the 31 by hand --
-- but no NEW table will inherit the grant, and the house `revoke all on public.<table>` line
-- becomes belt-and-braces rather than the only thing standing between a new table and the
-- client roles.
--
-- ON THE ROLE THIS RUNS AS: `alter default privileges for role postgres` requires the applying
-- role to BE postgres or to be a member of it. On staging every one of the 51 public tables is
-- owned by postgres, and every one of these anon/authenticated grants has postgres as its
-- GRANTOR -- and the 21 house revoke lines above demonstrably took effect (their 20 tables are
-- clean in the live catalogue). PostgreSQL only lets a role revoke privileges granted by itself
-- or by a role it belongs to, so those successful revokes are themselves the proof that the
-- applying role satisfies this statement's requirement. The only members of postgres on staging
-- are postgres itself and cli_login_postgres; both qualify. This line will not silently no-op.

alter default privileges for role postgres in schema public
    revoke all on tables from anon, authenticated;

-- Deliberately NOT attempted: the sibling entry `supabase_admin / public / r`, which grants the
-- same eight privileges to the same two roles for tables created by supabase_admin. `postgres`
-- is not a member of supabase_admin on hosted Supabase (verified: pg_has_role returns false),
-- so that statement would fail outright rather than no-op. It is also not load-bearing here --
-- our migrations run as postgres, so nothing this product creates inherits from that entry.
-- Recorded so the next reader knows it was seen and left alone on purpose, not missed.

-- ===========================================================================
-- 3. TELL POSTGREST
-- ===========================================================================
-- Supabase's pgrst_ddl_watch event trigger reloads PostgREST's schema cache on ddl_command_end,
-- but only for an explicit allow-list of command tags -- CREATE/ALTER TABLE, VIEW, FUNCTION,
-- TYPE, COMMENT and friends. GRANT, REVOKE and ALTER DEFAULT PRIVILEGES are NOT in that list
-- (read out of pg_proc on staging, not assumed). So a revoke-only migration fires the trigger
-- and is ignored by it.
--
-- The revoke itself is effective the moment this commits -- PostgREST executes every request
-- under SET ROLE anon/authenticated, so Postgres refuses the query regardless of what any cache
-- believes. The stale part is cosmetic but confusing: the 31 tables would keep appearing in the
-- anon/authenticated OpenAPI listing until something else happened to reload the cache, so a
-- reviewer reading /rest/v1/ would see tables that no longer work.
--
-- NOTIFY closes that gap. It is transactional -- delivered on commit, discarded on rollback --
-- which is the correct semantics inside apply-migrations.sh's per-file `psql -1`.

notify pgrst, 'reload schema';
