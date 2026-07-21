-- public.close_account
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0006_accounts_persons.sql.
-- True-latest definition taken from 0006_accounts_persons.sql.

-- ---------------------------------------------------------------------------
-- close_account()
--   Soft-deletes for 30 days, then hard-deletes (§7.2, PROTOCOL.md §8.5).
--   This RPC performs the soft-delete (stamps closed_at). The hard-delete after
--   the window is a scheduled job (2c) — out of scope here. Idempotent: a
--   second call leaves the original closed_at in place.
-- ---------------------------------------------------------------------------
create or replace function public.close_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'close_account: no authenticated principal';
    end if;

    update public.account
       set closed_at = now()
     where id = v_account_id
       and closed_at is null;   -- idempotent: do not move an existing closed_at
end;
$$;

comment on function public.close_account() is
    'data-model.md §7.2 — soft-deletes the caller''s account (30-day window precedes hard-delete; PROTOCOL.md §8.5).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.close_account()                              from public, anon;
grant execute on function public.close_account()                               to authenticated;
