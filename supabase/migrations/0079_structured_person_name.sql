-- 0079_structured_person_name.sql
--
-- STRUCTURED NAMES — first name + surname as TWO independent ciphertexts, captured at the FAMILY.
-- Slice 781-1 of the guardian-binding design (issue #813; docs/design/guardian-binding-spec.md §5.3).
--
-- WHAT THIS MAKES TRUE. An admin of a 300-child school Click cannot tell five Sallys apart on a first
-- name alone. So a person (the child) and an account (the guardian/member) each carry a first name AND
-- a surname — as two SEPARATE encrypted fields, not one blob. The server still cannot read either: we
-- structure the ciphertext, we do not weaken it.
--
-- THE KEY PRINCIPLE (PROTOCOL.md §3; identical to 0020/0023/0025/0027): NO new key material. Each new
-- field is sealed under EXACTLY the key its single-blob predecessor already uses —
--   * person.first_name_ciphertext / surname_ciphertext → the PERSON'S CONTENT KEY (the same AES-256
--     key that already seals their templates + display name + age band). "The surname is just one more
--     thing the content key locks": exactly the audience that can already recognise the person can read
--     it (the owner via their vault wrap; a Click member via the `.group` wrap); the server, holding
--     only ciphertext + the existing wraps, reads none of it.
--   * account.first_name_ciphertext / surname_ciphertext → the ACCOUNT'S VAULT KEY (the same key that
--     already seals account.display_name_ciphertext, 0027). Self-view, cross-device; no other account
--     holds the vault key, and the server does not either.
-- No new wrap, no new audience, no new escrow — so nothing in PROTOCOL.md's key hierarchy changes.
--
-- THE FAMILY IS THE CAPTURE POINT, AND INHERITANCE IS STRUCTURAL (spec §5.3; ADR-0015/0016;
-- [[project_family_is_roster_source]]). A person is captured ONCE, in the family Click — the roster
-- source (biometric + name). The school / peer Clicks the child later joins INHERIT that person; they
-- never re-capture. Note what that means HERE: there is exactly ONE person row, and every Click reads
-- THAT row through its own `.group` wrap. So inheritance needs no copy, and PROPAGATION IS FREE — a
-- surname filled or edited on the family record via update_person is, by construction, immediately the
-- surname every inheriting Click reads. There is no per-Click name to fan out and no way for the two to
-- drift. The school never captures; it inherits.
--
-- SURNAME IS OPTIONAL HERE. The surname column is NULLABLE and stays so: it is required only where it is
-- EARNED — when a person enters a verification-required school Click (a later slice). At family capture a
-- surname is a nice-to-have, so every write path tolerates its absence (NULL ⇒ "no surname captured").
--
-- BACK-COMPAT — THE LEGACY BLOB STAYS. display_name_ciphertext (person, 0020) and
-- account.display_name_ciphertext (0027) are NOT dropped and NOT retired to a placeholder. They remain
-- the single-blob display name every deployed client already reads, so an older build keeps working
-- unchanged while the structured fields fill in. Each write RPC takes the structured fields as TRAILING
-- DEFAULTED params, so a caller that does not yet pass them behaves EXACTLY as before. A later,
-- separate migration may retire the blob once every client writes structured names; this one does not.
--
-- BACKFILL IS CLIENT-DRIVEN AND LAZY (as 0020/0025): the server has no keys, so it cannot split or
-- encrypt a name. A row whose first_name_ciphertext IS NULL has no structured name yet; the read paths
-- expose that as `structured_name_needs_backfill` so the owning client (which holds the local plaintext
-- roster) seals first + surname under the content key and calls update_person. The legacy plaintext is
-- NEVER shipped down to drive this (privacy-maximal, the 0020 discipline) — the client backfills from
-- its own local roster.
--
-- THE BASE64 GOTCHAS (memories gotcha_postgres_bytea_param_no_base64_decode +
-- gotcha_postgres_base64_newlines_swift_decode), identical to 0020/0023/0025/0027:
--   * A bytea RPC PARAM does not base64-decode a base64 string — it stores the base64 string's bytes
--     literally (double-encode). So every ciphertext param here is declared `text` (base64) and the body
--     calls decode(p_..., 'base64'). NEVER a raw bytea param.
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes with
--     .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- PARTIAL-UPDATE CONVENTION (inherited, deliberately): on update_person / set_my_display_name a NULL (or
-- empty) ciphertext means "leave this field unchanged", exactly as the display name and age band already
-- behave. A consequence, called out honestly: CLEARING an already-captured surname is not expressible
-- through this convention (the same limitation the name and age band already carry). Nothing today needs
-- to clear one; if a later slice does, it wants an explicit clear flag rather than a reinterpretation of
-- NULL, which would silently change every existing caller's semantics.
--
-- SIGNATURE CHANGES = DROP + RECREATE (the 0023 precedent). CREATE OR REPLACE cannot change a parameter
-- list — not even to ADD a trailing defaulted param — and leaving the old overload in place would make
-- the call ambiguous (0027's create_invite lesson). So each function whose signature or return type
-- changes is dropped at its CURRENT signature first, then recreated. Each body below is that function's
-- LATEST body, reproduced verbatim except for the structured fields. The latest is NOT always the
-- migration that introduced the feature — these were resolved by walking every create-or-replace:
--   * create_person, update_person, fetch_my_persons  → 0025 (age band became a ciphertext param)
--   * enrol_person                                    → 0036
--   * set_my_display_name                             → 0027
--   * list_click_recognised_people                    → 0052 (added `distribute`, NOT 0028)
--   * list_my_people_click_exposure                   → 0024 (derived Click-name stub, NOT 0023)
-- Rebuilding either of the last two from its introducing migration would silently REVERT a later fix —
-- dropping `distribute`, or re-exposing a legacy Click's plaintext name to a non-member.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified identifiers,
-- EXECUTE authenticated-only (revoke public + anon). Additive + idempotent (add column if not exists /
-- drop-if-exists + create or replace), so re-applying is a no-op.

-- ===========================================================================
-- 1. STORAGE — the structured name columns (additive, idempotent, nullable)
-- ===========================================================================

-- 1a. PERSON (the child) — sealed under the person's CONTENT KEY, the same key as the display name.
alter table public.person
    add column if not exists first_name_ciphertext bytea;
alter table public.person
    add column if not exists surname_ciphertext bytea;

comment on column public.person.first_name_ciphertext is
    'data-model.md §3.1 / §7.3 — the person''s FIRST NAME, AES-256-GCM sealed under the person''s CONTENT KEY (the same key that seals their templates, display name, and age band; E2EE at rest — the server cannot read it). Captured ONCE at the FAMILY Click (the roster source) and inherited by every other Click through that Click''s `.group` content-key wrap — there is one person row, so inheritance needs no copy and an edit propagates by construction. NULL ⇒ no structured name captured yet (a pre-0079 row); the read paths expose that as structured_name_needs_backfill and the owning client backfills from its local roster. The legacy single-blob display_name_ciphertext (0020) is kept alongside for back-compat and is NOT retired here.';

comment on column public.person.surname_ciphertext is
    'data-model.md §3.1 / §7.3 — the person''s SURNAME, AES-256-GCM sealed under the person''s CONTENT KEY (the same key as first_name_ciphertext; sealed at the same instant, so the audience is identical). A SEPARATE ciphertext from the first name — the pair is what lets a school admin tell five Sallys apart in a 300-child roster (guardian-binding spec §5.3). OPTIONAL by design: NULL is a legitimate "no surname captured", because a surname is required only where it is EARNED — when a person enters a verification-required school Click (a later slice). Captured at the FAMILY and inherited; a fill/edit on the family record propagates to every inheriting Click by construction (one row, no copies).';

-- 1b. ACCOUNT (the guardian/member) — sealed under the account's VAULT KEY, as its display name (0027).
alter table public.account
    add column if not exists first_name_ciphertext bytea;
alter table public.account
    add column if not exists surname_ciphertext bytea;

comment on column public.account.first_name_ciphertext is
    'data-model.md §3.1 / §7.2 / §9.6 — the account holder''s FIRST NAME, AES-256-GCM sealed under the account''s VAULT KEY (the same key that seals account.display_name_ciphertext, 0027; E2EE at rest — no other account holds the vault key, and the server cannot read it). Self-view, cross-device. NULL ⇒ not captured yet. Born ciphertext-only — there is no plaintext account-name column, and none is introduced.';

comment on column public.account.surname_ciphertext is
    'data-model.md §3.1 / §7.2 / §9.6 — the account holder''s SURNAME, AES-256-GCM sealed under the account''s VAULT KEY (the same key as first_name_ciphertext). A SEPARATE ciphertext from the first name (guardian-binding spec §5.3). OPTIONAL: NULL is a legitimate "no surname captured". NOTE the audience: this is the SELF/vault-key view, so it is NOT readable by a Click admin — the admin-visible member name is membership.member_name_ciphertext (group-key sealed, 0027), which this migration deliberately does NOT restructure; the school admin-match slices (#818/#819) own that surface.';

-- ===========================================================================
-- 2. create_person — accept the structured name (trailing, defaulted → back-compat)
-- ===========================================================================
--
-- The granular person mint (0013/0020/0025). The signature changes (two trailing defaulted ciphertext
-- params), so the CURRENT 0025 overload (uuid, text, boolean, text) MUST be dropped first — CREATE OR
-- REPLACE cannot add a param, and leaving the old overload would make the call ambiguous.
--
-- The body is 0025's, unchanged, except that the first name + surname ciphertexts are decoded in-SQL
-- into the new columns. Both default to NULL, so an existing 4-arg caller mints exactly the row it minted
-- before (display-name blob only, structured fields NULL ⇒ needs backfill).
drop function if exists public.create_person(uuid, text, boolean, text);

create or replace function public.create_person(
    p_id                      uuid,
    p_display_name_ciphertext text,              -- base64 of AES-256-GCM(display name) under the content key (decoded in-SQL)
    p_is_self                 boolean default false,
    p_age_band_ciphertext     text default null, -- base64 of AES-256-GCM(age-band label) under the SAME content key; NULL allowed (unset)
    p_first_name_ciphertext   text default null, -- base64 of AES-256-GCM(first name) under the SAME content key (0079); NULL ⇒ no structured name
    p_surname_ciphertext      text default null  -- base64 of AES-256-GCM(surname) under the SAME content key (0079); NULL ⇒ no surname (optional by design)
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'create_person: no authenticated principal';
    end if;
    if p_id is null then
        raise exception 'create_person: id must not be null (the client owns the person id)';
    end if;
    -- The display name must arrive sealed, never plaintext (unchanged from 0020). The structured fields
    -- are NOT validated as non-empty: they are optional here (a surname is required only where it is
    -- earned — a verification-required school Click, a later slice), and a caller predating 0079 passes
    -- neither. What IS invariant is that if they arrive at all, they arrive as ciphertext.
    if p_display_name_ciphertext is null or length(trim(p_display_name_ciphertext)) = 0 then
        raise exception 'create_person: display_name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Resume path: the id already exists. Only a guardian of it may "create" it again (an idempotent
    -- no-op); anyone else is rejected so a client cannot hijack another account's person id.
    if exists (select 1 from public.person p where p.id = p_id) then
        if not public.is_guardian(p_id) then
            raise exception 'create_person: id % belongs to another account', p_id;
        end if;
        return p_id;
    end if;

    -- First create: mint the person at the client-supplied id. The legacy display_name + age_band columns
    -- are pinned to NON-PII values ('Person <id-stub>' / 'unknown'); the REAL name + age band land only in
    -- the ciphertext columns, sealed under the person's content key. The structured first name + surname
    -- land in their own ciphertext columns, under that SAME key (0079).
    insert into public.person (
        id, display_name, display_name_ciphertext, is_self, age_band, age_band_ciphertext,
        first_name_ciphertext, surname_ciphertext)
    values (
        p_id,
        'Person ' || substr(replace(p_id::text, '-', ''), 1, 4),
        decode(p_display_name_ciphertext, 'base64'),
        coalesce(p_is_self, false),
        'unknown',
        decode(nullif(p_age_band_ciphertext, ''), 'base64'),
        decode(nullif(p_first_name_ciphertext, ''), 'base64'),
        decode(nullif(p_surname_ciphertext, ''), 'base64'));

    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_id, 'primary');

    return p_id;
end;
$$;

comment on function public.create_person(uuid, text, boolean, text, text, text) is
    'data-model.md §7.3 — idempotent mint of a Person at a CLIENT-SUPPLIED id plus the caller''s primary Guardianship. The display name, age band, and (0079) the STRUCTURED first name + surname all arrive as BASE64 CIPHERTEXT sealed under the person''s content key and are decoded in-SQL; the legacy display_name text column holds a non-PII ''Person <id-stub>'' placeholder. The structured params are trailing + defaulted, so a pre-0079 4-arg caller is unaffected (its row simply has NULL structured fields ⇒ needs backfill). Surname is optional (NULL is legitimate). E2EE at rest — the server stores only ciphertext.';

-- ===========================================================================
-- 3. update_person — the rename / edit / propagate / backfill write
-- ===========================================================================
--
-- THIS IS THE PROPAGATION SEAM. A guardian filling or editing a surname on the FAMILY record calls this;
-- because there is exactly one person row and every inheriting Click reads THAT row, the edit is
-- immediately what every school / peer Click sees. Nothing fans out; nothing can drift.
--
-- It is ALSO the structured-name backfill write: a client holding the content key seals first + surname
-- from its LOCAL roster (the server never ships the plaintext down) and calls this, converting a
-- pre-0079 row in place.
--
-- The signature changes, so the CURRENT 0025 overload (uuid, text, text) is dropped first. The body is
-- 0025's, unchanged, plus the two structured fields under the SAME partial-update convention: NULL (or
-- empty) leaves that field untouched.
drop function if exists public.update_person(uuid, text, text);

create or replace function public.update_person(
    p_person_id               uuid,
    p_display_name_ciphertext text default null,  -- base64; NULL = leave the display name unchanged
    p_age_band_ciphertext     text default null,  -- base64; NULL = leave the age band unchanged
    p_first_name_ciphertext   text default null,  -- base64 (0079); NULL = leave the first name unchanged
    p_surname_ciphertext      text default null   -- base64 (0079); NULL = leave the surname unchanged
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'update_person: caller is not a guardian of %', p_person_id;
    end if;

    update public.person
       set display_name_ciphertext = coalesce(
               decode(nullif(p_display_name_ciphertext, ''), 'base64'),
               display_name_ciphertext),
           age_band_ciphertext = coalesce(
               decode(nullif(p_age_band_ciphertext, ''), 'base64'),
               age_band_ciphertext),
           -- The structured pair (0079), same partial-update convention: a NULL/empty ciphertext leaves
           -- the field as it was, so a caller renaming only the display name never wipes a captured
           -- surname, and a caller filling only the surname never disturbs the first name.
           first_name_ciphertext = coalesce(
               decode(nullif(p_first_name_ciphertext, ''), 'base64'),
               first_name_ciphertext),
           surname_ciphertext = coalesce(
               decode(nullif(p_surname_ciphertext, ''), 'base64'),
               surname_ciphertext)
     where id = p_person_id;

    if not found then
        raise exception 'update_person: person % not found', p_person_id;
    end if;
end;
$$;

comment on function public.update_person(uuid, text, text, text, text) is
    'data-model.md §7.3 — renames / re-seals a guarded person''s display name, age band, and (0079) STRUCTURED first name + surname (is_guardian-gated). Every field arrives as BASE64 CIPHERTEXT sealed under the person''s content key, decoded in-SQL; a NULL ciphertext for any field leaves that field unchanged. THIS IS THE PROPAGATION SEAM for the family-captured surname: one person row is read by every inheriting Click through its `.group` wrap, so an edit on the family record IS what every school/peer Click reads — nothing fans out, nothing drifts. Doubles as the client-driven lazy backfill write for the structured name (the client seals from its LOCAL roster; the server never ships the plaintext down).';

-- ===========================================================================
-- 4. enrol_person — the FAMILY CAPTURE POINT (the atomic self-family enrol)
-- ===========================================================================
--
-- This is where a structured name is BORN. enrol_person (0036) is the one transactional self-family enrol
-- commit — the caller is simultaneously the child's guardian and the family Click's sole admin — so it is
-- exactly "captured once, at the family". The first name + surname are sealed under the SAME content key,
-- at the SAME instant, as the templates + display name + age band (client-side, CryptoCore.sealEnrolment),
-- so the audience is guaranteed identical.
--
-- The signature changes, so the CURRENT 0036 10-arg overload is dropped first. The body is 0036's,
-- unchanged, except the structured pair is written on the first-create insert and COALESCED on the resume
-- update. The coalesce on resume matters: a re-enrol / re-import carrying no structured name (an older
-- client, or a re-sync that only refreshes biometrics) must NOT wipe a surname the family already
-- captured. Fail-closed on the durable datum: absent means "unchanged", never "delete".
drop function if exists public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text);

create or replace function public.enrol_person(
    p_person_id                 uuid,
    p_display_name_ciphertext   text,                    -- base64, AES-256-GCM(display name) under the content key (0020)
    p_age_band_ciphertext       text,                    -- base64, AES-256-GCM(age-band label) under the SAME key (0025); NULL allowed (unset)
    p_is_self                   boolean,
    p_click_id                  uuid,                    -- the target (own family) Click — the enrol opts the person in here
    p_group_key_version_id      uuid,                    -- the held group-key version the group wrap is sealed under
    p_embeddings                jsonb,                   -- [{ template_index, ciphertext (base64) }, ...]
    p_vault_wrapped_content_key text,                    -- base64, content key wrapped under the owner's vault key
    p_group_wrapped_content_key text,                    -- base64, the SAME content key wrapped under the Click group key
    p_model_version             text,
    p_first_name_ciphertext     text default null,       -- base64, AES-256-GCM(first name) under the SAME content key (0079)
    p_surname_ciphertext        text default null        -- base64, AES-256-GCM(surname) under the SAME content key (0079); NULL ⇒ no surname (optional)
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id    uuid := auth.uid();
    v_elem          jsonb;
    v_template_idx  smallint;
    v_embed_count   integer := 0;
begin
    -- ----- Caller identity (§8.4) -----
    if v_account_id is null then
        raise exception 'enrol_person: no authenticated principal';
    end if;
    if p_person_id is null then
        raise exception 'enrol_person: person_id must not be null (the client owns the person id)';
    end if;
    if p_click_id is null then
        raise exception 'enrol_person: click_id must not be null';
    end if;
    if p_group_key_version_id is null then
        raise exception 'enrol_person: group_key_version_id must not be null (the group wrap names a version)';
    end if;

    -- ----- Name must arrive SEALED, never plaintext (0020 invariant) -----
    if p_display_name_ciphertext is null or length(trim(p_display_name_ciphertext)) = 0 then
        raise exception 'enrol_person: display_name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- ----- Payload shape -----
    if p_embeddings is null or jsonb_typeof(p_embeddings) <> 'array' then
        raise exception 'enrol_person: embeddings must be a jsonb array';
    end if;
    if jsonb_array_length(p_embeddings) = 0 then
        raise exception 'enrol_person: at least one embedding is required (an enrol with no face is meaningless)';
    end if;
    if p_vault_wrapped_content_key is null or length(trim(p_vault_wrapped_content_key)) = 0 then
        raise exception 'enrol_person: vault_wrapped_content_key must be non-empty';
    end if;
    if p_group_wrapped_content_key is null or length(trim(p_group_wrapped_content_key)) = 0 then
        raise exception 'enrol_person: group_wrapped_content_key must be non-empty';
    end if;

    -- ----- AUTH GATE 1: the target Click's group-key version must belong to that Click -----
    if not exists (
        select 1 from public.group_key_version gkv
        where gkv.id = p_group_key_version_id and gkv.click_id = p_click_id
    ) then
        raise exception 'enrol_person: group_key_version % does not belong to click %',
            p_group_key_version_id, p_click_id;
    end if;

    -- ----- AUTH GATE 2: the caller must ADMIN the target Click -----
    if not public.is_admin(p_click_id) then
        raise exception 'enrol_person: caller is not an admin of click % (enrol_person is the self-family path; a cross-Click opt-in goes through opt_in_person + approval)', p_click_id;
    end if;

    -- =====================================================================
    -- 1. PERSON — idempotent mint at the client-supplied id (the phone owns the id, 0013).
    -- =====================================================================
    if exists (select 1 from public.person p where p.id = p_person_id) then
        -- Resume path. Only a guardian may "re-enrol" this id (idempotent); anyone else is rejected.
        if not public.is_guardian(p_person_id) then
            raise exception 'enrol_person: person % belongs to another account', p_person_id;
        end if;
        -- Re-affirm the name/age ciphertext idempotently (a retry after a transient failure may carry a
        -- freshly re-sealed payload; replace in place, never a plaintext). is_self is left as-is on resume.
        -- The STRUCTURED pair (0079) is COALESCED, not replaced: a re-enrol / re-import that carries no
        -- structured name (an older client, or a biometrics-only re-sync) must never wipe the surname the
        -- family already captured. Absent means "unchanged", never "delete".
        update public.person
           set display_name_ciphertext = decode(p_display_name_ciphertext, 'base64'),
               age_band_ciphertext      = decode(nullif(p_age_band_ciphertext, ''), 'base64'),
               first_name_ciphertext    = coalesce(
                   decode(nullif(p_first_name_ciphertext, ''), 'base64'),
                   first_name_ciphertext),
               surname_ciphertext       = coalesce(
                   decode(nullif(p_surname_ciphertext, ''), 'base64'),
                   surname_ciphertext)
         where id = p_person_id;
    else
        -- First create: mint the person at the client-supplied id. The legacy display_name + age_band
        -- columns are pinned to NON-PII placeholders; the REAL name + age band + structured name live only
        -- in the ciphertext columns. THIS IS THE FAMILY CAPTURE: the structured name is born here and every
        -- Click the child later joins inherits THIS row.
        insert into public.person (
            id, display_name, display_name_ciphertext, is_self, age_band, age_band_ciphertext,
            first_name_ciphertext, surname_ciphertext)
        values (
            p_person_id,
            'Person ' || substr(replace(p_person_id::text, '-', ''), 1, 4),
            decode(p_display_name_ciphertext, 'base64'),
            coalesce(p_is_self, false),
            'unknown',
            decode(nullif(p_age_band_ciphertext, ''), 'base64'),
            decode(nullif(p_first_name_ciphertext, ''), 'base64'),
            decode(nullif(p_surname_ciphertext, ''), 'base64'));

        -- The caller's PRIMARY guardianship. Idempotent on (account, person).
        insert into public.guardianship (account_id, person_id, role)
        values (v_account_id, p_person_id, 'primary')
        on conflict (account_id, person_id) do nothing;
    end if;

    -- =====================================================================
    -- 2. EMBEDDINGS — every sealed template, decoded in-SQL (store_embedding 0015 pattern).
    -- =====================================================================
    for v_elem in select * from jsonb_array_elements(p_embeddings)
    loop
        v_template_idx := (v_elem ->> 'template_index')::smallint;
        if v_template_idx < 0 or v_template_idx > 63 then
            raise exception 'enrol_person: template_index must be 0..63 (got %)', v_template_idx;
        end if;
        if (v_elem ->> 'ciphertext') is null or length(v_elem ->> 'ciphertext') = 0 then
            raise exception 'enrol_person: embedding ciphertext must not be null/empty (slot %)', v_template_idx;
        end if;

        insert into public.embedding (person_id, template_index, ciphertext, model_version)
        values (p_person_id, v_template_idx, decode(v_elem ->> 'ciphertext', 'base64'), p_model_version)
        on conflict (person_id, template_index) do update
            set ciphertext    = excluded.ciphertext,
                model_version = excluded.model_version;

        v_embed_count := v_embed_count + 1;
    end loop;

    -- =====================================================================
    -- 3. VAULT CONTENT-KEY WRAP — the owner-private self-access wrap (§4.1 step 7).
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'vault_key', null, decode(p_vault_wrapped_content_key, 'base64'))
    on conflict (person_id) where (wrapped_under = 'vault_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    -- =====================================================================
    -- 4. OPT-IN — minted directly as APPROVED (the self-family case).
    -- =====================================================================
    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'approved', null)
    on conflict (person_id, click_id) do update
        set state = 'approved';

    -- =====================================================================
    -- 5. GROUP CONTENT-KEY WRAP — the SAME content key under the held Click group-key version.
    --    This is the wrap that makes INHERITANCE work: a member of any Click holding a `.group` wrap of
    --    this person's content key recovers the key and opens the SAME structured name captured here.
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'group_key', p_group_key_version_id, decode(p_group_wrapped_content_key, 'base64'))
    on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    return p_person_id;
end;
$$;

comment on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text) is
    'data-model.md §7.3/§7.5/§7.7 — ATOMIC self-family enrolment: ONE transaction inserting the person + the caller''s primary guardianship + every embedding + the vault content-key wrap + an APPROVED opt-in + the group content-key wrap. All-or-nothing, idempotent + resumable on the client-owned person id, auth-gated (guardian of the person AND admin of the target Click). THIS IS THE FAMILY CAPTURE POINT for the structured name (0079): the first name + surname arrive as BASE64 CIPHERTEXT sealed under the SAME content key, at the same instant, as the templates + display name + age band, so the audience is identical; every Click the child later joins INHERITS this one person row and never re-captures. The structured params are trailing + defaulted (a pre-0079 10-arg caller is unaffected), and on a RESUME they are COALESCED so a biometrics-only re-sync can never wipe a captured surname. E2EE/server-blind throughout.';

-- ===========================================================================
-- 5. set_my_display_name — the ACCOUNT's structured name (under the vault key)
-- ===========================================================================
--
-- The account holder's own name (0027), self-scoped, sealed under the account's VAULT key. The signature
-- changes, so the CURRENT 0027 (text) overload is dropped first. The body is 0027's, unchanged, plus the
-- structured pair under the same partial-update convention (NULL = unchanged), so an existing 1-arg caller
-- writes exactly what it wrote before.
drop function if exists public.set_my_display_name(text);

create or replace function public.set_my_display_name(
    p_name_ciphertext_b64       text,              -- base64 of AES-256-GCM(display name) under the account vault key
    p_first_name_ciphertext_b64 text default null, -- base64 of AES-256-GCM(first name) under the SAME vault key (0079); NULL = unchanged
    p_surname_ciphertext_b64    text default null  -- base64 of AES-256-GCM(surname) under the SAME vault key (0079); NULL = unchanged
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
        raise exception 'set_my_display_name: no authenticated principal';
    end if;
    if p_name_ciphertext_b64 is null or length(trim(p_name_ciphertext_b64)) = 0 then
        raise exception 'set_my_display_name: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;
    update public.account
       set display_name_ciphertext = decode(p_name_ciphertext_b64, 'base64'),
           -- The structured pair (0079), same partial-update convention: NULL leaves the field unchanged,
           -- so a pre-0079 1-arg caller never wipes a structured name a newer build captured.
           first_name_ciphertext = coalesce(
               decode(nullif(p_first_name_ciphertext_b64, ''), 'base64'),
               first_name_ciphertext),
           surname_ciphertext = coalesce(
               decode(nullif(p_surname_ciphertext_b64, ''), 'base64'),
               surname_ciphertext)
     where id = v_account_id
       and closed_at is null;
    if not found then
        raise exception 'set_my_display_name: account % not found or closed', v_account_id;
    end if;
end;
$$;

comment on function public.set_my_display_name(text, text, text) is
    'data-model.md §7.2 / §9.6 — sets the caller''s own display name and (0079) STRUCTURED first name + surname as BASE64 CIPHERTEXT, all sealed under the account VAULT key and decoded in-SQL. Self-scoped; E2EE at rest — the server stores only ciphertext. The structured params are trailing + defaulted (a pre-0079 1-arg caller is unaffected) and follow the partial-update convention (NULL = unchanged). NOTE the audience: the vault key is the SELF view, so these are NOT readable by a Click admin — the admin-visible member name is membership.member_name_ciphertext (group-key sealed, 0027), which 0079 deliberately leaves as a single blob for the school admin-match slices (#818/#819) to restructure.';

-- ===========================================================================
-- 6. READ PATHS — return the structured name as BASE64 CIPHERTEXT, never plaintext
-- ===========================================================================
--
-- Three reads carry a person's name to an entitled device, and each gains the structured pair + a derived
-- structured_name_needs_backfill flag. The flag keys on the FIRST NAME, not the surname: a NULL surname is
-- a legitimate "no surname captured" (it is optional here), whereas a NULL first name means the row has no
-- structured name at all and the owning client should seal one from its local roster. The legacy plaintext
-- name is never returned by any of them (the 0020 privacy-maximal discipline is unchanged).

-- 6a. fetch_my_persons() — the OWNER read (guardian-scoped: the caller's own people). This is the family
--     roster read: the display surface AND the backfill driver. The return type changes, so the 0025
--     function is dropped first.
drop function if exists public.fetch_my_persons();

create or replace function public.fetch_my_persons()
returns table (
    person_id                    uuid,
    display_name_ciphertext      text,                    -- base64 of the sealed display name (0020), or NULL for a legacy row
    is_self                      boolean,
    age_band_ciphertext          text,                    -- base64 of the sealed age band (0025), or NULL for a legacy row
    age_band_legacy              public.age_band,         -- OWNER-ONLY legacy plaintext enum, returned ONLY when the ciphertext is NULL
    name_needs_backfill          boolean,                 -- derived: the display name has no ciphertext yet
    age_band_needs_backfill      boolean,                 -- derived: the age band has no ciphertext yet
    first_name_ciphertext        text,                    -- base64 of the sealed FIRST NAME (0079), or NULL if no structured name yet
    surname_ciphertext           text,                    -- base64 of the sealed SURNAME (0079), or NULL (legitimately optional)
    structured_name_needs_backfill boolean                -- derived: no FIRST NAME ciphertext yet (a surname alone is optional, so it does not signal backfill)
)
language sql
stable
security definer
set search_path = ''
as $$
    select p.id                                          as person_id,
           encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
           p.is_self                                     as is_self,
           encode(p.age_band_ciphertext, 'base64')       as age_band_ciphertext,
           -- OWNER-ONLY backfill handle: the legacy plaintext enum, returned ONLY for a row that still
           -- needs backfill. This read is guardianship-gated (the caller's OWN people), so a non-entitled
           -- caller never reaches this column. NULL once the age band is sealed.
           case when p.age_band_ciphertext is null then p.age_band else null end
                                                         as age_band_legacy,
           (p.display_name_ciphertext is null)           as name_needs_backfill,
           (p.age_band_ciphertext is null)               as age_band_needs_backfill,
           encode(p.first_name_ciphertext, 'base64')     as first_name_ciphertext,
           encode(p.surname_ciphertext, 'base64')        as surname_ciphertext,
           -- Keys on the FIRST NAME only: a NULL surname is a legitimate "no surname captured" (optional
           -- until a verification-required Click earns it), so it must NOT drive a backfill.
           (p.first_name_ciphertext is null)             as structured_name_needs_backfill
      from public.guardianship g
      join public.person p on p.id = g.person_id
     where g.account_id = auth.uid()    -- the caller's OWN people only (is_guardian inlined)
     order by p.created_at;
$$;

comment on function public.fetch_my_persons() is
    'data-model.md §7.3 — guardian-scoped read of the caller''s own people (the family roster), returning the display name, age band, and (0079) the STRUCTURED first name + surname as BASE64 CIPHERTEXT (the owner decrypts all of them with the content key recovered from their vault wrap), plus the needs_backfill flags. structured_name_needs_backfill keys on the FIRST NAME only — a NULL surname is a legitimate "no surname captured" (optional until a verification-required Click earns it). For an unconverted legacy row, age_band_legacy carries the legacy plaintext enum (OWNER-ONLY, guardianship-gated). The legacy plaintext NAME is never returned (the client backfills from its local roster). E2EE at rest.';

-- 6b. list_click_recognised_people(click_id) — THE INHERITANCE READ. A member (e.g. a school admin) lists
--     the Click's APPROVED recognised people; each row carries the person's sealed name + the `.group`
--     content-key wrap the member uses to open it. This is where "captured at the family, inherited by the
--     school" becomes visible: the structured name returned here is read straight off the ONE person row
--     the family captured — the school never captured it, and a surname edited on the family record shows
--     up here on the next read with nothing to sync. The return type changes, so 0028's function is dropped.
drop function if exists public.list_click_recognised_people(uuid);

create or replace function public.list_click_recognised_people(p_click_id uuid)
returns table (
    person_id                      uuid,
    display_name_ciphertext        text,     -- base64 of AES-256-GCM(display name) under the person's content key (0020), or NULL for a legacy row
    name_needs_backfill            boolean,  -- derived: no display-name ciphertext yet
    group_key_version_id           uuid,     -- the Click group-key version the content key is wrapped under (the member holds it)
    wrapped_content_key            text,     -- base64 of the person's content key wrapped under that version (the `.group` wrap from opt-in)
    opted_in_at                    timestamptz,
    distribute                     boolean,  -- optin.distribute (0052)
    first_name_ciphertext          text,     -- base64 of the sealed FIRST NAME (0079) — INHERITED from the family capture
    surname_ciphertext             text,     -- base64 of the sealed SURNAME (0079) — INHERITED; NULL is legitimately "no surname"
    structured_name_needs_backfill boolean   -- derived: no FIRST NAME ciphertext yet (the guardian must fill it on the FAMILY record)
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'list_click_recognised_people: caller is not a member of %', p_click_id;
    end if;

    return query
        select distinct on (o.person_id)
               o.person_id                                   as person_id,
               encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
               (p.display_name_ciphertext is null)           as name_needs_backfill,
               ckw.group_key_version_id                      as group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')     as wrapped_content_key,
               o.opted_in_at                                 as opted_in_at,
               o.distribute                                  as distribute,
               -- INHERITED, not copied: these come off the SAME person row the family captured. The member
               -- opens them with the content key recovered from the `.group` wrap above — exactly the
               -- audience already entitled to recognise the person. A fill/edit on the family record needs
               -- no sync to appear here; there is only ever one row.
               encode(p.first_name_ciphertext, 'base64')     as first_name_ciphertext,
               encode(p.surname_ciphertext, 'base64')        as surname_ciphertext,
               (p.first_name_ciphertext is null)             as structured_name_needs_backfill
          from public.optin o
          join public.person p
            on p.id = o.person_id
          left join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'approved'
         -- DISTINCT ON needs person_id leading the sort; prefer the NEWEST group-key version's wrap so the
         -- returned wrap matches the latest roster.
         order by o.person_id, ckw.group_key_version_id desc nulls last;
end;
$$;

comment on function public.list_click_recognised_people(uuid) is
    'data-model.md §7.5/§7.9 — lists a Click''s APPROVED recognised PEOPLE (the opted-in persons, distinct from members/accounts); is_member-gated. Each person''s display name and (0079) STRUCTURED first name + surname are returned as BASE64 CIPHERTEXT with the person''s `.group` content-key wrap + version alongside, so a member (holding that group key) recovers the content key and opens the names on-device. THE INHERITANCE READ: the structured name is read straight off the ONE person row captured at the FAMILY — the school never captures it, and a surname filled/edited on the family record appears here on the next read with nothing to sync (one row, no copies). structured_name_needs_backfill keys on the first name; a NULL surname is a legitimate "no surname captured", and only the GUARDIAN can fill it (on the family record). The server never returns a readable name.';

-- 6c. list_my_people_click_exposure() — the OWNER's exposure read: their guarded people mapped to the REAL
--     (non-family) Clicks those people are opted into. It is the guardian-side view of the same inheritance
--     (my child, and the Clicks that now recognise them), so it carries the structured pair too. The return
--     type changes, so the CURRENT (0024) function is dropped first.
--
--     NB — the base here is 0024, NOT 0023: 0024 closed a real leak by replacing `c.name` with a DERIVED
--     non-PII 'Click <id-stub>'. The caller guards a person opted into the Click but is NOT necessarily a
--     MEMBER of it, so they are not entitled to the Click's real name; a legacy Click still holds its real
--     plaintext in c.name, so selecting that column here would hand it to a non-member and re-open exactly
--     the hole 0024 fixed. The derived stub below is preserved verbatim from 0024.
drop function if exists public.list_my_people_click_exposure();

create or replace function public.list_my_people_click_exposure()
returns table (
    person_id                      uuid,
    person_name_ciphertext         text,     -- base64 of the sealed person display name (0020), or NULL for a legacy row
    name_needs_backfill            boolean,  -- derived: person display name has no ciphertext yet
    click_id                       uuid,
    click_name_placeholder         text,     -- DERIVED non-PII 'Click <id-stub>' (NEVER c.name — the caller may not be a member; 0024)
    click_name_ciphertext          text,     -- base64 of the sealed Click name (0023), or NULL; decryptable ONLY by a member
    click_name_needs_backfill      boolean,  -- derived: Click name has no ciphertext yet
    click_category                 public.click_category,
    optin_state                    public.optin_state,
    i_admin                        boolean,
    first_name_ciphertext          text,     -- base64 of the sealed FIRST NAME (0079)
    surname_ciphertext             text,     -- base64 of the sealed SURNAME (0079); NULL is legitimately "no surname"
    structured_name_needs_backfill boolean   -- derived: no FIRST NAME ciphertext yet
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
           -- DERIVED stub, preserved verbatim from 0024 — never c.name (see the note above).
           'Click ' || substr(replace(c.id::text, '-', ''), 1, 4) as click_name_placeholder,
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
           )                                             as i_admin,
           -- The same family-captured pair, seen from the guardian's side. This read is guardianship-gated
           -- (the caller's OWN people), so the caller holds the content key and decrypts client-side.
           encode(p.first_name_ciphertext, 'base64')     as first_name_ciphertext,
           encode(p.surname_ciphertext, 'base64')        as surname_ciphertext,
           (p.first_name_ciphertext is null)             as structured_name_needs_backfill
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
    'data-model.md §7.5 — maps the caller''s guarded people to the REAL (non-family) Clicks they''re opted into, with the caller''s admin role per Click. Guardianship-gated; family Clicks excluded. The PERSON display name (0020) and (0079) the STRUCTURED first name + surname are returned as base64 ciphertext (decrypted client-side — the caller guards the person, so holds the content key). The CLICK name placeholder is a DERIVED non-PII ''Click <id-stub>'' (NEVER c.name — the caller may not be a MEMBER of a Click their child is opted into; migration 0024''s leak fix, preserved here) plus the Click name ciphertext (0023), decryptable only by a member. The guardian-side view of the same family-captured, inherited name.';

-- ===========================================================================
-- 7. EXECUTE grants — authenticated only; revoke public + anon (match 0006/0020/0025/0027 style).
--    Each grant names the NEW signature; the old signatures no longer exist (dropped above).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, text, text, text)  from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, text, text, text)   to authenticated;

revoke execute on function public.update_person(uuid, text, text, text, text)           from public, anon;
grant  execute on function public.update_person(uuid, text, text, text, text)            to authenticated;

revoke execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text) from public, anon;
grant  execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text)  to authenticated;

revoke execute on function public.set_my_display_name(text, text, text)                 from public, anon;
grant  execute on function public.set_my_display_name(text, text, text)                  to authenticated;

revoke execute on function public.fetch_my_persons()                                    from public, anon;
grant  execute on function public.fetch_my_persons()                                     to authenticated;

revoke execute on function public.list_click_recognised_people(uuid)                    from public, anon;
grant  execute on function public.list_click_recognised_people(uuid)                     to authenticated;

revoke execute on function public.list_my_people_click_exposure()                       from public, anon;
grant  execute on function public.list_my_people_click_exposure()                        to authenticated;
