-- public.update_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0007_clicks_membership_optin.sql, 0023_pii_click_name_ciphertext.sql.
-- True-latest definition taken from 0023_pii_click_name_ciphertext.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.update_click(uuid, text, public.click_category) from public, anon;
grant  execute on function public.update_click(uuid, text, public.click_category) to authenticated;
