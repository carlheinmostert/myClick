-- private.dispatch_stream_notifications_from_cron
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0089_revoke_public_anon_execute.sql, 0092_home_private_schema_and_cron_dispatchers.sql.
-- True-latest definition taken from 0092_home_private_schema_and_cron_dispatchers.sql.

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
    -- Resolved at runtime from the database this is running in, never baked in.
    -- See private.edge_function_url: it raises rather than defaulting.
    url := private.edge_function_url('send-stream-notifications'),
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

-- EXECUTE posture, replayed in migration order. Never widen these.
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
revoke execute on function private.dispatch_stream_notifications_from_cron() from public, anon;
