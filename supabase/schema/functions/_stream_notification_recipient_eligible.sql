-- public._stream_notification_recipient_eligible
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- ---------------------------------------------------------------------------------------------
-- PROVENANCE -- HAND-AUTHORED FROM THE LIVE DATABASE. READ THIS BEFORE TRUSTING IT.
-- ---------------------------------------------------------------------------------------------
-- Every other file in this directory was extracted from migration text and then PROVEN against
-- the live database. This one could not be, and the difference matters.
--
-- WHY NO TEXTUAL SOURCE EXISTS
--   0065_stream_notification_delivery.sql does not contain this function as a literal statement.
--   It contains a DO block that holds TWO complete bodies as string literals and picks one with
--   `execute` at apply time, branching on whether public._stream_blob_deliverable_to(uuid, uuid)
--   existed when 0065 ran:
--     - branch taken when it exists: delegate the final decision to _stream_blob_deliverable_to
--     - branch taken when it does not: a self-contained stub carrying a TODO(staging) marker
--   Which body a database ends up running is therefore a property of WHEN it was migrated, not
--   of what the file says. There is no single definition in git to extract, so the extractor
--   reports it UNRESOLVED ("no CREATE in migrations") rather than guessing a branch.
--
-- WHERE THIS BODY CAME FROM
--   Read directly out of pg_proc.prosrc on STAGING (gjwsgizrruxhviuffhqj) on 2026-07-21 and
--   transcribed byte-for-byte via base64, not retyped. md5(prosrc) = b0700536f34d9f93b49f619fbec2259f.
--   Staging took the FIRST branch: _stream_blob_deliverable_to was present, so the live function
--   is the delegating body, not the stub.
--
-- HOW STRONG THIS CLAIM IS -- WEAKER THAN THE REST OF THIS DIRECTORY
--   Canonicalising from live means canonicalising WHATEVER IS LIVE. For every other function here
--   the verification answers "does git's stated intent match the database?", and a mismatch is a
--   finding. For this one that question cannot be asked, because git states no intent to compare
--   against. This file records what staging runs; it does not prove that is what anyone intended.
--   The body does match 0065's first branch verbatim, which corroborates it -- but 0065's branch
--   is not the authority here, the database is, and a database that had been migrated in the other
--   order would have yielded the stub instead.
--
-- WHAT WOULD MAKE IT AS STRONG AS THE OTHERS
--   Applying this file to a database whose branch resolved the other way REPLACES the stub with
--   the delegating body. That is a real behaviour change, not a no-op, and it is the correct
--   direction (the stub's own TODO(staging) asks for exactly this). It is called out here because
--   the apply rule for this directory is "apply every file on every deploy", and a reviewer is
--   entitled to know which of these files can change behaviour rather than merely re-assert it.
-- ---------------------------------------------------------------------------------------------

create or replace function public._stream_notification_recipient_eligible(
    p_account_id uuid,
    p_blob_id    uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
    if to_regprocedure('public._stream_entitlement_admits(uuid)') is not null then
        if not public._stream_entitlement_admits(p_account_id) then
            return false;
        end if;
    end if;

    if not exists (
        select 1
          from public.membership m
          join public.stream_blob sb on sb.click_id = m.click_id
         where sb.id = p_blob_id
           and m.account_id = p_account_id
           and m.state = 'active'
           and m.stream_notifications_enabled
    ) then
        return false;
    end if;

    return public._stream_blob_deliverable_to(p_account_id, p_blob_id);
end;
$function$;

comment on function public._stream_notification_recipient_eligible(uuid, uuid) is
    'Internal helper: evaluates whether an account should receive a Stream poke for a blob. Gates on entitlement (when _stream_entitlement_admits exists), then active membership with stream notifications enabled, then delegates the final decision to _stream_blob_deliverable_to.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Live ACL on staging is `postgres=X/postgres | service_role=X/postgres`, which this reproduces:
-- the revoke below closes public, anon and authenticated, and service_role's EXECUTE comes from
-- Supabase's stock pg_default_acl rather than from an explicit grant. No grant is issued here,
-- because none is issued in the migrations either -- adding one would widen the file beyond what
-- the database was actually given.
revoke execute on function public._stream_notification_recipient_eligible(uuid, uuid) from public, anon, authenticated;
