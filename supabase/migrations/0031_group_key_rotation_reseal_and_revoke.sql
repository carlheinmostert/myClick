-- 0031_group_key_rotation_reseal_and_revoke.sql
--
-- REVOCATION IS THE POINT — make rotation actually revoke (PROTOCOL.md §6.4, §9; data-model.md
-- §7.4, §9.6). This migration closes a CONFIRMED, BLOCKING pre-production privacy hole: a
-- removed / departed member kept their copy of the group key and could still decrypt content
-- sealed to the Click AFTERWARD, so the product's stated "forward-immediate" revocation was not
-- kept. `remove_member` / `leave_click` (0007) only flipped `membership.state`; they did NOT
-- rotate the group key, did NOT re-seal the group-key-bound PII, and did NOT remove the affected
-- account's `group_key_wrap`. The 0009 `rotate_group_key` re-wrapped member keys + roster content
-- keys but did NOT re-seal the group-key-sealed names and did NOT defence-in-depth-delete the
-- removed member's wraps — and it had NO production caller at all.
--
-- WHAT THIS MIGRATION DOES (server side; the admin's DEVICE does all the crypto, the server only
-- stores ciphertext and ids, PROTOCOL.md §5.2):
--
--   1. REPLACES `rotate_group_key` with a wider, atomic RPC that — in one transaction —
--        * mints group-key version v+1 for the Click;
--        * installs the per-member group-key wraps of the NEW key for the REMAINING members ONLY
--          (the removed account is simply absent from the list → never receives the new key →
--          locked out, §9.1);
--        * re-wraps the opted-in persons' content keys under v+1 (`wrapped_under='group_key'`
--          carry-over, §6.3 — the cheap content-key re-wrap, never the kilobyte embeddings);
--        * re-seals the GROUP-KEY-SEALED PII under v+1: `click.name_ciphertext`, every active
--          `membership.member_name_ciphertext` (bumping `member_name_version`) — closing the
--          §9.6 "rotation must re-seal" obligation that was an open TODO;
--        * REVOKES every live invite for the Click (stamps `revoked_at`) — an outstanding invite
--          is a join path whose admission would distribute a key during a revocation, and any
--          `invite.inviter_name_ciphertext` it holds is bound to the OLD version and would fail
--          closed; forcing a fresh invite is the honest, safe behaviour (M3 TODO resolution);
--        * DELETES the REMOVED member's `group_key_wrap` rows for the Click across ALL versions
--          (defence in depth — the cryptographic guarantee is the new version they never get, but
--          we do not leave their wraps lying around either).
--      Optimistic concurrency on `p_expected_version` is preserved (§6.5): a stale rotation throws
--      `40001` and the caller refetches + retries. is_admin-gated. Atomic — any failure rolls the
--      whole rotation back, so the Click is never left half-rotated.
--
--   2. ADDS `fetch_rotation_reseal_inputs(click_id)` — the admin device's ONE read to gather
--      everything it must re-seal under the new key: the current `click.name_ciphertext`, every
--      active member's `account_id` + identity public key + `member_name_ciphertext` +
--      `member_name_version`, all as opaque base64. The admin (a member, holding the OLD group key)
--      decrypts each name under the old key and re-seals under the freshly-minted new key, then
--      hands the v+1 ciphertexts back through `rotate_group_key`. is_admin-gated; opaque bytes only.
--
-- WHY a server-side re-seal is impossible (and so the device must do it): the server holds NO
-- group key — it cannot decrypt a name to re-encrypt it. Re-sealing is therefore necessarily a
-- DEVICE operation; this RPC only stores the ciphertext the device computes (the same blind-write
-- discipline `update_click` / `set_member_name` already use). The server never reads any name.
--
-- WHAT ROTATION CANNOT DO (stated honestly, PROTOCOL.md §9.3): revocation is FORWARD-ONLY. Photos
-- a removed member already took + saved, or already published, CANNOT be retroactively obscured —
-- there is no reach into anyone else's photo library or feed. Rotation changes only what FUTURE
-- captures recognise. The OLD version's wraps + ciphertexts may remain (the removed member is stuck
-- at v; all NEW content and the re-sealed names are under v+1, which they lack).
--
-- LEAVE vs REMOVE (the forward-only operational limit, data-model.md §7.4 / §9.6):
--   * REMOVE — an admin removes someone; the ADMIN is present and rotates immediately after the
--     state flip → revocation is forward-immediate.
--   * LEAVE — the member leaving cannot rotate (they hold the OLD key they are trying to abandon,
--     and minting + distributing the new key to the remaining members is an ADMIN act). So
--     `leave_click` flips the membership 'left' AND raises `click.needs_rotation` (added here), a
--     durable stamp the next admin action / an admin prompt reads to complete the rotation. We do
--     NOT pretend a leave instantly revokes when no admin is present — that would be a lie. Until
--     an admin rotates, the leaver still holds version v; the honest copy says revocation
--     completes when an admin next acts.
--
-- THE BASE64 GOTCHAS (data-model.md §5.2; gotcha_postgres_bytea_param_no_base64_decode +
-- gotcha_postgres_base64_newlines_swift_decode), identical to every other wrap path here:
--   * A bytea RPC PARAM does not base64-decode — so every ciphertext param is `text` (base64) and
--     the body calls decode(p_..., 'base64').
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes
--     with .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE
-- authenticated-only (revoked from public + anon).

-- ===========================================================================
-- 1. STORAGE — click.needs_rotation (the leave-without-admin stamp)
-- ===========================================================================
--
-- A durable boolean the leaver raises and the next admin rotation clears. Additive, idempotent,
-- defaults false (existing Clicks are not retroactively flagged — only a future leave raises it).
alter table public.click
    add column if not exists needs_rotation boolean not null default false;

comment on column public.click.needs_rotation is
    'data-model.md §7.4 / §9.6 — TRUE when a member LEFT (leave_click) but no admin has yet rotated the group key to complete revocation. The leaver cannot rotate (minting + distributing the new key is an admin act), so this durable stamp tells the next admin action a rotation is owed. Cleared by rotate_group_key. Forward-only honesty: until an admin rotates, the leaver still holds the current version.';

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
    update public.membership
       set state = 'left', can_capture = false, is_admin = false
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

-- ===========================================================================
-- 3. rotate_group_key — REPLACE with the re-seal + revoke + wrap-delete variant
-- ===========================================================================
--
-- The return type is unchanged (uuid = new group-key-version id) but the PARAMETER LIST widens
-- (adds p_name_reseals jsonb + p_removed_account_id uuid), so the old 5-arg function is dropped
-- first (a different signature is a different function in Postgres). The 0009 5-arg version had no
-- production caller, so nothing is orphaned.
--
-- p_member_wraps            : [{ account_id, wrapped_group_key (base64) }]  — REMAINING members only.
-- p_rewrapped_content_keys  : [{ person_id, wrapped_content_key (base64) }] — opted-in roster carry-over.
-- p_name_reseals            : {
--     click_name (base64 | null),                                   -- click.name_ciphertext under v+1
--     members: [{ account_id, name_ciphertext (base64), name_version (int) }]  -- per active member
--   }
-- p_removed_account_id      : the account whose wraps to delete defence-in-depth (null for a pure leave-rotation).
drop function if exists public.rotate_group_key(uuid, integer, integer, jsonb, jsonb);

create or replace function public.rotate_group_key(
    p_click_id               uuid,
    p_expected_version       integer,
    p_new_version            integer,
    p_member_wraps           jsonb,
    p_rewrapped_content_keys jsonb default '[]'::jsonb,
    p_name_reseals           jsonb default '{}'::jsonb,
    p_removed_account_id     uuid  default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_current_max     integer;
    v_new_gkv_id      uuid;
    v_elem            jsonb;
    v_click_name_b64  text;
    v_member          jsonb;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'rotate_group_key: caller is not an admin of %', p_click_id;
    end if;
    if p_member_wraps is null or jsonb_typeof(p_member_wraps) <> 'array' then
        raise exception 'rotate_group_key: member_wraps must be a jsonb array';
    end if;
    if p_new_version <= p_expected_version then
        raise exception 'rotate_group_key: new_version (%) must be greater than expected_version (%)',
            p_new_version, p_expected_version;
    end if;

    -- Optimistic concurrency (§6.5): the live max version must equal expected_version. Two admins
    -- racing serialise — the first wins; the second sees a stale expected_version and retries.
    select max(version) into v_current_max
      from public.group_key_version where click_id = p_click_id;

    if coalesce(v_current_max, 0) <> p_expected_version then
        raise exception 'rotate_group_key: stale rotation — expected version % but current is % (refetch and retry)',
            p_expected_version, coalesce(v_current_max, 0)
            using errcode = '40001';   -- serialization_failure: caller retries
    end if;

    -- Mint the new version.
    insert into public.group_key_version (click_id, version)
    values (p_click_id, p_new_version)
    returning id into v_new_gkv_id;

    -- Per-member group-key wraps under the new version — REMAINING members only (the removed
    -- account is absent from p_member_wraps, so it never receives the new key → revoked, §9.1).
    for v_elem in select * from jsonb_array_elements(p_member_wraps)
    loop
        insert into public.group_key_wrap (group_key_version_id, account_id, wrapped_group_key)
        values (
            v_new_gkv_id,
            (v_elem ->> 'account_id')::uuid,
            decode(v_elem ->> 'wrapped_group_key', 'base64')
        )
        on conflict (group_key_version_id, account_id) do update
            set wrapped_group_key = excluded.wrapped_group_key;
    end loop;

    -- Re-wrapped content keys under the new group-key version (roster carry-over, §6.3 step 3).
    for v_elem in select * from jsonb_array_elements(p_rewrapped_content_keys)
    loop
        insert into public.content_key_wrap
            (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
        values (
            (v_elem ->> 'person_id')::uuid,
            'group_key',
            v_new_gkv_id,
            decode(v_elem ->> 'wrapped_content_key', 'base64')
        )
        on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
            do update set wrapped_content_key = excluded.wrapped_content_key;
    end loop;

    -- Re-seal the GROUP-KEY-SEALED PII under the new version (§9.6 rotation obligation). The admin
    -- device decrypted each name under the OLD key and re-sealed under the NEW key; we only store
    -- the v+1 ciphertext. A name omitted from p_name_reseals is left as-is (it will simply fail
    -- closed on read under the new version — no leak, just a missing value — until next re-sealed).

    -- 3a. Click name.
    v_click_name_b64 := nullif(p_name_reseals ->> 'click_name', '');
    if v_click_name_b64 is not null then
        update public.click
           set name_ciphertext = decode(v_click_name_b64, 'base64')
         where id = p_click_id;
    end if;

    -- 3b. Each active member's own name (re-sealed by the admin under v+1; bump member_name_version).
    if jsonb_typeof(p_name_reseals -> 'members') = 'array' then
        for v_member in select * from jsonb_array_elements(p_name_reseals -> 'members')
        loop
            update public.membership
               set member_name_ciphertext = decode(v_member ->> 'name_ciphertext', 'base64'),
                   member_name_version     = coalesce((v_member ->> 'name_version')::int,
                                                       coalesce(member_name_version, 0) + 1)
             where click_id   = p_click_id
               and account_id = (v_member ->> 'account_id')::uuid
               and state      = 'active'
               and (v_member ->> 'name_ciphertext') is not null
               and length(trim(v_member ->> 'name_ciphertext')) > 0;
        end loop;
    end if;

    -- 3c. Revoke every LIVE invite for the Click. Its inviter-name ciphertext is bound to the OLD
    -- version (would fail closed under v+1), and an outstanding invite is a join path during a
    -- revocation; the inviter mints a fresh invite under the new key. Cleaner + safer than carrying
    -- stale inviter-name ciphertext across the rotation (M3 TODO resolution).
    update public.invite
       set revoked_at = now()
     where click_id = p_click_id
       and revoked_at is null;

    -- 4. Defence in depth: delete the REMOVED member's group-key wraps across ALL versions of this
    -- Click. The real guarantee is the new version they never receive; this also removes their old
    -- wraps so nothing of theirs lingers. (No-op for a leave-only rotation where p_removed_account_id
    -- is null — the leaver's 'left' membership already dropped them from p_member_wraps.)
    if p_removed_account_id is not null then
        delete from public.group_key_wrap gkw
         using public.group_key_version gkv
         where gkw.group_key_version_id = gkv.id
           and gkv.click_id   = p_click_id
           and gkw.account_id = p_removed_account_id;
    end if;

    -- The forward-only revocation is now complete from an admin: clear the leave-owed stamp.
    update public.click set needs_rotation = false where id = p_click_id and needs_rotation;

    return v_new_gkv_id;
end;
$$;

comment on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) is
    'data-model.md §7.7 / §9.6, PROTOCOL.md §6.4/§6.5/§9 [P] — rotates the Click group key on member removal/leave: mints v+1, installs the new-key wraps for REMAINING members only, re-wraps roster content keys, RE-SEALS the group-key-sealed PII (click name + member names) under v+1, REVOKES live invites, and DELETES the removed member''s wraps. Optimistic concurrency on expected_version; is_admin-gated; atomic. The admin device performs all crypto (the server holds no key).';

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

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) from public, anon;
grant  execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) to authenticated;

revoke execute on function public.fetch_rotation_reseal_inputs(uuid) from public, anon;
grant  execute on function public.fetch_rotation_reseal_inputs(uuid) to authenticated;

revoke execute on function public.leave_click(uuid) from public, anon;
grant  execute on function public.leave_click(uuid) to authenticated;
