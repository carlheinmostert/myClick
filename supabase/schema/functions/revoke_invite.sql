-- public.revoke_invite
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0016_clicks_read_and_durable_invite.sql.
-- True-latest definition taken from 0016_clicks_read_and_durable_invite.sql.

-- ---------------------------------------------------------------------------
-- revoke_invite(invite_token)
--   Admin kills an invite (§7.4). Admin-gated on the invite's Click; idempotent
--   (re-revoke is a no-op). A revoked invite fails peek_invite and join_click.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_invite(p_invite_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id
      from public.invite
     where id = p_invite_token::uuid;
    if not found then
        raise exception 'revoke_invite: invalid invite';
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'revoke_invite: caller is not an admin of %', v_click_id;
    end if;
    update public.invite
       set revoked_at = now()
     where id = p_invite_token::uuid
       and revoked_at is null;  -- idempotent: re-revoke is a no-op
end;
$$;

comment on function public.revoke_invite(text) is
    'data-model.md §7.4 — revokes an invite (is_admin-gated; idempotent). A revoked invite fails peek_invite and join_click.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_invite(text) from public, anon;
grant  execute on function public.revoke_invite(text) to authenticated;
