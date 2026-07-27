-- public.leave_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0007_clicks_membership_optin.sql, 0031_group_key_rotation_reseal_and_revoke.sql, 0099_membership_exit_clears_capture_request_state.sql.
-- True-latest definition taken from 0099_membership_exit_clears_capture_request_state.sql.

-- ===========================================================================
-- 2. leave_click — EXTEND to raise needs_rotation (the leaver cannot rotate), and
--    CLEAR the capture provenance stamp with the grant (0099)
-- ===========================================================================
--
-- Unchanged behaviour for the caller's own membership (flip 'left', drop capture/admin); the
-- needs_rotation stamp (0031) so an admin completes the forward-only revocation; and the
-- capture_request_state reset (0099) so the grant and its provenance stamp always move together.
-- Still self-scoped + idempotent.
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
    -- capture_request_state is reset ALONGSIDE can_capture (0099), matching revoke_capture (0065)
    -- and relinquish_capture (0083). Without it the leaver returns at can_capture = false carrying a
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
    'data-model.md §7.4 / §9.6 / ADR-0025 — caller leaves the Click (membership ''left''): drops can_capture and is_admin AND resets capture_request_state -> none, so the exit clears the photographer grant and its provenance stamp together (migration 0099). Without that reset a returning member came back at can_capture = false with a stale ''approved''/''requested'' stamp and was PERMANENTLY WEDGED — request_capture only moves out of (none, declined), cancel_capture_request only clears an outstanding request, and revoke_capture / relinquish_capture both require can_capture = true — while every surface still read "approved"; a stale ''requested'' additionally re-appeared in the admin''s list_pending_capture_requests queue as a request nobody made. Resets to none and NEVER declined: a decline is an ADMIN''S decision and stamping one here would attribute an act to an admin who never made it. ALSO raises click.needs_rotation so an ADMIN completes the forward-only group-key rotation (the leaver cannot rotate), and only when a live membership actually transitioned. Self-scoped; idempotent.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.leave_click(uuid)                            from public, anon;
grant execute on function public.leave_click(uuid)                             to authenticated;
revoke execute on function public.leave_click(uuid) from public, anon;
grant  execute on function public.leave_click(uuid) to authenticated;
revoke execute on function public.leave_click(uuid) from public, anon;
grant  execute on function public.leave_click(uuid)  to authenticated;
