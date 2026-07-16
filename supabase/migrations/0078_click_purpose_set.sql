-- 0078_click_purpose_set.sql
--
-- CLICK PURPOSE SET (#780 / slice 780-1, issue #812) — a Click declares, AT CREATION, an
-- immutable set of the fixed four-purpose publication vocabulary. This is the thin foundation
-- the rest of #780 (and #782 / #783) reads: it invents NO new consent switch — it adds a
-- server-blind DECLARATION that later slices map onto the two existing opt-ins (recognition +
-- optin.distribute). No per-child purpose row exists: being recognised in a Click is accepting
-- its stated export purposes as a package (consent-purposes-spec §9).
--
-- THE FOUR PURPOSES (consent-purposes-spec §5.1 — one fixed, organisation-agnostic vocabulary):
--   group_stream          — photos appear in the group's in-app Stream (stays inside myClick).
--   internal_publication  — class booklets / newsletters / prints, for inside the group (leaves as a file).
--   public                — the group's public website / social; anyone can see it (leaves as a file).
--   external              — handed to press / sponsors / partners who republish (leaves as a file).
-- The enum values ARE the ids: opaque, server-blind tokens. Human names ("Group Stream", …) resolve
-- ONLY on an entitled device; the server never stores or returns a readable purpose name.
--
-- IMMUTABILITY (consent-purposes-spec §5.3 — load-bearing). The set is written EXACTLY ONCE by
-- create_click and locked for the life of the Click. To use different purposes you create a new
-- Click. Enforced by a BEFORE UPDATE OR DELETE trigger that fails loud on any DIRECT mutate/delete.
-- The one delete that MUST still succeed is the ON DELETE CASCADE when the parent Click is deleted
-- (purposes die WITH their Click). We distinguish the two by trigger nesting depth: a DIRECT
-- statement fires the row trigger at pg_trigger_depth() = 1; a delete cascaded from the parent
-- Click's FK fires it nested inside the internal RI trigger at depth = 2. Empirically verified on
-- PostgreSQL 16 (direct delete -> depth 1; parent-cascade delete -> depth 2). So we RAISE only at
-- depth <= 1 for a delete, and RAISE unconditionally for an update; a cascade (depth >= 2) is let
-- through. This needs no table read, so it is independent of RLS.
--
-- NO BACKFILL (consent-purposes-spec §10). Existing Clicks get NOTHING — they keep an empty set and,
-- because create_click is the ONLY writer and there is no mutate path, they can never acquire one. A
-- school that wants to publish from an old group creates a NEW Click with the export purposes and
-- re-invites. This is the whole point of immutability: you never silently gain an export purpose over
-- an existing consent.
--
-- Conventions (0006 §7.1, mirrored from 0030/0052/0055): additive + idempotent (guarded enum, IF NOT
-- EXISTS table, drop+recreate trigger, drop-old-overload+recreate for the create_click signature
-- change per the 0023 precedent). Every function is SECURITY DEFINER with a pinned empty search_path
-- and schema-qualified identifiers; EXECUTE is authenticated-only. Deny-all RLS on the new table (0001
-- style) — the ONLY access path is the SECURITY DEFINER RPC surface. App never touches the table.

-- ===========================================================================
-- 1. Enum — the fixed four-purpose vocabulary (guarded, idempotent; 0030 idiom)
-- ===========================================================================
do $$
begin
    -- Schema-qualified existence check (anti-injection): only a type named click_purpose_kind IN
    -- public counts; a same-named type in another schema must not suppress creation here.
    if not exists (
        select 1
        from pg_type t
        join pg_namespace n on n.oid = t.typnamespace
        where t.typname = 'click_purpose_kind'
          and n.nspname = 'public'
    ) then
        create type public.click_purpose_kind as enum (
            'group_stream', 'internal_publication', 'public', 'external');
    end if;
end$$;

comment on type public.click_purpose_kind is
    'data-model.md — the FIXED, organisation-agnostic publication-purpose vocabulary a Click may declare (consent-purposes-spec §5.1). group_stream stays inside myClick''s Stream; internal_publication / public / external each LEAVE as a file (the develop/export leak boundary). The enum tokens are opaque + server-blind ids; human names resolve on-device only.';

-- ===========================================================================
-- 2. Table — click_purpose (the immutable declaration; deny-all RLS, 0001 style)
-- ===========================================================================
-- A Click's purpose set is the set of (click_id, purpose) rows. The composite primary key makes each
-- purpose appear at most once per Click and serves lookup-by-click_id (its leading column) — no extra
-- index needed. ON DELETE CASCADE ties a purpose's life to its Click (see the immutability trigger).
create table if not exists public.click_purpose (
    click_id uuid                       not null references public.click (id) on delete cascade,
    purpose  public.click_purpose_kind  not null,
    primary key (click_id, purpose)
);

comment on table public.click_purpose is
    'data-model.md — a Click''s IMMUTABLE publication-purpose set (consent-purposes-spec §5.3), written once by create_click and locked for the life of the Click. Server-blind: opaque enum tokens only, no per-child rows. Deny-all RLS; the only access path is the SECURITY DEFINER RPC surface (create_click writes, get_click_purposes reads). Existing Clicks have an empty set and cannot gain one.';

-- Deny-all RLS, like every other table (0001). No policies, no grants to anon/authenticated: the
-- SECURITY DEFINER RPCs below are the only path in or out.
alter table public.click_purpose enable row level security;

-- ===========================================================================
-- 3. Immutability trigger — direct UPDATE/DELETE fail loud; parent CASCADE passes
-- ===========================================================================
create or replace function public.click_purpose_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- An UPDATE of a purpose row is never legitimate — the set is write-once.
    if tg_op = 'UPDATE' then
        raise exception 'click purpose set is immutable (no update; create a new Click to use different purposes)';
    end if;

    -- tg_op = 'DELETE'. Allow ONLY a delete cascaded from the parent Click (the row trigger fires
    -- nested inside the FK RI trigger, pg_trigger_depth() >= 2). Block a DIRECT / standalone delete
    -- (depth = 1) fail-loud: purposes die WITH their Click, never on their own. (Verified on PG16:
    -- direct delete -> depth 1; parent-cascade delete -> depth 2.)
    if pg_catalog.pg_trigger_depth() <= 1 then
        raise exception 'click purpose set is immutable (no delete; a purpose is removed only by deleting its Click)';
    end if;

    return old;
end;
$$;

comment on function public.click_purpose_immutable() is
    'data-model.md — enforces click_purpose immutability (consent-purposes-spec §5.3): any DIRECT update or delete RAISES (fail loud); a delete CASCADED from deleting the parent Click (pg_trigger_depth >= 2) is allowed so purposes die with their Click.';

-- No CREATE TRIGGER IF NOT EXISTS in Postgres; drop+recreate keeps the migration idempotent.
drop trigger if exists click_purpose_immutable on public.click_purpose;
create trigger click_purpose_immutable
    before update or delete on public.click_purpose
    for each row execute function public.click_purpose_immutable();

-- ===========================================================================
-- 4. create_click — ALSO write the (optional) purpose set, in the SAME transaction
-- ===========================================================================
--
-- Signature change: add p_purposes (defaulted, so the family auto-create + every existing 2-arg
-- caller compiles/resolves unchanged). CREATE OR REPLACE cannot change the parameter list, so the old
-- (text, click_category) overload is dropped first (the 0023 precedent). Empty array is allowed and is
-- the norm for now — the family auto-create and, until the purposes UI slice (#817) lands, every user
-- create pass an EMPTY set. The full prior body (0055) is preserved VERBATIM; the ONLY additions are
-- the new parameter and the single distinct-purpose INSERT.
drop function if exists public.create_click(text, public.click_category);

create or replace function public.create_click(
    p_name_ciphertext text,                                   -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL)
    p_category        public.click_category,
    p_purposes        public.click_purpose_kind[] default '{}'  -- the immutable purpose set; EMPTY allowed (family + pre-#817 default)
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'create_click: no authenticated principal';
    end if;
    if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then
        raise exception 'create_click: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    insert into public.click (name, name_ciphertext, category)
    values ('Click', decode(p_name_ciphertext, 'base64'), p_category)
    returning id into v_click_id;

    update public.click
       set name = 'Click ' || substr(replace(v_click_id::text, '-', ''), 1, 4)
     where id = v_click_id;

    -- The creator is an active admin member, CAPTURE-ELIGIBLE under their own Click for ALL
    -- categories (eligibility, NOT the deferred billing licence; see docs/adr/0012).
    -- receive_scope follows the category (migration 0055): a symmetric peer Click defaults to
    -- the whole stream ('all'); a school / family Click defaults to 'mine' (school = asymmetric,
    -- ordinary feed is own-people only; family does not stream so 'mine' is moot). Staff opt up
    -- via set_receive_scope.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope)
    values (
        v_account_id, v_click_id, true, true, 'active',
        case when p_category = 'peer' then 'all'::public.receive_scope
             else 'mine'::public.receive_scope end
    );

    insert into public.group_key_version (click_id, version)
    values (v_click_id, 1);

    -- The IMMUTABLE purpose set (consent-purposes-spec §5.3 / §9), written once here in the SAME
    -- transaction as the click/membership/group-key rows. DISTINCT de-dupes a caller-sent array; the
    -- (click_id, purpose) PK is the backstop. An EMPTY p_purposes unnests to zero rows — no insert,
    -- which is exactly the family / pre-#817 default (an empty, never-acquirable set).
    insert into public.click_purpose (click_id, purpose)
    select distinct v_click_id, up.purpose
      from unnest(p_purposes) as up(purpose);

    return v_click_id;
end;
$function$;

comment on function public.create_click(text, public.click_category, public.click_purpose_kind[]) is
    'data-model.md §7.4 — mints a Click, the creator''s active admin Membership, GroupKeyVersion 1, and (migration 0078) the Click''s IMMUTABLE purpose set from p_purposes (consent-purposes-spec §5.3; EMPTY array = no purposes, the family / pre-#817 default). The name arrives as BASE64 CIPHERTEXT sealed under the group key (E2EE at rest, migration 0023); receive_scope follows the category (migration 0055). Purposes are opaque, server-blind enum tokens.';

-- ===========================================================================
-- 5. get_click_purposes(click_id) — the member-gated read-back of the set
-- ===========================================================================
-- Returns the Click's declared purpose set to an ENTITLED member (is_member-gated; a non-member is
-- REFUSED fail-loud, mirroring list_click_recognised_people's gate, 0052). This is what the About
-- display and the later enforcement gates (#780 slices, #782/#783) consume. Server-blind: it returns
-- opaque enum tokens; names resolve on-device. An empty set (existing / family Click) yields no rows.
create or replace function public.get_click_purposes(p_click_id uuid)
returns table (purpose public.click_purpose_kind)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'get_click_purposes: caller is not a member of %', p_click_id;
    end if;

    return query
        select cp.purpose
          from public.click_purpose cp
         where cp.click_id = p_click_id
         order by cp.purpose;
end;
$$;

comment on function public.get_click_purposes(uuid) is
    'data-model.md §7.4 — returns a Click''s IMMUTABLE purpose set (migration 0078 / consent-purposes-spec §6.2) to an ENTITLED member; is_member-gated (a non-member is refused fail-loud). Server-blind: opaque enum tokens only, names resolve on-device. An empty set (existing / family Click) yields no rows.';

-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon (0052/0055 style).
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category, public.click_purpose_kind[]) from public, anon;
grant  execute on function public.create_click(text, public.click_category, public.click_purpose_kind[])  to authenticated;

revoke execute on function public.get_click_purposes(uuid) from public, anon;
grant  execute on function public.get_click_purposes(uuid)  to authenticated;
