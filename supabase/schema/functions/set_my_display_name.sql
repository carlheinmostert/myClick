-- public.set_my_display_name
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0027_member_display_names.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 9. EXECUTE grants — authenticated only; revoke public + anon (match 0016/0017/0023 style).
-- ===========================================================================
revoke execute on function public.set_my_display_name(text)                       from public, anon;
grant  execute on function public.set_my_display_name(text)                        to authenticated;
revoke execute on function public.set_my_display_name(text, text, text)                 from public, anon;
grant  execute on function public.set_my_display_name(text, text, text)                  to authenticated;
