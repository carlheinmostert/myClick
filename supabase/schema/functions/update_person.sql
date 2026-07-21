-- public.update_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0006_accounts_persons.sql, 0020_pii_name_ciphertext.sql, 0025_pii_age_band_ciphertext.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.update_person(uuid, text, public.age_band)   from public, anon;
grant execute on function public.update_person(uuid, text, public.age_band)    to authenticated;
revoke execute on function public.update_person(uuid, text, public.age_band)          from public, anon;
grant  execute on function public.update_person(uuid, text, public.age_band)          to authenticated;
revoke execute on function public.update_person(uuid, text, text)          from public, anon;
grant  execute on function public.update_person(uuid, text, text)          to authenticated;
revoke execute on function public.update_person(uuid, text, text, text, text)           from public, anon;
grant  execute on function public.update_person(uuid, text, text, text, text)            to authenticated;
