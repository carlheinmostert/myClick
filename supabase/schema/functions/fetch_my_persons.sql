-- public.fetch_my_persons
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0020_pii_name_ciphertext.sql, 0025_pii_age_band_ciphertext.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_my_persons()                                    from public, anon;
grant  execute on function public.fetch_my_persons()                                     to authenticated;
