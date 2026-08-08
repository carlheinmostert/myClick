-- private.dispatch_account_notices_from_cron
--
-- CANONICAL DEFINITION (ADR-0050). This file is the single source of truth for this function:
-- edit it IN PLACE and git will diff it like any other source file, so a dropped line shows up
-- red in review instead of vanishing inside the database at apply time.
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here. The migration that pairs with this
-- file (0110) schedules the pg_cron job and nothing else.
--
-- ---------------------------------------------------------------------------
-- private.dispatch_account_notices_from_cron()
--   -> the pg_net request id
--
-- Fires the send-account-notices edge function on a pg_cron tick. Mirrors
-- private.dispatch_approval_notifications_from_cron (0092) exactly: read the
-- dispatch secret from Vault, RAISE if it is missing rather than silently not
-- notifying, then net.http_post with the same header name, the same body shape
-- and the same 10-second timeout.
--
-- Two notes on the mirroring:
--
--   * It reuses APP_NOTIFICATION_DISPATCH_SECRET rather than minting a second
--     secret. Both dispatchers are the same trust boundary -- "this call came
--     from our own scheduler" -- and a secret that exists in Vault today is one
--     less thing that can be missing on the day this is turned on.
--
--   * 0092's body is one physical line because it was captured verbatim from a
--     live database that had been created out of band. This function has no such
--     history, so it is written to be read. The STRUCTURE is identical; only the
--     whitespace differs.
--
-- Lives in `private`, which is not PostgREST-exposed, so the cron entry point is
-- off the public API. Revoked from public and anon.
-- ---------------------------------------------------------------------------
create or replace function private.dispatch_account_notices_from_cron()
returns bigint
language plpgsql
security definer
set search_path to ''
as $$
declare
    v_secret     text;
    v_request_id bigint;
begin
    select ds.decrypted_secret
      into v_secret
      from vault.decrypted_secrets ds
     where ds.name = 'APP_NOTIFICATION_DISPATCH_SECRET'
     limit 1;

    -- Fail loud. A missing secret must not degrade into "the drain quietly ran
    -- and delivered nothing" -- parents would simply never be told.
    if v_secret is null or length(btrim(v_secret)) = 0 then
        raise exception 'APP_NOTIFICATION_DISPATCH_SECRET is missing from Vault';
    end if;

    select net.http_post(
             -- Resolved at runtime from the database this is running in, never
             -- baked in: a literal project ref here means production's cron posts
             -- to staging's edge functions, with no error and no notices. See
             -- private.edge_function_url, which raises rather than defaulting.
             url := private.edge_function_url('send-account-notices'),
             body := jsonb_build_object('limit', 50),
             params := '{}'::jsonb,
             headers := jsonb_build_object(
               'Content-Type',      'application/json',
               'x-dispatch-secret', v_secret
             ),
             timeout_milliseconds := 10000
           )
      into v_request_id;

    return v_request_id;
end;
$$;

comment on function private.dispatch_account_notices_from_cron() is
    'ADR-0055 — pg_cron entry point that fires the send-account-notices edge function, draining the owed-notice outbox. Mirrors private.dispatch_approval_notifications_from_cron: reads APP_NOTIFICATION_DISPATCH_SECRET from Vault and RAISES if it is missing rather than silently not notifying.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function private.dispatch_account_notices_from_cron() from public, anon;
