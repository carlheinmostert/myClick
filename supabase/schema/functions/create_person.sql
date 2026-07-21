-- public.create_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 5 time(s) across 0006_accounts_persons.sql, 0013_create_person_idempotent.sql, 0020_pii_name_ciphertext.sql, 0025_pii_age_band_ciphertext.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.create_person(text, boolean, public.age_band) from public, anon;
grant execute on function public.create_person(text, boolean, public.age_band) to authenticated;
-- ---------------------------------------------------------------------------
-- EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ---------------------------------------------------------------------------
revoke execute on function public.create_person(uuid, text, boolean, public.age_band) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, public.age_band) to authenticated;
-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, public.age_band) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, public.age_band) to authenticated;
-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon (match 0006/0020 style).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, text) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, text) to authenticated;
-- ===========================================================================
-- 7. EXECUTE grants — authenticated only; revoke public + anon (match 0006/0020/0025/0027 style).
--    Each grant names the NEW signature; the old signatures no longer exist (dropped above).
-- ===========================================================================
revoke execute on function public.create_person(uuid, text, boolean, text, text, text)  from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, text, text, text)   to authenticated;
