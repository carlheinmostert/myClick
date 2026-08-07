-- private.edge_function_url
--
-- CANONICAL DEFINITION (ADR-0050). This file is the single source of truth for this function:
-- edit it IN PLACE and git will diff it like any other source file, so a dropped line shows up
-- red in review instead of vanishing inside the database at apply time.
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- ---------------------------------------------------------------------------
-- private.edge_function_url(function_name) -> the absolute URL to POST to
--
-- THE ONE PLACE A CRON DISPATCHER LEARNS WHICH PROJECT IT IS RUNNING IN.
--
-- All four cron dispatchers used to carry a literal
-- 'https://<staging-project-ref>.supabase.co/functions/v1/...' in their bodies.
-- Canonical function files are applied verbatim to whichever database they are
-- pointed at (ADR-0050), so applying them to PRODUCTION gave production's pg_cron
-- four jobs that posted to STAGING's edge functions. Nothing errors in that state.
-- The outboxes drain against the wrong project, `net._http_response` records
-- perfectly healthy 2xx replies, and the only symptom is notices that silently
-- never arrive — the exact class of failure the fail-loud Vault read two lines
-- below the URL was written to prevent, walked in through the next argument.
--
-- SO THE PROJECT IS DATA, NOT SCHEMA. Vault is the mechanism for three reasons,
-- and the first is decisive:
--
--   1. IT CANNOT TRAVEL WITH A SCHEMA APPLY. `vault.decrypted_secrets` is per
--      database. There is no edit to a file in this repo — not a default, not a
--      constant, not a fallback — that can put staging's project ref into
--      production's dispatchers, because the value is not in the repo at all.
--      Anything held in SQL text is one careless apply away from the same bug.
--
--   2. THE PLUMBING AND THE IDIOM ARE ALREADY HERE. Every one of these four
--      functions already reads `vault.decrypted_secrets` for its dispatch secret
--      and already RAISES when that secret is missing. This is the same read, the
--      same table, the same fail-loud shape, two lines further up.
--
--   3. A SETTINGS LOOKUP WAS THE OTHER CANDIDATE AND IS WORSE HERE. There is no
--      Supabase-provided GUC carrying the project URL — checked on staging:
--      `pg_settings` has nothing matching supabase/app/project/functions — so it
--      would mean an out-of-band `alter database ... set`, which is invisible to
--      this repo, invisible to `supabase db reset`, and lost on any restore into a
--      fresh instance. Vault at least shows up as a named row an operator can list.
--
-- IT FAILS LOUD, WHICH IS THE ENTIRE POINT. A missing secret raises; it does NOT
-- fall back to a default project. A silent fallback here would reintroduce exactly
-- the bug being fixed, only harder to find, because the fallback would look
-- deliberate. The shape check is part of that: a value that is not an https origin
-- (a bare project ref pasted into the secret, say) raises by name rather than
-- producing a URL that pg_net will cheerfully post into the void.
--
-- The secret holds the PROJECT ORIGIN ONLY — 'https://<ref>.supabase.co'. The
-- '/functions/v1' path segment is a Supabase constant, not a per-project fact, so
-- it stays here in reviewable code where a typo shows up in a diff. A trailing
-- slash on the stored value is tolerated because an operator pasting from the
-- dashboard will eventually leave one there, and refusing on it would be
-- fail-loud theatre over something with exactly one correct interpretation.
--
-- Lives in `private`, which is not PostgREST-exposed and which no client role holds
-- USAGE on, so this is off the public API by construction. Revoked anyway.
-- ---------------------------------------------------------------------------
create or replace function private.edge_function_url(p_function_name text)
returns text
language plpgsql
security definer
set search_path to ''
as $$
declare
    v_base text;
begin
    if p_function_name is null or length(btrim(p_function_name)) = 0 then
        raise exception 'edge_function_url: no edge function name given';
    end if;

    select ds.decrypted_secret
      into v_base
      from vault.decrypted_secrets ds
     where ds.name = 'APP_FUNCTIONS_BASE_URL'
     limit 1;

    -- Fail loud. Never a default project: posting the wrong project's notices is
    -- the failure this function exists to remove, and a fallback would restore it
    -- wearing a comment that says it was on purpose.
    if v_base is null or length(btrim(v_base)) = 0 then
        raise exception 'APP_FUNCTIONS_BASE_URL is missing from Vault';
    end if;

    v_base := btrim(v_base);
    if v_base not like 'https://%' then
        raise exception 'APP_FUNCTIONS_BASE_URL is not an https project origin';
    end if;
    v_base := rtrim(v_base, '/');

    return v_base || '/functions/v1/' || btrim(p_function_name);
end;
$$;

comment on function private.edge_function_url(text) is
    'Internal helper: resolves the absolute URL of an edge function from the APP_FUNCTIONS_BASE_URL Vault secret, so a cron dispatcher learns which project it is running in at RUNTIME instead of carrying a baked-in project ref that an ADR-0050 apply would carry from staging into production. RAISES when the secret is missing or is not an https origin — never falls back to a default project, because a silent fallback is the bug being fixed. Called by the four private.*_from_cron dispatchers.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function private.edge_function_url(text) from public, anon, authenticated;
