-- 0020_pii_name_ciphertext.sql
--
-- E2EE AT-REST PII — NAMES FIRST. Closes the one hole in the privacy story where
-- a class of app-domain PII still reached the server in the clear: the display
-- name of an enrolled person (most sensitively, a child's name). After this
-- lands the server holds ONLY ciphertext for the name; it can read neither the
-- face (already E2EE) nor the name.
--
-- Design authority: docs/superpowers/specs/2026-06-20-encrypt-pii-at-rest-design.md
-- (approved). PROTOCOL.md deltas live in the separate public repo and are proposed
-- by the spec, not edited here; data-model.md §3.1/§4/§7.3/§8/§9 deltas land with
-- this slice (docs direct to main). Scope is NAMES ONLY — age_band, click.name,
-- premises.*, optin.consent_ref are an explicit, documented FOLLOW-ON sweep (spec
-- §6), not this build.
--
-- THE KEY PRINCIPLE (spec §3): NO new key material. The name is sealed under the
-- person's EXISTING content key (the AES-256 key that already encrypts their
-- template set, wrapped under the owner's vault key AND each Click group key).
-- Exactly the audience that can already recognise the person can read their name;
-- nobody else; the server, holding only ciphertext + the existing wraps, reads
-- neither. "The name is just another thing the content key locks."
--
-- STORAGE (spec §5.1):
--   * Add person.display_name_ciphertext bytea (nullable during migration).
--   * RETIRE the legacy person.display_name text column to a NON-PII placeholder
--     ('Person <first-4-of-id>'), but DO NOT drop it here — a drop is irreversible
--     and would break the migration window. A LATER, separate migration drops it
--     once every live row has been re-encrypted by its owning client. The cutover
--     stays reversible until then.
--
-- THE BASE64 GOTCHAS (spec §5.2; memories gotcha_postgres_bytea_param_no_base64_decode
-- + gotcha_postgres_base64_newlines_swift_decode):
--   * A bytea RPC PARAM does not base64-decode a base64 string — it stores the
--     base64 string's bytes literally (double-encode). So the ciphertext param is
--     declared `text` (base64) and the body calls decode(p_..., 'base64'). This is
--     the established put_content_key_wraps / store_embedding pattern (0009/0015).
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift
--     client decodes with .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- MIGRATION OF EXISTING ROWS (spec §5.5): the server has NO keys, so it cannot
-- encrypt. Re-encryption is CLIENT-DRIVEN and lazy — on the owning client's next
-- write (rename / re-enrol / opportunistic backfill on roster decrypt). Existing
-- plaintext names stay server-visible ONLY until each owning client runs the new
-- build and backfills. New enrolments are ciphertext-only from day one. A
-- name_needs_backfill boolean (display_name_ciphertext IS NULL) is exposed on the
-- read path so the client knows which rows to convert WITHOUT shipping the legacy
-- plaintext down (privacy-maximal: the legacy plaintext is NEVER returned over the
-- wire — the client backfills from its own local roster, the source of truth for
-- names on the enrolling device).
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path,
-- schema-qualified identifiers, EXECUTE authenticated-only (revoke public + anon).
-- Additive + idempotent (IF NOT EXISTS / drop-if-exists + create or replace), so
-- re-applying over objects built piecemeal on the staging branch is a no-op.

-- ===========================================================================
-- 1. STORAGE — the new ciphertext column (legacy text column retired, not dropped)
-- ===========================================================================

-- The real name now lives ONLY here, sealed under the person's content key. Nullable
-- during the migration window: pre-existing rows start NULL and are backfilled by
-- their owning client; new enrolments write it from day one. The legacy display_name
-- text column survives (NOT dropped here) holding a non-PII placeholder, so the
-- cutover is reversible until a later drop-only migration.
alter table public.person
    add column if not exists display_name_ciphertext bytea;

comment on column public.person.display_name_ciphertext is
    'data-model.md §3.1 — the person''s display name, AES-256-GCM sealed under the person''s content key (E2EE at rest; the server cannot read it). Nullable only during the client-driven migration window (NULL ⇒ a legacy row not yet re-encrypted by its owning client). The legacy display_name text column is a non-PII placeholder during the window and is dropped in a later migration.';

comment on column public.person.display_name is
    'RETIRED as a PII store (migration 0020). Holds a non-identifying placeholder (''Person <id-stub>'', derivable from the already-visible person.id) so the NOT NULL contract and any text-name machinery still hold; the REAL name lives encrypted in display_name_ciphertext. Dropped in a later migration once every live row is re-encrypted.';

-- ===========================================================================
-- 2. create_person — take the name as BASE64 CIPHERTEXT, not plaintext
-- ===========================================================================
--
-- The signature changes (the plaintext name param becomes a base64 ciphertext
-- param), so the old (uuid, text, boolean, age_band) overload MUST be dropped
-- first — CREATE OR REPLACE cannot change the parameter list, and leaving the old
-- overload in place would let a stale caller keep writing PLAINTEXT names into
-- display_name (the very leak we are closing).
drop function if exists public.create_person(uuid, text, boolean, public.age_band);

-- create_person(id, display_name_ciphertext, is_self, age_band)
--   Idempotent, client-supplied-id Person mint plus the caller's PRIMARY
--   Guardianship (unchanged from 0013). The ONLY change: the name arrives as
--   base64 ciphertext (decoded in-SQL into display_name_ciphertext); the legacy
--   display_name text column is set to a NON-PII placeholder derived from the
--   client-supplied id. The server never sees a readable name.
create or replace function public.create_person(
    p_id                     uuid,
    p_display_name_ciphertext text,    -- base64 of AES-256-GCM(name) under the content key (decoded in-SQL)
    p_is_self                boolean default false,
    p_age_band               public.age_band default 'unknown'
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
    -- Validation moves from the (now-absent) plaintext name to the CIPHERTEXT: a
    -- person must arrive with a sealed name, never a plaintext one.
    if p_display_name_ciphertext is null or length(trim(p_display_name_ciphertext)) = 0 then
        raise exception 'create_person: display_name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Resume path: the id already exists. Only a guardian of it may "create" it
    -- again (an idempotent no-op); anyone else is rejected so a client cannot
    -- hijack another account's person id.
    if exists (select 1 from public.person p where p.id = p_id) then
        if not public.is_guardian(p_id) then
            raise exception 'create_person: id % belongs to another account', p_id;
        end if;
        return p_id;
    end if;

    -- First create: mint the person at the client-supplied id. The legacy
    -- display_name text column gets a NON-PII placeholder ('Person <first-4-of-id>',
    -- matching the app's 'Member XXXX' house style) — it carries ZERO PII (it is
    -- derivable from the already-visible person.id) and satisfies the NOT NULL +
    -- non-empty contract. The REAL name lands only in display_name_ciphertext.
    insert into public.person (id, display_name, display_name_ciphertext, is_self, age_band)
    values (
        p_id,
        'Person ' || substr(replace(p_id::text, '-', ''), 1, 4),
        decode(p_display_name_ciphertext, 'base64'),
        coalesce(p_is_self, false),
        coalesce(p_age_band, 'unknown'));

    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_id, 'primary');

    return p_id;
end;
$$;

comment on function public.create_person(uuid, text, boolean, public.age_band) is
    'data-model.md §7.3 — idempotent mint of a Person at a CLIENT-SUPPLIED id plus the caller''s primary Guardianship. The display name arrives as BASE64 CIPHERTEXT (sealed under the person''s content key, decoded in-SQL into display_name_ciphertext); the legacy display_name text column holds a non-PII ''Person <id-stub>'' placeholder. E2EE at rest — the server stores only the name ciphertext (migration 0020).';

-- ===========================================================================
-- 3. update_person — name edits arrive as BASE64 CIPHERTEXT (rename / backfill)
-- ===========================================================================
--
-- The signature changes (plaintext name param → base64 ciphertext param), so the
-- old (uuid, text, age_band) overload must be dropped first.
drop function if exists public.update_person(uuid, text, public.age_band);

-- update_person(person_id, display_name_ciphertext, age_band)
--   Renames (re-seals the name client-side) or updates age band. Guardian-gated.
--   NULL ciphertext still means "leave the name unchanged" (the partial-update
--   convention is preserved); a non-null ciphertext replaces display_name_ciphertext.
--   This is ALSO the lazy-migration backfill write: a client that holds the content
--   key seals the current name and calls this, converting a legacy row in place. The
--   legacy display_name text placeholder is left untouched (dropped later).
create or replace function public.update_person(
    p_person_id              uuid,
    p_display_name_ciphertext text default null,   -- base64; NULL = leave the name unchanged
    p_age_band               public.age_band default null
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
           age_band = coalesce(p_age_band, age_band)
     where id = p_person_id;

    if not found then
        raise exception 'update_person: person % not found', p_person_id;
    end if;
end;
$$;

comment on function public.update_person(uuid, text, public.age_band) is
    'data-model.md §7.3 — renames (re-seals the display name) / updates age band of a guarded person (is_guardian-gated). The name arrives as BASE64 CIPHERTEXT (sealed under the person''s content key, decoded in-SQL); NULL ciphertext leaves the name unchanged. Doubles as the client-driven lazy-migration backfill write (migration 0020).';

-- ===========================================================================
-- 4. READ PATH — return the name as BASE64 CIPHERTEXT, never plaintext
-- ===========================================================================
--
-- 4a. fetch_my_persons() — a guardian-scoped read of the caller's OWN people that
--     returns the name as base64 ciphertext (the owner decrypts with the content
--     key recovered from their vault wrap) plus a name_needs_backfill flag (derived,
--     not PII). This is the owner-side people-list read the design names (spec §5.2 /
--     §8 open-question: the owner's people card is guardian-gated, not roster-scoped,
--     so it needs its own read rather than riding a Click roster). The legacy
--     plaintext is NEVER returned — privacy-maximal; the client backfills NULL-
--     ciphertext rows from its own local roster.
create or replace function public.fetch_my_persons()
returns table (
    person_id               uuid,
    display_name_ciphertext text,     -- base64 of the sealed name, or NULL for an unconverted legacy row
    is_self                 boolean,
    age_band                public.age_band,
    name_needs_backfill     boolean   -- derived: the row has no ciphertext yet (legacy; needs client backfill)
)
language sql
stable
security definer
set search_path = ''
as $$
    select p.id                                          as person_id,
           encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
           p.is_self,
           p.age_band,
           (p.display_name_ciphertext is null)           as name_needs_backfill
      from public.guardianship g
      join public.person p on p.id = g.person_id
     where g.account_id = auth.uid()    -- the caller's OWN people only (is_guardian inlined)
     order by p.created_at;
$$;

comment on function public.fetch_my_persons() is
    'data-model.md §7.3 — guardian-scoped read of the caller''s own people, returning the display name as BASE64 CIPHERTEXT (the owner decrypts with the content key recovered from their vault wrap) plus a name_needs_backfill flag. The legacy plaintext name is NEVER returned over the wire (privacy-maximal; the client backfills NULL-ciphertext rows from its local roster). E2EE at rest (migration 0020).';

-- 4b. list_my_people_click_exposure() — the existing exposure read (0019) returned
--     p.display_name as PLAINTEXT person_name. Under E2EE-at-rest that becomes the
--     base64 ciphertext, decrypted client-side (the read is guardianship-gated — the
--     caller's OWN people — so they hold the content key and CAN decrypt). The column
--     is renamed person_name -> person_name_ciphertext to make the shape explicit and
--     a name_needs_backfill flag is added so the exposure surface can fall back to the
--     local roster name for an unconverted legacy row. Everything else is unchanged.
--     The return type changes, so the old function must be dropped first.
drop function if exists public.list_my_people_click_exposure();

create or replace function public.list_my_people_click_exposure()
returns table (
    person_id                 uuid,
    person_name_ciphertext    text,     -- base64 of the sealed name, or NULL for an unconverted legacy row
    name_needs_backfill       boolean,  -- derived: no ciphertext yet (client falls back to its local roster name)
    click_id                  uuid,
    click_name                text,     -- click.name stays PLAINTEXT until the follow-on sweep (spec §6)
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
           c.name                                        as click_name,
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
    'data-model.md §7.5 — maps the caller''s guarded people to the REAL (non-family) Clicks they''re opted into (state pending/approved), with the caller''s admin role per Click. Guardianship-gated; family Clicks excluded. The person name is returned as BASE64 CIPHERTEXT (decrypted client-side; the caller guards the person so holds the content key) with a name_needs_backfill flag (migration 0020); click.name stays plaintext until the follow-on sweep.';

-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, public.age_band) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, public.age_band) to authenticated;

revoke execute on function public.update_person(uuid, text, public.age_band)          from public, anon;
grant  execute on function public.update_person(uuid, text, public.age_band)          to authenticated;

revoke execute on function public.fetch_my_persons()                                  from public, anon;
grant  execute on function public.fetch_my_persons()                                  to authenticated;

revoke execute on function public.list_my_people_click_exposure()                     from public, anon;
grant  execute on function public.list_my_people_click_exposure()                     to authenticated;
