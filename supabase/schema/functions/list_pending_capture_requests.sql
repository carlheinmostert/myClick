-- public.list_pending_capture_requests
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0058_capture_request_and_approve.sql.
-- True-latest definition taken from 0058_capture_request_and_approve.sql.

-- ===========================================================================
-- 6. list_pending_capture_requests(click_id) — the ADMIN's approve queue. [is_admin]
-- ===========================================================================
--
-- Lists each ACTIVE member of a Click with an OUTSTANDING photographer request
-- (capture_request_state = 'requested'), for the admin's approve/decline queue. is_admin-gated
-- INSIDE the query (matching list_pending_members / list_click_members): a non-admin caller gets an
-- EMPTY result (the queue is invisible to non-admins), not an error. Returns the member's
-- account_id + their member-name ciphertext (base64, sealed under the Click group key; the admin is
-- a co-member and decrypts it on-device, migration 0027), so the admin sees WHO is asking.
create or replace function public.list_pending_capture_requests(p_click_id uuid)
returns table (
    account_id              uuid,
    member_name_ciphertext  text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version     integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_admin gate inside the WHERE: a non-admin caller gets no rows (the queue is invisible),
    -- rather than an error. The member name is base64 ciphertext (sealed under the group key); the
    -- admin (a co-member) decrypts it client-side.
    select m.account_id,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and m.capture_request_state = 'requested'
      and public.is_admin(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_pending_capture_requests(uuid) is
    'data-model.md §7.4 / ADR-0025 — lists a Click''s ACTIVE members with an OUTSTANDING photographer request (capture_request_state = requested) for the admin approve/decline queue, with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by the admin co-member) + member_name_version. is_admin-gated inside the query: a non-admin gets an empty result.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_pending_capture_requests(uuid)               from public, anon;
grant  execute on function public.list_pending_capture_requests(uuid)                to authenticated;
