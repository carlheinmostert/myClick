-- 0033_remove_member_needs_rotation.sql
--
-- PRIVACY RE-GATE SHOULD-FIX. remove_member (0007) flipped membership.state='removed' but did NOT
-- raise click.needs_rotation, unlike leave_click (extended in 0031). The client removes-then-rotates;
-- if the rotation fails (network/crypto) and the admin does not retry, the half-completed remove left
-- NO durable server-side stamp — the removed member kept group-key version v and could decrypt
-- v-sealed content until some later rotation. The client's own comments asserted "the server's
-- needs_rotation stamp is the durable backstop" for the remove path, but it was never wired.
--
-- FIX: mirror leave_click — remove_member raises click.needs_rotation when it actually transitions a
-- live membership to 'removed'. The happy path nets to no flag (a successful rotate_group_key clears
-- needs_rotation, 0031); a FAILED rotation leaves the durable stamp so the next admin action completes
-- the forward-immediate revocation. Idempotent; is_admin-gated (unchanged).
create or replace function public.remove_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_removed boolean := false;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'remove_member: caller is not an admin of %', p_click_id;
    end if;
    update public.membership
       set state = 'removed', can_capture = false, is_admin = false
     where click_id = p_click_id and account_id = p_account_id
       and state in ('pending', 'active');
    -- Only stamp rotation-owed if this call actually removed a live membership (idempotent: a repeated
    -- remove that changed nothing must not re-flag a Click whose rotation already completed).
    get diagnostics v_removed = row_count;
    if v_removed then
        update public.click set needs_rotation = true where id = p_click_id;
    end if;
end;
$$;

comment on function public.remove_member(uuid, uuid) is
    'data-model.md 7.4 / 9.6 -- admin removes a member (state removed; is_admin-gated; idempotent) AND raises click.needs_rotation (mirroring leave_click, 0031) so a remove whose group-key rotation fails leaves a durable backstop for the next admin action. A successful rotate_group_key clears the stamp.';
