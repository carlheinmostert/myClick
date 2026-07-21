-- public.list_click_recognised_people
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0028_list_click_recognised_people.sql, 0052_streaming_click_settings.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_click_recognised_people(uuid)                    from public, anon;
grant  execute on function public.list_click_recognised_people(uuid)                     to authenticated;
