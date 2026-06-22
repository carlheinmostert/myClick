-- 0023_pii_click_name_ciphertext.sql
--
-- E2EE AT-REST PII — FOLLOW-ON SWEEP, piece 2: encrypt the CLICK NAME at rest. After this lands
-- the server holds only ciphertext for click.name; it can no longer read "Greenfield 3B" or
-- "The Smiths". The Click name is medium-sensitivity app-domain PII (spec §2) and was the next
-- field in the documented sweep after person names (spec §6).
--
-- THE KEY PRINCIPLE (spec §3): NO new key material. The Click name is sealed under the CLICK'S
-- GROUP KEY — the key whose audience already matches who may read the name. Every member of a
-- Click already holds (via their identity key) the Click's group key (PROTOCOL.md §6.2); sealing
-- the name under it means every member reads it and the server cannot. This reuses the group-key
-- ratchet that already exists; the name is "just one more thing the group key locks".
--
-- STORAGE (spec §6, mirroring 0020's name treatment):
--   * Add click.name_ciphertext bytea (nullable during migration).
--   * RETIRE the legacy click.name text column to a NON-PII placeholder ('Click <first-4-of-id>'),
--     but DO NOT drop it here — a drop is irreversible and would break the migration window. A
--     LATER, separate migration drops it once every live Click has been re-encrypted by a client
--     that holds its group key. The cutover stays reversible until then.
--
-- THE BASE64 GOTCHAS (spec §5.2; memories gotcha_postgres_bytea_param_no_base64_decode +
-- gotcha_postgres_base64_newlines_swift_decode), identical to 0020:
--   * A bytea RPC PARAM does not base64-decode a base64 string — so the ciphertext param is
--     declared `text` (base64) and the body calls decode(p_..., 'base64'). The put_content_key_wraps
--     / store_embedding / 0020 pattern.
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes
--     with .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- MIGRATION OF EXISTING ROWS (spec §5.5, identical to 0020): the server has NO group key, so it
-- cannot encrypt. Re-encryption is CLIENT-DRIVEN and lazy — a client that holds the Click's group
-- key (a member) re-saves the name (a rename, or an opportunistic backfill) and it becomes
-- ciphertext. Existing plaintext Click names stay server-visible ONLY until a member's client
-- runs the new build and backfills. New Clicks are ciphertext-only from day one.
--
-- THE FAMILY CLICK NAME never round-trips: "My family" is a fixed LOCAL display string (the family
-- Click is hidden from the manageable list — Clicks UX item 2). The client may still seal it like
-- any name on create, but every family-Click read resolves to the local "My Family" string and
-- never depends on decrypting the server name. (Confirmed client-side; no server special-casing.)
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified,
-- EXECUTE authenticated-only. Additive + idempotent.

-- ===========================================================================
-- 1. STORAGE — the new ciphertext column (legacy text column retired, not dropped)
-- ===========================================================================
alter table public.click
    add column if not exists name_ciphertext bytea;

comment on column public.click.name_ciphertext is
    'data-model.md §3.1 / §7.4 — the Click''s name, AES-256-GCM sealed under the CLICK''S GROUP KEY (E2EE at rest; the server cannot read it). Nullable only during the client-driven migration window (NULL ⇒ a legacy Click not yet re-encrypted by a member''s client). The legacy click.name text column is a non-PII placeholder during the window and is dropped in a later migration.';

comment on column public.click.name is
    'RETIRED as a PII store (migration 0023). Holds a non-identifying placeholder (''Click <id-stub>'', derivable from the already-visible click.id) so the NOT NULL contract and any text-name machinery still hold; the REAL name lives encrypted in name_ciphertext, sealed under the group key. Dropped in a later migration once every live Click is re-encrypted.';

-- ===========================================================================
-- 2. create_click — take the name as BASE64 CIPHERTEXT (sealed under the group key), not plaintext
-- ===========================================================================
--
-- The signature changes (the plaintext name param becomes a base64 ciphertext param), so the old
-- (text, click_category) overload MUST be dropped first — CREATE OR REPLACE cannot change the
-- parameter list, and leaving the old overload would let a stale caller keep writing PLAINTEXT
-- Click names into click.name (the very leak we are closing).
drop function if exists public.create_click(text, public.click_category);

-- create_click(name_ciphertext, category)
--   Mints a Click, the creator's active admin Membership, and the first GroupKeyVersion (v1) —
--   unchanged from 0007. The ONLY change: the name arrives as base64 ciphertext (sealed under the
--   group key the SAME create-flow mints, decoded in-SQL into name_ciphertext); the legacy
--   click.name text column is set to a NON-PII placeholder derived from the freshly-minted id. The
--   server never sees a readable Click name.
create or replace function public.create_click(
    p_name_ciphertext text,    -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL)
    p_category        public.click_category
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'create_click: no authenticated principal';
    end if;
    -- Validation moves from the (now-absent) plaintext name to the CIPHERTEXT: a Click must arrive
    -- with a sealed name, never a plaintext one.
    if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then
        raise exception 'create_click: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Mint the Click. The legacy name column gets a temporary non-PII placeholder; the real name
    -- lands only in name_ciphertext. The placeholder is rewritten from the minted id below (the id
    -- is server-generated, so it is only known after the insert).
    insert into public.click (name, name_ciphertext, category)
    values ('Click', decode(p_name_ciphertext, 'base64'), p_category)
    returning id into v_click_id;

    -- Now the id exists: set the placeholder to 'Click <first-4-of-id>' (matching the app's house
    -- style). It carries ZERO PII (derivable from the already-visible click.id) and satisfies the
    -- NOT NULL + non-empty contract; the real name stays in name_ciphertext.
    update public.click
       set name = 'Click ' || substr(replace(v_click_id::text, '-', ''), 1, 4)
     where id = v_click_id;

    -- The creator is an active admin member.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_click_id, false, true, 'active');

    -- The first group-key version. Wraps are distributed via family 6.
    insert into public.group_key_version (click_id, version)
    values (v_click_id, 1);

    return v_click_id;
end;
$$;

comment on function public.create_click(text, public.click_category) is
    'data-model.md §7.4 — mints a Click, the creator''s active admin Membership, and GroupKeyVersion 1. The display name arrives as BASE64 CIPHERTEXT (sealed under the Click''s group key, decoded in-SQL into name_ciphertext); the legacy click.name text column holds a non-PII ''Click <id-stub>'' placeholder. E2EE at rest — the server stores only the name ciphertext (migration 0023).';

-- ===========================================================================
-- 3. update_click — name edits arrive as BASE64 CIPHERTEXT (rename / backfill)
-- ===========================================================================
--
-- The signature changes (plaintext name param → base64 ciphertext param), so the old
-- (uuid, text, click_category) overload must be dropped first.
drop function if exists public.update_click(uuid, text, public.click_category);

-- update_click(click_id, name_ciphertext, category)
--   Renames (re-seals the name client-side under the group key) and/or updates the category.
--   Admin-gated. NULL ciphertext still means "leave the name unchanged" (the partial-update
--   convention is preserved); a non-null ciphertext replaces name_ciphertext. This is ALSO the
--   lazy-migration backfill write: a member who holds the group key seals the current name and
--   calls this, converting a legacy Click in place. The legacy click.name placeholder is untouched.
create or replace function public.update_click(
    p_click_id        uuid,
    p_name_ciphertext text default null,   -- base64; NULL = leave the name unchanged
    p_category        public.click_category default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'update_click: caller is not an admin of %', p_click_id;
    end if;
    update public.click
       set name_ciphertext = coalesce(
               decode(nullif(p_name_ciphertext, ''), 'base64'),
               name_ciphertext),
           category        = coalesce(p_category, category)
     where id = p_click_id;
    if not found then
        raise exception 'update_click: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.update_click(uuid, text, public.click_category) is
    'data-model.md §7.4 — renames (re-seals the Click name under the group key) / updates category (is_admin-gated). The name arrives as BASE64 CIPHERTEXT (decoded in-SQL); NULL ciphertext leaves the name unchanged. Doubles as the client-driven lazy-migration backfill write (migration 0023).';

-- ===========================================================================
-- 4. READ PATHS — return the Click name as BASE64 CIPHERTEXT, never plaintext
-- ===========================================================================
--
-- Three reads expose a Click name: list_my_clicks (0016, the browse list + the recognition chip
-- source), peek_invite (0016, the unauthenticated-ish invite preview), and
-- list_my_people_click_exposure (0020, the exposure pills). Each changes its name column from
-- plaintext to base64 ciphertext + a name_needs_backfill flag; the member decrypts client-side
-- with the held group key. The return types change, so each is dropped first.

-- 4a. list_my_clicks() — the caller's Clicks for the browse list + the recognition-chip name source.
drop function if exists public.list_my_clicks();

create or replace function public.list_my_clicks()
returns table (
    click_id            uuid,
    name_ciphertext     text,     -- base64 of the sealed Click name, or NULL for an unconverted legacy Click
    name_needs_backfill boolean,  -- derived: no ciphertext yet (the client falls back to its cached/last-good name)
    category            public.click_category,
    can_capture         boolean,
    is_admin            boolean,
    state               public.membership_state,
    member_count        integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id                                  as click_id,
           encode(c.name_ciphertext, 'base64')   as name_ciphertext,
           (c.name_ciphertext is null)           as name_needs_backfill,
           c.category                            as category,
           m.can_capture                         as can_capture,
           m.is_admin                            as is_admin,
           m.state                               as state,
           (select count(*)::integer
              from public.membership m2
             where m2.click_id = c.id
               and m2.state = 'active')           as member_count
      from public.membership m
      join public.click c on c.id = m.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
       and c.archived_at is null
     order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 — the caller''s Clicks for the browse list (member-scoped). The Click name is returned as BASE64 CIPHERTEXT (sealed under the group key, migration 0023; decrypted client-side by a member) with a name_needs_backfill flag; member_count is a count only (a named roster is deferred).';

-- 4b. peek_invite(token) — the invite preview. The previewer is NOT yet a member, so they do NOT
--     hold the Click group key and CANNOT decrypt the name. So the preview returns the
--     name ciphertext for shape-consistency PLUS the non-PII placeholder as a human-readable
--     fallback the joiner can show before joining ('Click <id-stub>'); the real name resolves once
--     they join and the admin admits them (they then hold the group key). This is the one read where
--     fail-closed cannot show the real name — the previewer is not entitled to it yet, by design.
drop function if exists public.peek_invite(text);

create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id               uuid,
    click_name_placeholder text,  -- the non-PII 'Click <id-stub>' placeholder (the previewer is not a member; cannot decrypt the real name)
    click_name_ciphertext  text,  -- base64 of the sealed name (returned for shape; only decryptable AFTER joining + admission)
    click_category         public.click_category,
    member_count           integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live, unrevoked, not-used-up
    -- invite token IS the authorisation (unchanged from 0016). Returns no rows when the token is
    -- invalid — the client shows "this invite is no longer valid" on an empty result. The Click
    -- name is NOT decryptable here (the previewer holds no group key), so the read returns the
    -- non-PII placeholder as the human-readable fallback PLUS the ciphertext for shape.
    select c.id                                          as click_id,
           c.name                                        as click_name_placeholder,
           encode(c.name_ciphertext, 'base64')           as click_name_ciphertext,
           c.category                                    as click_category,
           (select count(*)::integer
              from public.membership m
             where m.click_id = c.id and m.state = 'active') as member_count
    from public.invite i
    join public.click c on c.id = i.click_id
    where i.id = p_invite_token::uuid
      and i.revoked_at is null
      and i.expiry >= now()
      and (i.max_uses is null or i.used_count < i.max_uses)
      and c.archived_at is null;
$$;

comment on function public.peek_invite(text) is
    'data-model.md §7.4 — previews an invite before joining. The previewer is NOT a member, so cannot decrypt the Click name (it is sealed under the group key, migration 0023); the read returns the non-PII ''Click <id-stub>'' placeholder as a human-readable fallback PLUS the ciphertext (decryptable only after joining + admission). An invalid/expired/revoked token yields no rows.';

-- 4c. list_my_people_click_exposure() — the exposure pills (0020). The click_name column becomes the
--     ciphertext; the caller is a guardian whose people are opted in, but they are NOT necessarily a
--     MEMBER of every such Click — they may have opted a child into a Click they don't belong to.
--     So this read returns the ciphertext + a backfill flag AND the non-PII placeholder fallback, and
--     the client decrypts the name when it holds the group key (a member) or shows nothing/placeholder
--     otherwise (fail-closed for the name; the Click is still listed by its id). The return type
--     changes (click_name text -> the three name columns), so the old function is dropped first.
drop function if exists public.list_my_people_click_exposure();

create or replace function public.list_my_people_click_exposure()
returns table (
    person_id                 uuid,
    person_name_ciphertext    text,     -- base64 of the sealed person name (0020), or NULL for a legacy row
    name_needs_backfill       boolean,  -- derived: person name has no ciphertext yet
    click_id                  uuid,
    click_name_placeholder    text,     -- non-PII 'Click <id-stub>' fallback (the caller may not be a member)
    click_name_ciphertext     text,     -- base64 of the sealed Click name (0023), or NULL for a legacy Click
    click_name_needs_backfill boolean,  -- derived: Click name has no ciphertext yet
    click_category            public.click_category,
    optin_state               public.optin_state,
    i_admin                   boolean
)
language sql
stable
security definer
set search_path = ''
as $$
    select p.id                                          as person_id,
           encode(p.display_name_ciphertext, 'base64')   as person_name_ciphertext,
           (p.display_name_ciphertext is null)           as name_needs_backfill,
           c.id                                          as click_id,
           c.name                                        as click_name_placeholder,
           encode(c.name_ciphertext, 'base64')           as click_name_ciphertext,
           (c.name_ciphertext is null)                   as click_name_needs_backfill,
           c.category                                    as click_category,
           o.state                                       as optin_state,
           exists (
               select 1
                 from public.membership m
                where m.click_id = c.id
                  and m.account_id = auth.uid()
                  and m.is_admin
                  and m.state = 'active'
           )                                             as i_admin
      from public.guardianship g
      join public.person p on p.id = g.person_id
      join public.optin  o on o.person_id = p.id
      join public.click  c on c.id = o.click_id
     where g.account_id = auth.uid()
       and o.state in ('pending', 'approved')
       and c.category <> 'family'
       and c.archived_at is null
     order by p.created_at, c.created_at;
$$;

comment on function public.list_my_people_click_exposure() is
    'data-model.md §7.5 — maps the caller''s guarded people to the REAL (non-family) Clicks they''re opted into, with the caller''s admin role per Click. Guardianship-gated; family Clicks excluded. The PERSON name is returned as base64 ciphertext (0020) and the CLICK name as base64 ciphertext (0023), each with a backfill flag + the non-PII placeholder fallback; both decrypt client-side (the Click name only when the caller is a member holding the group key).';

-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (match 0007/0016/0020 style).
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category)    from public, anon;
grant  execute on function public.create_click(text, public.click_category)     to authenticated;

revoke execute on function public.update_click(uuid, text, public.click_category) from public, anon;
grant  execute on function public.update_click(uuid, text, public.click_category) to authenticated;

revoke execute on function public.list_my_clicks()                              from public, anon;
grant  execute on function public.list_my_clicks()                              to authenticated;

revoke execute on function public.peek_invite(text)                             from public, anon;
grant  execute on function public.peek_invite(text)                             to authenticated;

revoke execute on function public.list_my_people_click_exposure()               from public, anon;
grant  execute on function public.list_my_people_click_exposure()               to authenticated;
