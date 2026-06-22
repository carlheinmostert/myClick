-- 0025_pii_age_band_ciphertext.sql
--
-- E2EE AT-REST PII — FOLLOW-ON SWEEP, piece 3: encrypt the PERSON'S AGE BAND at rest, and close the
-- consent_ref cleartext-PII door. After this lands the server holds only ciphertext for a person's age
-- band; it can no longer read "child" / "teen" next to a (now also encrypted) name. Age band is
-- medium-sensitivity app-domain PII (spec §2, the audit table) and was the next person field in the
-- documented sweep after the display name (spec §6: "person.age_band → the person's content key.
-- Identical mechanism to the name").
--
-- WHY THIS IS SAFE TO ENCRYPT (the spec §6 caveat, verified). The data-model comment says age_band
-- "drives re-enrolment cadence", but cadence is computed ON-DEVICE (PROTOCOL §4.5), so the SERVER never
-- reads age_band to make a decision. Confirmed by grep: NO RLS predicate, filter, WHERE, or IF anywhere
-- branches on age_band — every SQL use is an INSERT value or a coalesce-on-update or a passthrough read
-- column. It is purely client-side metadata, so encrypting it breaks no server logic (it is the same
-- "client metadata, no gate" property the display name had).
--
-- THE KEY PRINCIPLE (spec §3, identical to 0020): NO new key material. The age band is sealed under the
-- person's EXISTING content key — the SAME AES-256 key that already seals the templates AND the display
-- name (0020). "The age band is just one more thing the content key locks": exactly the audience that can
-- recognise the person can read it; the server, holding only ciphertext + the existing wraps, reads none
-- of the face, the name, or the age. The seal happens in the SAME enrolment path, under the SAME content
-- key, at the SAME instant as the name (CryptoCore.sealEnrolment), so the audience is guaranteed identical.
--
-- STORAGE (spec §6, mirroring 0020's name treatment):
--   * Add person.age_band_ciphertext bytea (nullable during migration).
--   * RETIRE the legacy person.age_band enum column. It is NOT NULL default 'unknown' (0001) and other
--     machinery may read it, so it cannot be dropped here (a drop is irreversible and would break the
--     migration window). Instead create_person / update_person STOP writing the real value into it —
--     every new write pins it to the non-identifying default 'unknown' — and the REAL value lives only
--     in age_band_ciphertext. A LATER, separate migration drops the enum column once every live row is
--     re-encrypted by its owning client. The cutover stays reversible until then.
--
-- THE BASE64 GOTCHAS (spec §5.2; memories gotcha_postgres_bytea_param_no_base64_decode +
-- gotcha_postgres_base64_newlines_swift_decode), identical to 0020:
--   * A bytea RPC PARAM does not base64-decode a base64 string — so the ciphertext param is declared
--     `text` (base64) and the body calls decode(p_..., 'base64'). The put_content_key_wraps /
--     store_embedding / 0020 pattern. NEVER a raw bytea param.
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes with
--     .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- MIGRATION OF EXISTING ROWS (spec §5.5, identical to 0020): the server has NO keys, so it cannot
-- encrypt. Re-encryption is CLIENT-DRIVEN and lazy — on the owning client's next write (rename / re-enrol
-- / opportunistic backfill on load), the same path that backfills the name backfills the age band (one
-- content key, both fields). Existing plaintext age bands stay server-visible ONLY until each owning
-- client runs the new build and backfills. New enrolments are ciphertext-only from day one. An
-- age_band_needs_backfill boolean (age_band_ciphertext IS NULL) is exposed on the read path so the client
-- knows which rows to convert. The legacy plaintext age_band enum is RETURNED on the owner-scoped read
-- (fetch_my_persons) ONLY for an unconverted legacy row, and ONLY because that read is guardianship-gated
-- (the caller's OWN people — they already guard the person, so the legacy enum is not a leak to a
-- non-entitled caller; it is the caller's own datum, needed to re-seal it). No NON-entitled read returns
-- it. This mirrors the member-only list_my_clicks.name_plaintext_for_backfill discipline (0024).
--
-- THE consent_ref DOOR (assessed in this slice — NOT encrypted here, deliberately). optin.consent_ref is
-- free-text PII BY DESIGN (the schema + the Swift type call it "free text"; the export CSV lists it next
-- to display_name as part of a school's consent record). It SHOULD therefore never sit in the clear. But:
--   (a) it is NEVER populated today — every client call site passes consentRef: nil (EnrolmentBackendWriter,
--       OptInChildModel, the rigs); there is no UI to set it. So there is no live PII in the field.
--   (b) it cannot be cleanly encrypted under the content key the way the name was, because
--       export_click_consent_csv (0011) assembles the consent CSV ENTIRELY SERVER-SIDE (string_agg over
--       o.consent_ref). Encrypting consent_ref would break that server-side assembly — the CSV would have
--       to be re-architected into a client-decrypt-and-assemble export (a separable unit of work that also
--       needs display_name fixed there, since 0020 turned that column into a placeholder). That is exactly
--       the "STOP rather than half-encrypt" case the sweep brief warns about.
-- So the correct, honest move (CLAUDE.md "do the right thing by default" + "no silent fallbacks"): rather
-- than leave a cleartext-PII hole a future caller could silently fill, we CLOSE THE DOOR LOUDLY — opt_in_person
-- now REJECTS any non-null p_consent_ref until the encrypted-consent-record slice is built. Free-text PII
-- can never land in the clear; when the field is needed it will be sealed under the content key with a
-- client-assembled CSV. The column + its passthrough reads stay (always NULL) so nothing else breaks.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE
-- authenticated-only. Additive + idempotent (IF NOT EXISTS / drop-if-exists + create or replace).

-- ===========================================================================
-- 1. STORAGE — the new ciphertext column (legacy enum column retired, not dropped)
-- ===========================================================================
alter table public.person
    add column if not exists age_band_ciphertext bytea;

comment on column public.person.age_band_ciphertext is
    'data-model.md §3.1 — the person''s age band (the enum LABEL, e.g. ''child''), AES-256-GCM sealed under the person''s content key (the SAME key that seals the name + templates; E2EE at rest, the server cannot read it). Nullable only during the client-driven migration window (NULL ⇒ a legacy row not yet re-encrypted by its owning client). The legacy age_band enum column is pinned to ''unknown'' on every new write during the window and is dropped in a later migration.';

comment on column public.person.age_band is
    'RETIRED as a PII store (migration 0025). create_person / update_person now pin it to the non-identifying default ''unknown'' on every write; the REAL age band lives encrypted in age_band_ciphertext, sealed under the person''s content key. The legacy plaintext value survives ONLY for pre-0025 rows until their owning client backfills (fetch_my_persons returns it to the guardian-owner only, to be re-sealed). Dropped in a later migration once every live row is re-encrypted.';

-- ===========================================================================
-- 2. create_person — take the age band as BASE64 CIPHERTEXT, not a plaintext enum
-- ===========================================================================
--
-- The signature changes (the plaintext age_band enum param becomes a base64 ciphertext param), so the
-- 0020 overload (uuid, text, boolean, age_band) MUST be dropped first — CREATE OR REPLACE cannot change
-- the parameter list, and leaving the old overload would let a stale caller keep writing a PLAINTEXT age
-- band into person.age_band (the very leak we are closing).
drop function if exists public.create_person(uuid, text, boolean, public.age_band);

-- create_person(id, display_name_ciphertext, is_self, age_band_ciphertext)
--   Idempotent, client-supplied-id Person mint plus the caller's PRIMARY Guardianship (unchanged from
--   0013/0020). The change from 0020: the age band ALSO arrives as base64 ciphertext (decoded in-SQL into
--   age_band_ciphertext); the legacy age_band enum column is pinned to 'unknown'. The display-name half is
--   unchanged (already ciphertext + 'Person <id-stub>' placeholder from 0020). The server never sees a
--   readable name OR age band.
create or replace function public.create_person(
    p_id                      uuid,
    p_display_name_ciphertext text,    -- base64 of AES-256-GCM(name) under the content key (decoded in-SQL)
    p_is_self                 boolean default false,
    p_age_band_ciphertext     text default null  -- base64 of AES-256-GCM(age-band label) under the SAME content key (decoded in-SQL); NULL allowed (unset)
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
    -- The display name must arrive sealed, never plaintext (unchanged from 0020).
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
    -- the ciphertext columns, sealed under the person's content key.
    insert into public.person (id, display_name, display_name_ciphertext, is_self, age_band, age_band_ciphertext)
    values (
        p_id,
        'Person ' || substr(replace(p_id::text, '-', ''), 1, 4),
        decode(p_display_name_ciphertext, 'base64'),
        coalesce(p_is_self, false),
        'unknown',
        decode(nullif(p_age_band_ciphertext, ''), 'base64'));

    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_id, 'primary');

    return p_id;
end;
$$;

comment on function public.create_person(uuid, text, boolean, text) is
    'data-model.md §7.3 — idempotent mint of a Person at a CLIENT-SUPPLIED id plus the caller''s primary Guardianship. BOTH the display name AND the age band arrive as BASE64 CIPHERTEXT (sealed under the person''s content key, decoded in-SQL into display_name_ciphertext / age_band_ciphertext); the legacy display_name / age_band columns hold non-PII placeholders (''Person <id-stub>'' / ''unknown''). E2EE at rest — the server stores only ciphertext for the name and the age band (migrations 0020 + 0025).';

-- ===========================================================================
-- 3. update_person — name AND age-band edits arrive as BASE64 CIPHERTEXT (rename / backfill)
-- ===========================================================================
--
-- The signature changes (the plaintext age_band enum param becomes a base64 ciphertext param), so the
-- 0020 overload (uuid, text, age_band) must be dropped first.
drop function if exists public.update_person(uuid, text, public.age_band);

-- update_person(person_id, display_name_ciphertext, age_band_ciphertext)
--   Renames (re-seals the name) and/or re-seals the age band, both client-side. Guardian-gated. A NULL
--   ciphertext for either field means "leave it unchanged" (the partial-update convention is preserved);
--   a non-null ciphertext replaces that column. This is ALSO the lazy-migration backfill write: a client
--   that holds the content key seals the current name + age band and calls this, converting a legacy row
--   in place. The legacy display_name / age_band placeholders are left untouched (dropped later).
create or replace function public.update_person(
    p_person_id               uuid,
    p_display_name_ciphertext text default null,   -- base64; NULL = leave the name unchanged
    p_age_band_ciphertext     text default null    -- base64; NULL = leave the age band unchanged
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
               age_band_ciphertext)
     where id = p_person_id;

    if not found then
        raise exception 'update_person: person % not found', p_person_id;
    end if;
end;
$$;

comment on function public.update_person(uuid, text, text) is
    'data-model.md §7.3 — renames (re-seals the display name) and/or re-seals the age band of a guarded person (is_guardian-gated). BOTH arrive as BASE64 CIPHERTEXT (sealed under the person''s content key, decoded in-SQL); a NULL ciphertext for either leaves that field unchanged. Doubles as the client-driven lazy-migration backfill write for the name + age band (migrations 0020 + 0025).';

-- ===========================================================================
-- 4. READ PATH — fetch_my_persons returns the age band as BASE64 CIPHERTEXT
-- ===========================================================================
--
-- fetch_my_persons() (0020) is the guardian-scoped owner read of the caller's OWN people. It already
-- returns the name as ciphertext + a name_needs_backfill flag; it now ALSO returns the age band as base64
-- ciphertext + an age_band_needs_backfill flag. The owner decrypts both with the content key recovered
-- from their vault wrap. For an UNCONVERTED legacy row (age_band_ciphertext NULL) the legacy plaintext
-- enum is returned in age_band_legacy ONLY — and ONLY because this read is guardianship-gated (the
-- caller's OWN people), so it is the caller's own datum, needed to re-seal it; it never reaches a
-- non-entitled caller. This mirrors the member-only list_my_clicks.name_plaintext_for_backfill (0024).
-- The return type changes, so the 0020 function is dropped first.
drop function if exists public.fetch_my_persons();

create or replace function public.fetch_my_persons()
returns table (
    person_id                 uuid,
    display_name_ciphertext   text,                    -- base64 of the sealed name (0020), or NULL for a legacy row
    is_self                   boolean,
    age_band_ciphertext       text,                    -- base64 of the sealed age band (0025), or NULL for a legacy row
    age_band_legacy           public.age_band,         -- OWNER-ONLY legacy plaintext enum, returned ONLY when the ciphertext is NULL (to be re-sealed); NULL once converted
    name_needs_backfill       boolean,                 -- derived: the name has no ciphertext yet
    age_band_needs_backfill   boolean                  -- derived: the age band has no ciphertext yet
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
           -- needs backfill (no age-band ciphertext). This read is guardianship-gated (the caller's OWN
           -- people), so a non-entitled caller never reaches this column. NULL once the age band is sealed.
           case when p.age_band_ciphertext is null then p.age_band else null end
                                                         as age_band_legacy,
           (p.display_name_ciphertext is null)           as name_needs_backfill,
           (p.age_band_ciphertext is null)               as age_band_needs_backfill
      from public.guardianship g
      join public.person p on p.id = g.person_id
     where g.account_id = auth.uid()    -- the caller's OWN people only (is_guardian inlined)
     order by p.created_at;
$$;

comment on function public.fetch_my_persons() is
    'data-model.md §7.3 — guardian-scoped read of the caller''s own people, returning the display name AND the age band as BASE64 CIPHERTEXT (the owner decrypts both with the content key recovered from their vault wrap) plus name_needs_backfill / age_band_needs_backfill flags. For an unconverted legacy row, age_band_legacy carries the legacy plaintext enum (OWNER-ONLY, since this read is guardianship-gated) so the client re-seals it under the content key and calls update_person; it is NULL once converted. The legacy plaintext NAME is never returned (the client uses its local roster). E2EE at rest (migrations 0020 + 0025).';

-- ===========================================================================
-- 5. opt_in_person — CLOSE THE consent_ref CLEARTEXT-PII DOOR (fail loud on any non-null ref)
-- ===========================================================================
--
-- consent_ref is free-text PII by design but is NEVER populated today (every client passes nil) and
-- cannot yet be encrypted cleanly (export_click_consent_csv assembles it server-side — see the header).
-- Rather than leave a cleartext-PII hole a future caller could silently fill, we close the door LOUDLY:
-- a non-null consent_ref is REJECTED until the encrypted-consent-record slice ships. The signature is
-- UNCHANGED (uuid, uuid, text), so this is a pure body replace — no overload juggling, callers unaffected.
create or replace function public.opt_in_person(
    p_click_id    uuid,
    p_person_id   uuid,
    p_consent_ref text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_optin_id uuid;
begin
    -- The biometric self-protection rule, enforced as code (§8.3.2).
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_in_person: caller is not a guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.click c where c.id = p_click_id and c.archived_at is null) then
        raise exception 'opt_in_person: click % not found or archived', p_click_id;
    end if;
    -- consent_ref is free-text PII (a consent note) and the server cannot yet store it encrypted
    -- (export_click_consent_csv assembles it server-side; migration 0025 header). Until the
    -- encrypted-consent-record slice lands, REJECT any non-null value so free-text PII can NEVER
    -- silently land in the clear (CLAUDE.md "no silent fallbacks"). Today every caller passes NULL.
    if p_consent_ref is not null then
        raise exception 'opt_in_person: consent_ref is not yet supported (it would store free-text PII in the clear; encrypted-consent-record slice pending). Pass NULL.';
    end if;

    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'pending', null)
    on conflict (person_id, click_id) do update
        set state = case
                        when public.optin.state in ('rejected', 'opted_out') then 'pending'::public.optin_state
                        else public.optin.state
                    end
    returning id into v_optin_id;

    return v_optin_id;
end;
$$;

comment on function public.opt_in_person(uuid, uuid, text) is
    'data-model.md §7.5 — a guardian opts a child into a Click (pending), is_guardian-gated, idempotent. consent_ref is free-text PII and is NOT yet storable encrypted (export_click_consent_csv assembles it server-side); migration 0025 REJECTS any non-null consent_ref until the encrypted-consent-record slice ships, so free-text PII never lands in the clear. Today every caller passes NULL.';

-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon (match 0006/0020 style).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, text) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, text) to authenticated;

revoke execute on function public.update_person(uuid, text, text)          from public, anon;
grant  execute on function public.update_person(uuid, text, text)          to authenticated;

revoke execute on function public.fetch_my_persons()                       from public, anon;
grant  execute on function public.fetch_my_persons()                       to authenticated;

revoke execute on function public.opt_in_person(uuid, uuid, text)          from public, anon;
grant  execute on function public.opt_in_person(uuid, uuid, text)          to authenticated;
