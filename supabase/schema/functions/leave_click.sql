-- public.leave_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0007_clicks_membership_optin.sql, 0031_group_key_rotation_reseal_and_revoke.sql.
-- True-latest definition taken from 0031_group_key_rotation_reseal_and_revoke.sql.

-- ===========================================================================
-- 2. leave_click — EXTEND to raise needs_rotation (the leaver cannot rotate)
-- ===========================================================================
--
-- Unchanged behaviour for the caller's own membership (flip 'left', drop capture/admin); ADDS the
-- needs_rotation stamp so an admin completes the forward-only revocation. Still self-scoped + idempotent.
create or replace function public.leave_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_left       boolean := false;
begin
    if v_account_id is null then
        raise exception 'leave_click: no authenticated principal';
    end if;
    -- capture_request_state is reset ALONGSIDE can_capture, matching revoke_capture (0065) and
    -- relinquish_capture (0083). Without it the leaver returns at can_capture = false carrying a
    -- stamp that only ever gets written next to can_capture = true, and request_capture — which
    -- moves out of ('none', 'declined') only — can never take them back. 'none' and never
    -- 'declined': a decline is an admin's decision and no admin made one here.
    update public.membership
       set state                 = 'left',
           can_capture           = false,
           is_admin              = false,
           capture_request_state = 'none'
     where click_id = p_click_id and account_id = v_account_id
       and state in ('pending', 'active');
    -- Only raise the rotation-owed stamp if this call actually transitioned a live membership to
    -- 'left' (idempotent: a repeated leave that changed nothing must not re-flag a Click whose
    -- rotation already completed).
    get diagnostics v_left = row_count;
    if v_left then
        update public.click set needs_rotation = true where id = p_click_id;
    end if;
end;
$$;

comment on function public.leave_click(uuid) is
    'data-model.md §7.4 / §9.6 — caller leaves the Click (membership ''left'') AND raises click.needs_rotation so an ADMIN completes the forward-only group-key rotation (the leaver cannot rotate). Self-scoped; idempotent.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.leave_click(uuid)                            from public, anon;
grant execute on function public.leave_click(uuid)                             to authenticated;
revoke execute on function public.leave_click(uuid) from public, anon;
grant  execute on function public.leave_click(uuid) to authenticated;
