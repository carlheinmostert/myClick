-- 0058_push_tokens_and_stream_poke.sql
--
-- Live Notifications Flavor A — push-token registry + stream-blob publish poke (ADR-0030,
-- PROTOCOL.md §12).
--
-- WHY this exists. A published stream blob must wake every recipient's device with a CONTENT-FREE
-- poke so the Notification Service Extension can assemble an on-device-decrypted obscured thumbnail
-- (the server never sees a name or a pixel). That needs two things this migration adds:
--   1. push_token — a per-device APNs token registry, written by the device via `upsert_push_token`,
--      read by the `stream-poke` edge function (service role) to know where to send.
--   2. A trigger on `public.stream_blob` that, on every INSERT (a publish), fire-and-forgets an
--      HTTP POST to the `stream-poke` edge function with `{ blob_id }`. The edge function resolves the
--      recipients + mints the signed URL + builds + sends the APNs payloads.
--
-- POSTURE (identical to 0054 / 0009 / 0029). SECURITY DEFINER, empty search_path, every identifier
-- schema-qualified, EXECUTE to authenticated only (revoke public + anon) for the device-callable RPC;
-- `scrub_push_token` is service_role-only (the edge function calls it on an APNs 410). The server
-- stores only the opaque APNs token + platform/env — no names, no biometrics, no image data.
--
-- ADDITIVE + IDEMPOTENT ONLY. `create ... if not exists`, `create or replace function`,
-- `drop trigger if exists` then create. NOT applied to the live DB by this PR — see the PR body.

-- pg_net — the outbound HTTP extension the trigger uses for its fire-and-forget POST. Additive.
create extension if not exists pg_net;

-- ---------------------------------------------------------------------------
-- push_token — one APNs device token per (account, token).
--   Written ONLY via upsert_push_token (auth.uid() as account); deleted via
--   scrub_push_token (service role, on an APNs 410). Deny-all RLS — reached
--   only through the SECURITY DEFINER RPCs below.
-- ---------------------------------------------------------------------------
create table if not exists public.push_token (
    account_id    uuid        not null references public.account (id) on delete cascade,
    device_token  text        not null,
    platform      text        not null default 'ios',
    env           text        not null default 'sandbox',
    created_at    timestamptz not null default now(),
    last_seen_at  timestamptz not null default now(),
    primary key (account_id, device_token)
);

create index if not exists push_token_account_idx on public.push_token (account_id);

comment on table public.push_token is
    'Live Notifications Flavor A (ADR-0030) — a device''s APNs token, registered by upsert_push_token and read by the stream-poke edge function; opaque token only, no PII.';

-- Deny-all RLS — no policies, no client grants. Reached only via the RPCs below.
alter table public.push_token enable row level security;

-- ---------------------------------------------------------------------------
-- upsert_push_token(p_device_token, p_platform, p_env)  [device-callable]
--   Registers (or refreshes) the caller's OWN APNs token. account_id = auth.uid();
--   idempotent upsert on (account, token) — re-registering the same token just
--   bumps last_seen_at + platform/env. Null-arg fail-loud.
-- ---------------------------------------------------------------------------
create or replace function public.upsert_push_token(
    p_device_token text,
    p_platform     text default 'ios',
    p_env          text default 'sandbox'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'upsert_push_token: no authenticated principal';
    end if;
    if p_device_token is null or length(p_device_token) = 0 then
        raise exception 'upsert_push_token: device_token must not be null/empty';
    end if;
    if p_platform is null then
        raise exception 'upsert_push_token: platform must not be null';
    end if;
    if p_env is null then
        raise exception 'upsert_push_token: env must not be null';
    end if;

    insert into public.push_token (account_id, device_token, platform, env, last_seen_at)
    values (v_account_id, p_device_token, p_platform, p_env, now())
    on conflict (account_id, device_token) do update
        set platform     = excluded.platform,
            env          = excluded.env,
            last_seen_at = now();
end;
$$;

comment on function public.upsert_push_token(text, text, text) is
    'Live Notifications Flavor A (ADR-0030) — registers/refreshes the caller''s own APNs token (auth.uid()); idempotent upsert on (account, token).';

-- ---------------------------------------------------------------------------
-- scrub_push_token(p_device_token)  [service-role only]
--   Deletes a dead token (called by the stream-poke edge function on an APNs
--   410/Unregistered/BadDeviceToken via the service role). Token-scoped: deletes
--   every (account, token) row for this exact token, since the device is gone.
--   Null-arg fail-loud.
-- ---------------------------------------------------------------------------
create or replace function public.scrub_push_token(p_device_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_device_token is null or length(p_device_token) = 0 then
        raise exception 'scrub_push_token: device_token must not be null/empty';
    end if;
    delete from public.push_token where device_token = p_device_token;
end;
$$;

comment on function public.scrub_push_token(text) is
    'Live Notifications Flavor A (ADR-0030) — deletes a dead APNs token; called by the stream-poke edge function on an APNs 410. Service-role only.';

-- ---------------------------------------------------------------------------
-- _notify_stream_blob_published()  [trigger fn]
--   AFTER INSERT on public.stream_blob: fire-and-forget an HTTP POST to the
--   stream-poke edge function with { blob_id: NEW.id }. All recipient resolution,
--   signed-URL minting, payload construction, and APNs delivery live in the edge
--   function — this trigger is deliberately trivial. net.http_post is async
--   (pg_net queues the request), so a slow/failed POST never blocks the publish.
--
--   SECRET PLACEHOLDERS (not provisioned by this PR — see the PR body):
--     * The function URL is the project's `<project-ref>.functions.supabase.co/stream-poke`.
--     * The Authorization bearer is the SERVICE-ROLE key the edge function expects.
--   Both are read here from a Postgres custom GUC (`app.settings.*`) so the real
--   values are set out-of-band as DB settings, NEVER hard-coded in this migration.
--   Until they are set, the call has a clearly-marked placeholder and does not
--   deliver — the publish still succeeds (fire-and-forget).
-- ---------------------------------------------------------------------------
create or replace function public._notify_stream_blob_published()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    -- SECRET PLACEHOLDER: set these as DB settings out-of-band before this can deliver, e.g.
    --   alter database postgres set app.settings.stream_poke_url   = 'https://<ref>.functions.supabase.co/stream-poke';
    --   alter database postgres set app.settings.service_role_key  = '<SUPABASE_SERVICE_ROLE_KEY>';
    -- They are intentionally NOT committed here (no secrets in git).
    v_url   text := current_setting('app.settings.stream_poke_url', true);
    v_key   text := current_setting('app.settings.service_role_key', true);
begin
    -- No URL configured yet → no-op (the publish still succeeds). Never fail the INSERT over a poke.
    if v_url is null or length(v_url) = 0 then
        return NEW;
    end if;

    perform net.http_post(
        url     := v_url,
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Authorization', 'Bearer ' || coalesce(v_key, '')
        ),
        body    := jsonb_build_object('blob_id', NEW.id)
    );
    return NEW;
end;
$$;

comment on function public._notify_stream_blob_published() is
    'Live Notifications Flavor A (ADR-0030) — AFTER INSERT on stream_blob, fire-and-forgets a poke POST to the stream-poke edge function with { blob_id }. Trivial by design; all logic is in the edge function.';

drop trigger if exists stream_blob_published_poke on public.stream_blob;
create trigger stream_blob_published_poke
    after insert on public.stream_blob
    for each row execute function public._notify_stream_blob_published();

-- ===========================================================================
-- EXECUTE grants. The device RPC → authenticated only (revoke public + anon).
-- scrub_push_token → service_role only (the edge function). The trigger fn is
-- SECURITY DEFINER and fired by the engine; it needs no client grant.
-- ===========================================================================
revoke execute on function public.upsert_push_token(text, text, text) from public, anon;
revoke execute on function public.scrub_push_token(text)              from public, anon, authenticated;

grant execute on function public.upsert_push_token(text, text, text)  to authenticated;
grant execute on function public.scrub_push_token(text)               to service_role;
