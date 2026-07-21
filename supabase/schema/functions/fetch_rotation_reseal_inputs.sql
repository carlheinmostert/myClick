-- public.fetch_rotation_reseal_inputs
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0031_group_key_rotation_reseal_and_revoke.sql.
-- True-latest definition taken from 0031_group_key_rotation_reseal_and_revoke.sql.

-- ===========================================================================
-- 4. fetch_rotation_reseal_inputs — the admin device's ONE read before rotating
-- ===========================================================================
--
-- Returns everything the rotating admin must re-seal under the new key, as opaque base64: the
-- Click name ciphertext, and each active member's account_id + identity public key +
-- member_name_ciphertext + member_name_version. The admin (a member, holding the OLD group key)
-- decrypts each name under the old key and re-seals under the freshly-minted new key. is_admin-gated
-- INSIDE the query: a non-admin caller gets an empty result (mirrors list_click_members' gate), and
-- the scalar Click name is null for a non-admin. The roster content keys to carry over come from the
-- existing fetch_roster_ciphertext; this read covers only the name/pubkey inputs.
create or replace function public.fetch_rotation_reseal_inputs(p_click_id uuid)
returns table (
    -- One row per active member; the Click name ciphertext is repeated on every row (a single
    -- scalar per Click), so the device reads it once and the member columns per row.
    click_name_ciphertext   text,    -- base64 of click.name_ciphertext (under the OLD group key), or null
    account_id              uuid,
    identity_public_key     text,    -- base64 of account.identity_public_key (the new-key wrap target), or null
    member_name_ciphertext  text,    -- base64 of membership.member_name_ciphertext (under the OLD key), or null
    member_name_version     integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_admin gate inside the WHERE: a non-admin gets no rows. Active members only — a 'left' /
    -- 'removed' membership is not a remaining member and must not receive the new key.
    select encode(c.name_ciphertext, 'base64')        as click_name_ciphertext,
           m.account_id,
           encode(a.identity_public_key, 'base64')     as identity_public_key,
           encode(m.member_name_ciphertext, 'base64')  as member_name_ciphertext,
           m.member_name_version
    from public.membership m
    join public.click   c on c.id = m.click_id
    join public.account a on a.id = m.account_id
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_admin(p_click_id)
    order by m.created_at;
$$;

comment on function public.fetch_rotation_reseal_inputs(uuid) is
    'data-model.md §7.7 / §9.6 [P] — the admin device''s pre-rotation read: the Click name ciphertext + each ACTIVE member''s account_id, identity public key, and member-name ciphertext/version, all opaque base64, so the admin re-seals every group-key-sealed name under the new version. is_admin-gated inside the query (a non-admin gets an empty result).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_rotation_reseal_inputs(uuid) from public, anon;
grant  execute on function public.fetch_rotation_reseal_inputs(uuid) to authenticated;
