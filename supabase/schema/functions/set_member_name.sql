-- public.set_member_name
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0027_member_display_names.sql.
-- True-latest definition taken from 0027_member_display_names.sql.

-- ===========================================================================
-- 3. set_member_name — the CO-MEMBER name (under the Click group key), member-gated.
-- ===========================================================================
--
-- Sets the caller's OWN membership.member_name_ciphertext for a Click and bumps member_name_version.
-- The caller must be an ACTIVE member (the audience that holds the group key). The server cannot
-- verify the ciphertext was sealed under the right key (it has no keys); the CLIENT only calls this
-- once it holds the group key, and a wrongly-sealed name simply fails closed on read. A plaintext
-- name is NEVER accepted.
create or replace function public.set_member_name(
    p_click_id            uuid,
    p_name_ciphertext_b64 text     -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL)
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
        raise exception 'set_member_name: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'set_member_name: caller is not an active member of %', p_click_id;
    end if;
    if p_name_ciphertext_b64 is null or length(trim(p_name_ciphertext_b64)) = 0 then
        raise exception 'set_member_name: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;
    update public.membership
       set member_name_ciphertext = decode(p_name_ciphertext_b64, 'base64'),
           member_name_version    = coalesce(member_name_version, 0) + 1
     where click_id   = p_click_id
       and account_id = v_account_id
       and state      = 'active';
    if not found then
        raise exception 'set_member_name: no active membership for caller in %', p_click_id;
    end if;
end;
$$;

comment on function public.set_member_name(uuid, text) is
    'data-model.md §7.4 / §9.6 — sets the caller''s OWN member name in a Click as BASE64 CIPHERTEXT (sealed under the Click group key, decoded in-SQL into membership.member_name_ciphertext) and bumps member_name_version. is_member-gated; the client calls it only once it holds the group key. E2EE at rest.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_member_name(uuid, text)                     from public, anon;
grant  execute on function public.set_member_name(uuid, text)                      to authenticated;
