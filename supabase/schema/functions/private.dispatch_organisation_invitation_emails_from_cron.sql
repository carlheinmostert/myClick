-- private.dispatch_organisation_invitation_emails_from_cron
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- private.dispatch_organisation_invitation_emails_from_cron()
--   -> the pg_net request id
--
-- A20. Fires the send-organisation-invitations edge function on a pg_cron tick.
-- Mirrors private.dispatch_account_notices_from_cron: same Vault secret, same
-- header, same fail-loud missing-secret posture, same runtime URL resolve.
-- ---------------------------------------------------------------------------
create or replace function private.dispatch_organisation_invitation_emails_from_cron()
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

    if v_secret is null or length(btrim(v_secret)) = 0 then
        raise exception 'APP_NOTIFICATION_DISPATCH_SECRET is missing from Vault';
    end if;

    select net.http_post(
             url := private.edge_function_url('send-organisation-invitations'),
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

comment on function private.dispatch_organisation_invitation_emails_from_cron() is
    'A20 — pg_cron entry point that fires send-organisation-invitations, draining invitation emails hung on organisation_invitation. Reuses APP_NOTIFICATION_DISPATCH_SECRET and raises if it is missing.';

revoke execute on function private.dispatch_organisation_invitation_emails_from_cron() from public, anon;
