-- public.list_my_people_click_exposure
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 5 time(s) across 0019_my_people_click_exposure.sql, 0020_pii_name_ciphertext.sql, 0023_pii_click_name_ciphertext.sql, 0024_click_name_no_plaintext_to_nonmembers.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_my_people_click_exposure()                       from public, anon;
grant  execute on function public.list_my_people_click_exposure()                        to authenticated;
