-- private.dispatch_approval_notifications_from_cron
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0092_home_private_schema_and_cron_dispatchers.sql.
-- True-latest definition taken from 0092_home_private_schema_and_cron_dispatchers.sql.

-- 2. private.dispatch_approval_notifications_from_cron()
--    Fires the send-approval-notifications edge function on a pg_cron tick. Reads the dispatch
--    secret from Vault and fails loud if it is missing, rather than silently not notifying.
--    Body preserved verbatim from live, including its single-line shape -- see PROVENANCE above.
--    ONE deliberate departure from verbatim: the `url` argument was a literal
--    'https://<staging-ref>.supabase.co/functions/v1/send-approval-notifications'. Applied to
--    production that made production's cron post to STAGING's edge function, silently and with
--    healthy 2xx responses. It now resolves at runtime through private.edge_function_url, which
--    raises when the project's base URL is not in Vault rather than defaulting to a project. The
--    single-line shape is otherwise untouched so the diff shows exactly the one thing that moved.
create or replace function private.dispatch_approval_notifications_from_cron()
 returns bigint
 language plpgsql
 security definer
 set search_path to ''
as $function$ declare v_secret text; v_request_id bigint; begin select ds.decrypted_secret into v_secret from vault.decrypted_secrets ds where ds.name = 'APP_NOTIFICATION_DISPATCH_SECRET' limit 1; if v_secret is null or length(btrim(v_secret)) = 0 then raise exception 'APP_NOTIFICATION_DISPATCH_SECRET is missing from Vault'; end if; select net.http_post(url := private.edge_function_url('send-approval-notifications'), body := jsonb_build_object('limit', 50), params := '{}'::jsonb, headers := jsonb_build_object('Content-Type', 'application/json', 'x-dispatch-secret', v_secret), timeout_milliseconds := 10000) into v_request_id; return v_request_id; end; $function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
-- 4. EXECUTE posture for the one function this file creates. Never widen these.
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
