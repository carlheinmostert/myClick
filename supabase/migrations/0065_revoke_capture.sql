-- 0065_revoke_capture.sql
--
-- ADMIN REVOKE OF THE PHOTOGRAPHER ROLE (can_capture).
-- Complements migration 0058 / ADR-0025: approve_capture grants the role on an outstanding request;
-- revoke_capture is the named admin act that removes an existing grant. Distinct from
-- decline_capture (turns down a *request*, never touches an existing grant).
--
-- Depends on migration 0058 for capture_request_state. Belt below: staging received an early
-- manual apply of revoke_capture before 0058 landed — ensure the column exists so the UPDATE
-- cannot fail with "column does not exist".
--
-- Conventions (data-model.md §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified,
-- EXECUTE granted to authenticated only (revoked from public + anon). Idempotent, state-stamped;
-- failures fail loud. Additive + idempotent: create or replace only.

alter table public.membership
    add column if not exists capture_request_state text not null default 'none';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'membership_capture_request_state_check'
          and conrelid = 'public.membership'::regclass
    ) then
        alter table public.membership
            add constraint membership_capture_request_state_check
            check (capture_request_state in ('none', 'requested', 'approved', 'declined'));
    end if;
end$$;

-- ===========================================================================
-- revoke_capture(click_id, account_id) — an ADMIN removes the photographer role. [is_admin]
-- ===========================================================================
--
-- Admin-gated. Clears the TARGET member's can_capture and resets capture_request_state to 'none'
-- so they may request the role again. Acts only on an ACTIVE member who currently holds the grant
-- (can_capture = true). Idempotent: an already-non-photographer matches no rows and is a no-op.
-- Does NOT remove the member from the Click (remove_member is a separate act). Does NOT consult
-- the deferred billing licence (decoupled from billing, ADR-0025 / ADR-0012). No crypto in SQL.
create or replace function public.revoke_capture(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'revoke_capture: caller is not an admin of %', p_click_id;
    end if;

    update public.membership
       set can_capture           = false,
           capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and can_capture = true;
end;
$$;

comment on function public.revoke_capture(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN revokes an existing photographer grant: flips can_capture = false and resets capture_request_state -> none. is_admin-gated; acts only on an active member who currently holds the grant. Idempotent no-op otherwise. Does NOT remove the member (remove_member is separate). Decoupled from the deferred billing licence (migration 0007 / ADR-0012). No crypto in SQL.';

revoke execute on function public.revoke_capture(uuid, uuid) from public, anon;
grant  execute on function public.revoke_capture(uuid, uuid)  to authenticated;
