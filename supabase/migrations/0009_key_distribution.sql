-- 0009_key_distribution.sql
--
-- Implements docs/data-model.md §7.7 (Family 6 — Key distribution `[P]`).
--
-- This is the STORAGE PORT: the only family the protocol adapter calls. Every
-- payload is opaque ciphertext (bytea) and IDs. The server stores and returns
-- bytes; it never interprets them (PROTOCOL.md is out of scope). The functions
-- here move ciphertext in and out under the §8.2 predicates:
--   * is_guardian — store_embedding, put_content_key_wraps (a guardian stores
--     their own child's templates and content-key wraps).
--   * is_admin    — distribute_group_key, rotate_group_key (admit/rotation are
--     governance acts; §8.2 maps "rotate and distribute keys" to is_admin).
--   * is_member   — fetch_my_group_key_wraps, fetch_roster_ciphertext (a member
--     fetches what is wrapped for them / their Click's roster; §8.3.1).
--
-- Batch payloads (member_wraps[], rewrapped_content_keys[]) are passed as jsonb
-- arrays so the protocol-opaque bytea elements travel base64-encoded inside the
-- structure without inventing SQL composite types the adapter must mirror. Each
-- element's bytea field is base64; the function decode()s it back to bytea for
-- storage. This keeps the wire shape JSON-friendly and the stored form bytea.
--
-- SECURITY DEFINER, empty search_path, schema-qualified; EXECUTE to
-- authenticated only.

-- ---------------------------------------------------------------------------
-- store_embedding(person_id, template_index, ciphertext, model_version)  [P]
--   Stores one encrypted template (§7.7). Guardian-gated. Upserts the slot
--   (person, template_index) so re-enrolment replaces in place (the 0002 unique
--   constraint). Idempotent on the slot.
-- ---------------------------------------------------------------------------
create or replace function public.store_embedding(
    p_person_id      uuid,
    p_template_index smallint,
    p_ciphertext     bytea,
    p_model_version  text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id uuid;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'store_embedding: caller is not a guardian of %', p_person_id;
    end if;
    if p_ciphertext is null then
        raise exception 'store_embedding: ciphertext must not be null';
    end if;
    if p_template_index < 0 or p_template_index > 5 then
        raise exception 'store_embedding: template_index must be 0..5';
    end if;

    insert into public.embedding (person_id, template_index, ciphertext, model_version)
    values (p_person_id, p_template_index, p_ciphertext, p_model_version)
    on conflict (person_id, template_index) do update
        set ciphertext    = excluded.ciphertext,
            model_version = excluded.model_version
    returning id into v_id;

    return v_id;
end;
$$;

comment on function public.store_embedding(uuid, smallint, bytea, text) is
    'data-model.md §7.7 [P] — stores one encrypted face template (opaque bytea); is_guardian-gated, upserts the slot.';

-- ---------------------------------------------------------------------------
-- put_content_key_wraps(person_id, wraps[])  [P]
--   Stores content-key wraps (vault and/or group) (§7.7). Guardian-gated.
--   wraps is a jsonb array; each element:
--     { "wrapped_under": "vault_key" | "group_key",
--       "group_key_version_id": <uuid|null>,    -- required iff group_key
--       "wrapped_content_key": "<base64 bytea>" }
--   Idempotent: a vault wrap replaces the person's single vault wrap; a group
--   wrap replaces the (person, group_key_version) wrap.
-- ---------------------------------------------------------------------------
create or replace function public.put_content_key_wraps(
    p_person_id uuid,
    p_wraps     jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_elem   jsonb;
    v_under  public.wrapped_under;
    v_gkv    uuid;
    v_count  integer := 0;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'put_content_key_wraps: caller is not a guardian of %', p_person_id;
    end if;
    if p_wraps is null or jsonb_typeof(p_wraps) <> 'array' then
        raise exception 'put_content_key_wraps: wraps must be a jsonb array';
    end if;

    for v_elem in select * from jsonb_array_elements(p_wraps)
    loop
        v_under := (v_elem ->> 'wrapped_under')::public.wrapped_under;
        v_gkv   := nullif(v_elem ->> 'group_key_version_id', '')::uuid;

        if v_under = 'group_key' and v_gkv is null then
            raise exception 'put_content_key_wraps: group_key wrap requires group_key_version_id';
        end if;
        if v_under = 'vault_key' and v_gkv is not null then
            raise exception 'put_content_key_wraps: vault_key wrap must not carry group_key_version_id';
        end if;

        if v_under = 'vault_key' then
            -- One vault wrap per person: replace in place. The uniqueness is a
            -- PARTIAL unique index (0002), so the conflict target is the
            -- inferred (columns) WHERE <predicate>, not a named constraint.
            insert into public.content_key_wrap
                (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
            values
                (p_person_id, 'vault_key', null, decode(v_elem ->> 'wrapped_content_key', 'base64'))
            on conflict (person_id) where (wrapped_under = 'vault_key')
                do update set wrapped_content_key = excluded.wrapped_content_key;
        else
            -- One group wrap per (person, group_key_version): replace in place.
            insert into public.content_key_wrap
                (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
            values
                (p_person_id, 'group_key', v_gkv, decode(v_elem ->> 'wrapped_content_key', 'base64'))
            on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
                do update set wrapped_content_key = excluded.wrapped_content_key;
        end if;

        v_count := v_count + 1;
    end loop;

    return v_count;
end;
$$;

comment on function public.put_content_key_wraps(uuid, jsonb) is
    'data-model.md §7.7 [P] — stores a person''s content-key wraps (vault and/or group); opaque bytea, is_guardian-gated.';

-- ---------------------------------------------------------------------------
-- distribute_group_key(click_id, version, member_wraps[])  [P]
--   Distributes a group-key version on admit (§7.7). Admin-gated. Ensures the
--   GroupKeyVersion row for (click, version) exists, then stores one
--   GroupKeyWrap per member.
--   member_wraps is a jsonb array; each element:
--     { "account_id": <uuid>, "wrapped_group_key": "<base64 bytea>" }
--   Idempotent on (version, account).
-- ---------------------------------------------------------------------------
create or replace function public.distribute_group_key(
    p_click_id     uuid,
    p_version      integer,
    p_member_wraps jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_gkv_id uuid;
    v_elem   jsonb;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'distribute_group_key: caller is not an admin of %', p_click_id;
    end if;
    if p_member_wraps is null or jsonb_typeof(p_member_wraps) <> 'array' then
        raise exception 'distribute_group_key: member_wraps must be a jsonb array';
    end if;

    -- Ensure the version row (idempotent on the unique (click, version)).
    insert into public.group_key_version (click_id, version)
    values (p_click_id, p_version)
    on conflict (click_id, version) do nothing;

    select id into v_gkv_id
      from public.group_key_version
     where click_id = p_click_id and version = p_version;

    for v_elem in select * from jsonb_array_elements(p_member_wraps)
    loop
        insert into public.group_key_wrap (group_key_version_id, account_id, wrapped_group_key)
        values (
            v_gkv_id,
            (v_elem ->> 'account_id')::uuid,
            decode(v_elem ->> 'wrapped_group_key', 'base64')
        )
        on conflict (group_key_version_id, account_id) do update
            set wrapped_group_key = excluded.wrapped_group_key;
    end loop;

    return v_gkv_id;
end;
$$;

comment on function public.distribute_group_key(uuid, integer, jsonb) is
    'data-model.md §7.7 [P] — distributes a group-key version on admit (per-member wraps); is_admin-gated, opaque bytea.';

-- ---------------------------------------------------------------------------
-- rotate_group_key(click_id, expected_version, new_version, member_wraps[],
--                  rewrapped_content_keys[])  [P]
--   Rotates with OPTIMISTIC CONCURRENCY on expected_version (§7.7, PROTOCOL.md
--   §6.5). Admin-gated. Rejects if the current max version <> expected_version
--   (a stale rotation; caller refetches and retries). Mints new_version, stores
--   the per-member group-key wraps, and replaces the rewrapped content-key
--   group wraps under the new version.
--   member_wraps: [{ account_id, wrapped_group_key (base64) }]
--   rewrapped_content_keys: [{ person_id, wrapped_content_key (base64) }]
-- ---------------------------------------------------------------------------
create or replace function public.rotate_group_key(
    p_click_id               uuid,
    p_expected_version       integer,
    p_new_version            integer,
    p_member_wraps           jsonb,
    p_rewrapped_content_keys jsonb default '[]'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_current_max integer;
    v_new_gkv_id  uuid;
    v_elem        jsonb;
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

    -- Optimistic concurrency: the live max version must equal expected_version.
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

    -- Per-member group-key wraps under the new version.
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

    -- Re-wrapped content keys under the new group-key version (roster carry-over).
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

    return v_new_gkv_id;
end;
$$;

comment on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb) is
    'data-model.md §7.7 [P] — rotates the group key with optimistic concurrency on expected_version (PROTOCOL.md §6.5); is_admin-gated.';

-- ---------------------------------------------------------------------------
-- fetch_my_group_key_wraps(click_id)  [P]
--   Returns the wraps for the calling member (§7.7). Member-gated. Returns the
--   caller's GroupKeyWrap rows across all of the Click's versions, as opaque
--   base64 bytea — the caller's Secure Enclave unwraps them.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_my_group_key_wraps(p_click_id uuid)
returns table (
    group_key_version_id uuid,
    version              integer,
    wrapped_group_key    text   -- base64
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if not public.is_member(p_click_id) then
        raise exception 'fetch_my_group_key_wraps: caller is not a member of %', p_click_id;
    end if;

    return query
        select gkw.group_key_version_id,
               gkv.version,
               encode(gkw.wrapped_group_key, 'base64')
          from public.group_key_wrap gkw
          join public.group_key_version gkv on gkv.id = gkw.group_key_version_id
         where gkv.click_id = p_click_id
           and gkw.account_id = v_account_id
         order by gkv.version;
end;
$$;

comment on function public.fetch_my_group_key_wraps(uuid) is
    'data-model.md §7.7 [P] — returns the caller''s group-key wraps for a Click (opaque base64); is_member-gated.';

-- ---------------------------------------------------------------------------
-- fetch_roster_ciphertext(click_id)  [P]
--   Returns roster ciphertext for on-device recognition (§7.7, PROTOCOL.md
--   §7.3). MEMBERSHIP-GATED (§8.3.1): a member may fetch the Click's roster
--   ciphertext — secrecy beyond that is crypto-gated, not access-gated. Returns,
--   per approved-opt-in person, their embedding ciphertexts and the group-key
--   content-key wraps for this Click's versions. All opaque base64 bytea.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_roster_ciphertext(p_click_id uuid)
returns table (
    person_id            uuid,
    template_index       smallint,
    embedding_ciphertext text,   -- base64
    model_version        text,
    group_key_version_id uuid,
    wrapped_content_key  text    -- base64
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'fetch_roster_ciphertext: caller is not a member of %', p_click_id;
    end if;

    return query
        select e.person_id,
               e.template_index,
               encode(e.ciphertext, 'base64'),
               e.model_version,
               ckw.group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')
          from public.optin o
          join public.embedding e on e.person_id = o.person_id
          join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'approved'
         order by e.person_id, e.template_index;
end;
$$;

comment on function public.fetch_roster_ciphertext(uuid) is
    'data-model.md §7.7 [P] / §8.3.1 — returns a Click''s roster ciphertext for on-device recognition; is_member-gated, opaque base64.';

-- ---------------------------------------------------------------------------
-- fetch_account_pubkey(account_id)  [P]
--   Returns a public key, to wrap a group key for a new member (§7.7). The
--   identity public key is NOT a secret — it is the wrap target. Returned as
--   opaque base64. ASSUMPTION: §8.2 names no predicate for this fetch; a public
--   key is public by construction, so the gate is simply "authenticated" (any
--   logged-in account may fetch a pubkey to wrap a key for that account). The
--   private key never leaves the Enclave, so exposing the public key is safe.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_account_pubkey(p_account_id uuid)
returns text   -- base64 of identity_public_key, or null if unpublished
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_pubkey bytea;
begin
    if auth.uid() is null then
        raise exception 'fetch_account_pubkey: no authenticated principal';
    end if;
    select identity_public_key into v_pubkey
      from public.account where id = p_account_id and closed_at is null;
    if v_pubkey is null then
        return null;   -- account unknown or no published key yet
    end if;
    return encode(v_pubkey, 'base64');
end;
$$;

comment on function public.fetch_account_pubkey(uuid) is
    'data-model.md §7.7 [P] — returns an account''s identity public key (the wrap target; public by construction).';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.store_embedding(uuid, smallint, bytea, text)                    from public, anon;
revoke execute on function public.put_content_key_wraps(uuid, jsonb)                              from public, anon;
revoke execute on function public.distribute_group_key(uuid, integer, jsonb)                      from public, anon;
revoke execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb)          from public, anon;
revoke execute on function public.fetch_my_group_key_wraps(uuid)                                  from public, anon;
revoke execute on function public.fetch_roster_ciphertext(uuid)                                   from public, anon;
revoke execute on function public.fetch_account_pubkey(uuid)                                      from public, anon;

grant execute on function public.store_embedding(uuid, smallint, bytea, text)                     to authenticated;
grant execute on function public.put_content_key_wraps(uuid, jsonb)                               to authenticated;
grant execute on function public.distribute_group_key(uuid, integer, jsonb)                       to authenticated;
grant execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb)           to authenticated;
grant execute on function public.fetch_my_group_key_wraps(uuid)                                   to authenticated;
grant execute on function public.fetch_roster_ciphertext(uuid)                                    to authenticated;
grant execute on function public.fetch_account_pubkey(uuid)                                       to authenticated;
