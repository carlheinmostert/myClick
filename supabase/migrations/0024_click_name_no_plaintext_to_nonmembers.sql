-- 0024_click_name_no_plaintext_to_nonmembers.sql
--
-- BLOCKING PRIVACY FIX (two adversarial reviews) — close a Click-name PLAINTEXT LEAK that 0023 left
-- open, and give MEMBERS a way to recover a legacy Click's real name so it isn't nameless forever.
--
-- THE LEAK (0023's gap). 0023 added click.name_ciphertext and sealed NEW Click names under the group
-- key, but it NEVER rewrote EXISTING rows' click.name to the id-stub placeholder — only create_click
-- writes that stub, and only for rows minted AFTER 0023. So every legacy row still holds its REAL
-- plaintext name in click.name (confirmed on staging: 'Test Class Click', 'Test Class 2', 'New
-- circle'). Two non-member-reachable reads then returned that column as the "placeholder":
--   * peek_invite — a STRANGER holding an invite link got the real plaintext name; and
--   * list_my_people_click_exposure — a guardian who opted a child into a Click they are NOT a member
--     of got the real plaintext name for that Click.
-- Both are reads a non-member can reach, so both leaked.
--
-- THE FIX (this migration). peek_invite and list_my_people_click_exposure must NEVER return c.name.
-- They emit a DERIVED, in-SQL, non-PII id-stub computed the SAME way create_click writes it for new
-- rows: 'Click ' || substr(replace(c.id::text,'-',''),1,4). The id is ALREADY visible to these
-- callers (it is returned as click_id), so the stub carries zero additional information — it is a
-- stable, human-readable handle, never the real name. A MEMBER still gets the real name via the
-- CIPHERTEXT path (list_my_clicks / the exposure ciphertext, decrypted on-device with the held group
-- key); a non-member only ever sees the id-derived stub.
--
-- THE MEMBER BACKFILL (the other half). Unlike person names — which the client backfills from the
-- LOCAL RosterStore — Click names have no local store, and list_my_clicks returned only ciphertext, so
-- a legacy Click was nameless forever for members (openClickName ⇒ nil, no cached name to fall back
-- to). To fix that WITHOUT re-opening the leak, list_my_clicks (which is ALREADY member-scoped:
-- m.account_id = auth.uid()) now returns the legacy plaintext c.name in a dedicated
-- name_plaintext_for_backfill column ONLY when name_ciphertext IS NULL. A member's client reads that
-- one-time value, re-seals it under the held group key, and calls update_click — converting the Click
-- in place, exactly like the person-name backfill. The plaintext reaches a MEMBER (entitled to the
-- name) to be re-sealed, and NEVER a non-member (peek_invite / exposure use the derived stub).
--
-- WHY THE LEGACY click.name STAYS REAL (not rewritten to the stub here). We deliberately do NOT
-- UPDATE legacy click.name to the stub: that plaintext is the ONLY copy of the name the server can
-- hand a member to re-seal (the server holds no group key and cannot encrypt). Overwriting it would
-- lose the name permanently for members. It is safe to keep because no non-member read returns it
-- anymore. A LATER migration drops click.name once every live Click has been backfilled to ciphertext
-- — the same deferred drop 0023 described.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified,
-- EXECUTE authenticated-only. Additive + idempotent. No new key material.

-- ===========================================================================
-- 0. CORRECT THE OVERSTATED 0023 COMMENT on click.name (it is NOT a placeholder for legacy rows)
-- ===========================================================================
-- 0023's comment claimed click.name "holds a non-identifying placeholder" — untrue for legacy rows,
-- which still hold the REAL name (the leak this migration closes). State reality.
comment on column public.click.name is
    'RETIRED as a PII store (migration 0023), but NOT uniformly a placeholder. Rows minted by create_click after 0023 hold a non-PII ''Click <id-stub>'' placeholder; LEGACY rows still hold the REAL plaintext name until a member''s client backfills it (migration 0024 returns that legacy plaintext to a MEMBER only, via list_my_clicks.name_plaintext_for_backfill, to be re-sealed under the group key). NO non-member read returns this column — peek_invite and list_my_people_click_exposure emit a derived id-stub, never c.name. The real name lives encrypted in name_ciphertext. Dropped in a later migration once every live Click is re-encrypted.';

-- ===========================================================================
-- 1. list_my_clicks() — add name_plaintext_for_backfill (MEMBER-ONLY legacy plaintext, for re-sealing)
-- ===========================================================================
-- Member-scoped (m.account_id = auth.uid()), so the legacy plaintext only ever reaches a member of the
-- Click. The new column is the legacy c.name ONLY when name_ciphertext IS NULL (a Click that needs
-- backfill); NULL once the Click is sealed. The return type changes, so drop the 0023 version first.
drop function if exists public.list_my_clicks();

create or replace function public.list_my_clicks()
returns table (
    click_id                    uuid,
    name_ciphertext             text,     -- base64 of the sealed Click name, or NULL for an unconverted legacy Click
    name_needs_backfill         boolean,  -- derived: no ciphertext yet
    name_plaintext_for_backfill text,     -- MEMBER-ONLY: the legacy plaintext name to re-seal, or NULL once sealed
    category                    public.click_category,
    can_capture                 boolean,
    is_admin                    boolean,
    state                       public.membership_state,
    member_count                integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id                                  as click_id,
           encode(c.name_ciphertext, 'base64')   as name_ciphertext,
           (c.name_ciphertext is null)           as name_needs_backfill,
           -- MEMBER-ONLY backfill handle: the legacy plaintext name, returned ONLY for a Click that
           -- still needs backfill (no ciphertext). This RPC is member-scoped, so a non-member never
           -- reaches this column. NULL once the name is sealed, so a converted Click leaks nothing.
           case when c.name_ciphertext is null then c.name else null end
                                                 as name_plaintext_for_backfill,
           c.category                            as category,
           m.can_capture                         as can_capture,
           m.is_admin                            as is_admin,
           m.state                               as state,
           (select count(*)::integer
              from public.membership m2
             where m2.click_id = c.id
               and m2.state = 'active')           as member_count
      from public.membership m
      join public.click c on c.id = m.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
       and c.archived_at is null
     order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 — the caller''s Clicks for the browse list (member-scoped). The Click name is BASE64 CIPHERTEXT (sealed under the group key, migration 0023; decrypted client-side by a member) with a name_needs_backfill flag. For a legacy Click that needs backfill, name_plaintext_for_backfill carries the legacy plaintext name (MEMBER-ONLY, since this RPC is member-scoped) so the client can re-seal it under the held group key and call update_click (migration 0024). member_count is a count only.';

-- ===========================================================================
-- 2. peek_invite(token) — NEVER return c.name; emit the derived non-PII id-stub
-- ===========================================================================
-- The previewer is NOT a member: they hold no group key and are not entitled to the real name. 0023
-- wrongly returned c.name as the placeholder, which for a legacy row is the REAL name — the leak. The
-- placeholder is now DERIVED in-SQL from the id ('Click <first-4-of-id>'), identical to what
-- create_click writes for new rows. The id is already returned (click_id), so the stub adds nothing.
drop function if exists public.peek_invite(text);

create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id               uuid,
    click_name_placeholder text,  -- DERIVED 'Click <id-stub>' (never c.name — the previewer is not a member)
    click_category         public.click_category,
    member_count           integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live, unrevoked, not-used-up
    -- invite token IS the authorisation (unchanged from 0016). Returns no rows when the token is
    -- invalid — the client shows "this invite is no longer valid" on an empty result.
    --
    -- The Click name is NOT decryptable here (the previewer holds no group key) and must NEVER be
    -- returned in plaintext (the leak 0024 closes). We return ONLY the DERIVED non-PII id-stub as the
    -- human-readable fallback the joiner shows before joining; the real name resolves once they join,
    -- the admin admits them, and they hold the group key. The ciphertext is intentionally NOT returned:
    -- it is useless without the group key and only widens the surface.
    select c.id                                          as click_id,
           'Click ' || substr(replace(c.id::text, '-', ''), 1, 4) as click_name_placeholder,
           c.category                                    as click_category,
           (select count(*)::integer
              from public.membership m
             where m.click_id = c.id and m.state = 'active') as member_count
    from public.invite i
    join public.click c on c.id = i.click_id
    where i.id = p_invite_token::uuid
      and i.revoked_at is null
      and i.expiry >= now()
      and (i.max_uses is null or i.used_count < i.max_uses)
      and c.archived_at is null;
$$;

comment on function public.peek_invite(text) is
    'data-model.md §7.4 — previews an invite before joining. The previewer is NOT a member and is not entitled to the Click name, so the read returns ONLY a DERIVED non-PII ''Click <id-stub>'' placeholder (computed in-SQL from the already-visible click.id), NEVER the plaintext c.name and NEVER the ciphertext (useless without the group key). The real name resolves only after joining + admission, once the joiner holds the group key (migration 0024 closes the legacy-plaintext leak). An invalid/expired/revoked token yields no rows.';

-- ===========================================================================
-- 3. list_my_people_click_exposure() — NEVER return c.name; emit the derived non-PII id-stub
-- ===========================================================================
-- The caller is a guardian whose people are opted in, but they are NOT necessarily a MEMBER of every
-- such Click (they may have opted a child into a Click they don't belong to). 0023 returned c.name as
-- the placeholder, leaking the real legacy name to a non-member. The placeholder is now DERIVED from
-- the id; a MEMBER still gets the real name by decrypting click_name_ciphertext with the held group key.
drop function if exists public.list_my_people_click_exposure();

create or replace function public.list_my_people_click_exposure()
returns table (
    person_id                 uuid,
    person_name_ciphertext    text,     -- base64 of the sealed person name (0020), or NULL for a legacy row
    name_needs_backfill       boolean,  -- derived: person name has no ciphertext yet
    click_id                  uuid,
    click_name_placeholder    text,     -- DERIVED non-PII 'Click <id-stub>' (never c.name — the caller may not be a member)
    click_name_ciphertext     text,     -- base64 of the sealed Click name (0023), or NULL; decryptable ONLY by a member
    click_name_needs_backfill boolean,  -- derived: Click name has no ciphertext yet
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
    'data-model.md §7.5 — maps the caller''s guarded people to the REAL (non-family) Clicks they''re opted into, with the caller''s admin role per Click. Guardianship-gated; family Clicks excluded. The PERSON name is base64 ciphertext (0020); the CLICK name placeholder is a DERIVED non-PII ''Click <id-stub>'' (NEVER c.name — the caller may not be a member) plus the Click name ciphertext (0023), which only a MEMBER can decrypt with the held group key. Migration 0024 closes the legacy-plaintext leak.';

-- ===========================================================================
-- 4. EXECUTE grants — authenticated only; revoke public + anon (match 0007/0016/0020/0023 style).
-- ===========================================================================
revoke execute on function public.list_my_clicks()                from public, anon;
grant  execute on function public.list_my_clicks()                to authenticated;

revoke execute on function public.peek_invite(text)               from public, anon;
grant  execute on function public.peek_invite(text)               to authenticated;

revoke execute on function public.list_my_people_click_exposure() from public, anon;
grant  execute on function public.list_my_people_click_exposure() to authenticated;
