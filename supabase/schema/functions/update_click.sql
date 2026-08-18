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
--
-- SIGNATURE CHANGE, migration 0134: p_name_server_visible + p_clear_name_server_visible. The
-- (uuid, text, click_category) shape is dropped there — a new parameter creates an overload rather
-- than replacing anything, and a live old shape is a second door into the same table.

-- update_click(click_id, name_ciphertext, category, name_server_visible, clear_name_server_visible)
--   Renames (re-seals the name client-side under the group key), publishes / clears the SERVER-VISIBLE
--   name, and/or updates the category. Admin-gated on public.is_admin — the same predicate that gates
--   set_streaming_enabled, set_stream_ttl_days and set_admin. A Click's own admin is the ACL for its
--   own name; there is no new one, and there is deliberately no console ACL here (an Organisation
--   administrator is frequently not a member of the Click at all, so is_admin refuses them until that
--   question is answered — ADR-0063 Decisions 2-6 are open).
--
--   NULL ciphertext still means "leave the name unchanged" (the partial-update convention is
--   preserved); a non-null ciphertext replaces name_ciphertext. This is ALSO the lazy-migration
--   backfill write: a member who holds the group key seals the current name and calls this, converting
--   a legacy Click in place. The legacy click.name placeholder is untouched, and the server-visible
--   name is NEVER written into it.
--
-- WHY THERE IS NO "KEEP THE TWO NAMES IN STEP" GUARD HERE. It would be the wrong rule. ADR-0063 §3.6
-- settles this with PRECEDENCE instead of synchronisation: where a readable name exists, it IS the
-- Click's name on every surface; where none exists, the sealed name is. A Click therefore has exactly
-- one live name at all times, and which kind it is, is a visible property of the row rather than a
-- race between two writers. A synchronisation rule — "a rename must supply both" — would also be one
-- a console structurally cannot obey, because a console holds no group key and can only ever write
-- the readable half. The phone follows the same precedence rule rather than a second one
-- (ClickNameCache.resolveNames prefers the readable name ahead of decrypting), which is why a rename
-- that touches only the ciphertext on a published Click is not an error: it re-seals the sealed half,
-- and the readable half goes on being the name until an admin changes or clears it.
--
-- CLEARING IS ITS OWN ARGUMENT, not a sentinel value. p_name_server_visible = '' does NOT mean
-- "clear" — it is refused outright, because "" and NULL are two different facts about a Click and
-- collapsing them at the write is how they stop being distinguishable at the read. Clearing is
-- forward-only in the same sense as key revocation: the server stops holding the name; it does not
-- un-see it, and it cannot reach a log or a backup that already recorded it.
create or replace function public.update_click(
    p_click_id                   uuid,
    p_name_ciphertext            text default null,               -- base64; NULL = leave the sealed name unchanged
    p_category                   public.click_category default null,
    p_name_server_visible        text default null,               -- (0134) the name in readable form; NULL = leave unchanged. Blank is refused.
    p_clear_name_server_visible  boolean default false            -- (0134) explicitly drop the server-visible name (set it back to NULL)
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

    -- Set-and-clear in one call is a contradiction, not a precedence puzzle. Refuse it.
    if p_clear_name_server_visible and p_name_server_visible is not null then
        raise exception 'update_click: pass either name_server_visible or clear_name_server_visible, not both';
    end if;

    -- A blank-but-present readable name is a caller defect. Refuse it rather than storing ''
    -- (which anything that coalesces would read as "no server-visible name") or trimming it away to
    -- NULL — which would silently be the CLEAR operation, and clearing has its own argument.
    if p_name_server_visible is not null and length(btrim(p_name_server_visible)) = 0 then
        raise exception 'update_click: name_server_visible must be non-blank when given (pass clear_name_server_visible => true to remove it)';
    end if;

    update public.click
       set name_ciphertext     = coalesce(
               decode(nullif(p_name_ciphertext, ''), 'base64'),
               name_ciphertext),
           category            = coalesce(p_category, category),
           -- Three-way, and NOT a coalesce: clear wins, then a supplied name, then leave it alone.
           -- coalesce(p_name_server_visible, name_server_visible) would make clearing unreachable.
           name_server_visible = case
               when p_clear_name_server_visible       then null
               when p_name_server_visible is not null then p_name_server_visible
               else name_server_visible
           end
     where id = p_click_id;
    if not found then
        raise exception 'update_click: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.update_click(uuid, text, public.click_category, text, boolean) is
    'data-model.md §7.4 — renames (re-seals the Click name under the group key), publishes or clears the SERVER-VISIBLE name (migration 0134, founder decision 2026-08-18 / ADR-0063 Decision 1), and/or updates the category. is_admin-gated — the Click''s own admin, the same ACL as set_streaming_enabled / set_admin. The sealed name arrives as BASE64 CIPHERTEXT (decoded in-SQL); NULL leaves it unchanged, and this doubles as the client-driven legacy backfill write (migration 0023/0024). p_name_server_visible NULL leaves the published name unchanged and blank is REFUSED; removing it takes the explicit p_clear_name_server_visible, because "" and NULL are different facts about a Click. There is deliberately no guard forcing the two names to be written together: ADR-0063 §3.6 resolves them by PRECEDENCE — where a readable name exists it IS the Click''s name, on every surface — which a console can obey and a synchronisation rule could not. The readable name is never written into click.name.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- The (uuid, text, click_category) shape was dropped by 0134 — do not revoke/grant it here (REVOKE
-- has no IF EXISTS and would abort a canonical re-apply on any database past that migration).
revoke execute on function public.update_click(uuid, text, public.click_category, text, boolean) from public, anon;
grant  execute on function public.update_click(uuid, text, public.click_category, text, boolean) to authenticated;
