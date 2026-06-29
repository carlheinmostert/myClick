-- 0052_streaming_click_settings.sql
--
-- STREAMING CLICK-SETTINGS — the admin-facing setters for a Click's streaming
-- posture, plus the three reads extended to surface the per-Click + per-row
-- streaming dials the UI binds to.
--
-- NUMBERING / KNOWN DRIFT. This branch (feat/click-streaming-settings, off
-- staging) tops out at 0036_enrol_person.sql. A SEPARATE branch
-- (feat/streaming-migrations-audit) holds 0036_streaming_consent_dials.sql
-- through ~0051 — applied to staging OUT OF BAND — and those files are NOT on
-- this branch (a known, tracked drift). Everything this migration EXTENDS was
-- created by that audit branch and already exists live on staging:
--   * columns: optin.distribute (boolean NOT NULL DEFAULT false),
--     membership.receive_scope (enum receive_scope = off|mine|all, NOT NULL
--     DEFAULT 'off'), click.streaming_enabled (boolean NOT NULL DEFAULT false),
--     click.stream_ttl_days (integer NOT NULL DEFAULT 30, CHECK 7..90);
--   * RPCs: set_distribution, set_receive_scope, withdraw_distribution, and the
--     base reads list_my_clicks / list_click_members / list_click_recognised_people.
-- To avoid a numbering collision when the two branches reconcile, this file is
-- named 0052 (one past the audit branch's tail). It DOES NOT re-add any of the
-- columns/base RPCs above — only the new setters + the read extensions below.
--
-- WHAT THIS MIGRATION DOES (additive + idempotent):
--   1. Flip membership.receive_scope's DEFAULT from 'off' to 'mine' (DEFAULT-ONLY
--      change — prod-safe; NO backfill UPDATE of existing rows here — staging test
--      data is backfilled separately by the parent).
--   2. set_streaming_enabled(click_id, enabled) — admin-gated; family Clicks
--      rejected fail-loud (a family photo goes to Apple Photos only, never streamed).
--   3. set_stream_ttl_days(click_id, days) — admin-gated; 7..90 re-validated fail-loud.
--   4. list_my_clicks() — also return streaming_enabled + stream_ttl_days.
--   5. list_click_members(click_id) — also return receive_scope.
--   6. list_click_recognised_people(click_id) — also return distribute.
-- The three reads change return type, so each is DROP+CREATE (the 0024/0027/0028
-- idiom); the two setters are CREATE OR REPLACE.
--
-- Conventions (0006 §7.1, mirrored from 0005/0007/0024/0027/0028/0035):
-- SECURITY DEFINER, pinned empty search_path with schema-qualified identifiers,
-- EXECUTE authenticated-only (revoked from public + anon). No new key material;
-- no direct table DML beyond the prescribed ALTER ... DEFAULT.

-- ===========================================================================
-- 1. membership.receive_scope DEFAULT 'off' -> 'mine' (DEFAULT-ONLY; prod-safe)
-- ===========================================================================
-- A new member should, by default, RECEIVE the streamed photos of their OWN
-- people ('mine') rather than nothing ('off'). This only affects rows minted
-- AFTER this migration — it does NOT rewrite existing rows (no backfill UPDATE
-- here; the parent backfills staging test data separately). Re-running the ALTER
-- is a no-op, so it is idempotent-safe.
alter table public.membership
    alter column receive_scope set default 'mine';

comment on column public.membership.receive_scope is
    'data-model.md §7.4 / PROTOCOL.md §11 — how much of a Click''s stream this member RECEIVES: off (nothing) | mine (only photos of the member''s own people) | all (every streamed photo; school-category Clicks only). Set by the member via set_receive_scope. DEFAULT is ''mine'' (migration 0052) so a new member receives their own people''s photos by default; existing rows are unchanged.';

-- ===========================================================================
-- 2. set_streaming_enabled(click_id, enabled) — admin-gated; NOT for family Clicks
-- ===========================================================================
--
-- Turns a Click's photo streaming on or off. Admin-gated (only governance may
-- flip a Click's streaming posture). A FAMILY Click is rejected fail-loud: a
-- family photo goes to Apple Photos only and never enters a stream, so enabling
-- streaming on one is a category error, not a no-op (CLAUDE.md "no silent
-- fallbacks" / "fail loud"). The category is read from the click row itself.
-- Mirrors update_click's admin-gate template (0007); errcodes are explicit per
-- the streaming-settings spec (42501 insufficient_privilege, 23502 not_null_violation).
create or replace function public.set_streaming_enabled(
    p_click_id uuid,
    p_enabled  boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    -- Reject null args fail-loud (no exception-driven control flow downstream).
    if p_click_id is null or p_enabled is null then
        raise exception 'set_streaming_enabled: click_id and enabled are both required'
            using errcode = '23502';   -- not_null_violation
    end if;

    -- Resolve the Click + its category in one read; absent ⇒ raise (not silent).
    select category into v_category
      from public.click
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;

    -- Admin-gate (only governance flips the streaming posture).
    if not public.is_admin(p_click_id) then
        raise exception 'set_streaming_enabled: caller is not an admin of %', p_click_id
            using errcode = '42501';   -- insufficient_privilege
    end if;

    -- A family Click does NOT stream — a family photo goes to Apple Photos only.
    -- Reject fail-loud rather than silently no-op.
    if v_category = 'family' then
        raise exception 'set_streaming_enabled: family Clicks do not stream (a family photo goes to Apple Photos only)';
    end if;

    update public.click
       set streaming_enabled = p_enabled
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_streaming_enabled(uuid, boolean) is
    'data-model.md §7.4 / PROTOCOL.md §11 — turns a Click''s photo streaming on/off (is_admin-gated). Rejects a FAMILY-category Click fail-loud: a family photo goes to Apple Photos only and never streams. Null args raise 23502; non-admin raises 42501.';

-- ===========================================================================
-- 3. set_stream_ttl_days(click_id, days) — admin-gated; 7..90 re-validated
-- ===========================================================================
--
-- Sets how many days a streamed photo lives before it expires. Admin-gated.
-- The 7..90 bound is re-validated IN THE BODY fail-loud even though the
-- click.stream_ttl_days column carries a CHECK (7..90) — the RPC is the named
-- entry point and should reject a bad value with a clear message + errcode
-- rather than surfacing a raw constraint violation. Mirrors update_click's
-- admin-gate; errcodes explicit per the spec (42501, 23502, 23514).
create or replace function public.set_stream_ttl_days(
    p_click_id uuid,
    p_days     int
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- Reject null args fail-loud.
    if p_click_id is null or p_days is null then
        raise exception 'set_stream_ttl_days: click_id and days are both required'
            using errcode = '23502';   -- not_null_violation
    end if;

    -- Admin-gate (only governance changes the stream TTL).
    if not public.is_admin(p_click_id) then
        raise exception 'set_stream_ttl_days: caller is not an admin of %', p_click_id
            using errcode = '42501';   -- insufficient_privilege
    end if;

    -- Re-validate the 7..90 bound fail-loud (the column CHECK is the backstop;
    -- this gives a clear message + check_violation rather than a raw constraint hit).
    if p_days < 7 or p_days > 90 then
        raise exception 'set_stream_ttl_days: days must be between 7 and 90 (got %)', p_days
            using errcode = '23514';   -- check_violation
    end if;

    update public.click
       set stream_ttl_days = p_days
     where id = p_click_id;
    if not found then
        raise exception 'set_stream_ttl_days: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_stream_ttl_days(uuid, int) is
    'data-model.md §7.4 / PROTOCOL.md §11 — sets a Click''s stream TTL in days (is_admin-gated). Re-validates the 7..90 bound fail-loud (the column CHECK is the backstop): out of range raises 23514, null args 23502, non-admin 42501.';

-- ===========================================================================
-- 4. list_my_clicks() — ALSO return streaming_enabled + stream_ttl_days
-- ===========================================================================
-- The return type changes (adds the two click streaming columns), so drop the
-- prior version first (the 0024 drop+recreate idiom). EVERY existing column +
-- the member-scoping/gate is preserved verbatim from 0024; the two new columns
-- come from the SAME click row already joined.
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
    member_count                integer,
    streaming_enabled           boolean,  -- (0052) is this Click's photo streaming on?
    stream_ttl_days             integer   -- (0052) days a streamed photo lives before it expires (7..90)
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
               and m2.state = 'active')           as member_count,
           c.streaming_enabled                   as streaming_enabled,
           c.stream_ttl_days                     as stream_ttl_days
      from public.membership m
      join public.click c on c.id = m.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
       and c.archived_at is null
     order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 / PROTOCOL.md §11 — the caller''s Clicks for the browse list (member-scoped). The Click name is BASE64 CIPHERTEXT (sealed under the group key, migration 0023; decrypted client-side by a member) with a name_needs_backfill flag; for a legacy Click that needs backfill, name_plaintext_for_backfill carries the legacy plaintext (MEMBER-ONLY) for the client to re-seal and call update_click. member_count is a count only. Migration 0052 also returns streaming_enabled + stream_ttl_days (the Click''s streaming posture) from the same click row.';

-- ===========================================================================
-- 5. list_click_members(click_id) — ALSO return receive_scope
-- ===========================================================================
-- The return type changes (adds receive_scope), so drop the prior version first
-- (0027's idiom). The is_member gate INSIDE the query + every existing column is
-- preserved verbatim from 0027; receive_scope comes from the same membership row.
drop function if exists public.list_click_members(uuid);

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id              uuid,
    is_admin                boolean,
    can_capture             boolean,
    member_name_ciphertext  text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version     integer,
    receive_scope           public.receive_scope   -- (0052) how much of the stream this member receives: off | mine | all
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_member gate inside the WHERE: a non-member caller gets no rows (the roster is invisible),
    -- rather than an error. The member name is base64 ciphertext (sealed under the group key); a
    -- co-member decrypts it client-side. receive_scope is the member's own stream-receive dial.
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / PROTOCOL.md §11 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. is_member-gated inside the query: a non-member gets an empty result. Migration 0052 also returns receive_scope (the member''s stream-receive dial: off | mine | all).';

-- ===========================================================================
-- 6. list_click_recognised_people(click_id) — ALSO return distribute
-- ===========================================================================
-- The return type changes (adds distribute), so drop the prior version first
-- (0028's idiom). The is_member gate + every existing column is preserved
-- verbatim from 0028; distribute comes from the optin row (alias o).
drop function if exists public.list_click_recognised_people(uuid);

create or replace function public.list_click_recognised_people(p_click_id uuid)
returns table (
    person_id               uuid,
    display_name_ciphertext text,     -- base64 of AES-256-GCM(name) under the person's content key (0020), or NULL for an unconverted legacy row
    name_needs_backfill     boolean,  -- derived: no ciphertext yet (a legacy plaintext row not re-encrypted by its owning client)
    group_key_version_id    uuid,     -- the Click group-key version the content key is wrapped under (the member holds it)
    wrapped_content_key     text,     -- base64 of the person's content key wrapped under that group-key version (the `.group` wrap from opt-in)
    opted_in_at             timestamptz,
    distribute              boolean   -- (0052) is this person's photos DISTRIBUTED into the Click's stream? (guardian-set)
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
               o.distribute                                  as distribute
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
         -- DISTINCT ON needs person_id leading the sort; prefer the NEWEST group-key version's wrap
         -- (the live one a removed member can't have) so the returned wrap matches the latest roster.
         order by o.person_id, ckw.group_key_version_id desc nulls last;
end;
$$;

comment on function public.list_click_recognised_people(uuid) is
    'data-model.md §7.5/§7.9 / PROTOCOL.md §11 — lists a Click''s APPROVED recognised PEOPLE (the opted-in persons, distinct from members/accounts); is_member-gated. Each person''s display name is returned as BASE64 CIPHERTEXT (0020) with a name_needs_backfill flag; the person''s `.group` content-key wrap + its group_key_version_id are returned alongside so a member (holding that group key) recovers the content key and decrypts the name on-device. The server never returns a readable name. Migration 0052 also returns distribute (whether the person''s photos are distributed into the Click''s stream).';

-- ===========================================================================
-- 7. EXECUTE grants — authenticated only; revoke public + anon (0005/0007/0024/0027/0028 style).
-- ===========================================================================
revoke execute on function public.set_streaming_enabled(uuid, boolean)        from public, anon;
grant  execute on function public.set_streaming_enabled(uuid, boolean)         to authenticated;

revoke execute on function public.set_stream_ttl_days(uuid, int)              from public, anon;
grant  execute on function public.set_stream_ttl_days(uuid, int)               to authenticated;

revoke execute on function public.list_my_clicks()                            from public, anon;
grant  execute on function public.list_my_clicks()                             to authenticated;

revoke execute on function public.list_click_members(uuid)                    from public, anon;
grant  execute on function public.list_click_members(uuid)                     to authenticated;

revoke execute on function public.list_click_recognised_people(uuid)          from public, anon;
grant  execute on function public.list_click_recognised_people(uuid)           to authenticated;
