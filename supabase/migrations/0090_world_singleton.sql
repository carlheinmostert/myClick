-- 0090_world_singleton.sql
--
-- The world -- the cryptographic security domain this deployment IS.
-- PROTOCOL.md §2 (canonical model) / §2.1 (the world in practice); ADR-0051.
--
-- ---------------------------------------------------------------------------
-- WHAT THIS IS FOR
-- ---------------------------------------------------------------------------
-- `world_id` is the OUTERMOST field of every cryptographic context binding the
-- protocol defines. All seven of them:
--
--   §6.2    device_key_context        (world, click, invite, account, device, pubkey)
--   §6.2    ledger_context            (world, click, group_key_version, ledger_version)
--   §6.2.2  epoch_delivery_context    (world, click, epoch, generation, account, device)
--   §6.2.3  group_key_delivery_context(world, click, group_key_version, account, device)
--   §6.9    group_key_vault_context   (world, click, group_key_version, owner_account)
--   §6.9    content_key_vault_context (world, owner_account, person)
--   §6.9    content_key_group_context (world, click, group_key_version, person)
--
-- plus the Stream envelope: the K_payload / K_sidecar / K_stream_wrap HKDF salts
-- and AAD_base (§11.2, §11.2.1).
--
-- Nothing in the protocol derives a wrapping key without it. That is why this
-- migration exists before any of those bindings can be implemented.
--
-- WHAT IT DEFENDS. Every other identifier in the protocol is a UUID minted by a
-- client or a server, and the protocol cannot assume those are unique across
-- INDEPENDENT databases. Clone a database, restore a production dump into
-- staging, bootstrap a fork from the same seed, and colliding ids stop being an
-- unlucky coincidence and become the EXPECTED outcome. §11.2.1 states the
-- requirement in one line: keys, rows, publications and wraps must not cross
-- worlds "even when other UUIDs collide". That clause is the whole point. In the
-- restored-dump case the world field is the ONLY thing separating a staging
-- ciphertext from a production slot.
--
-- ---------------------------------------------------------------------------
-- WHY A SINGLETON TABLE, AND NOT THE TWO OBVIOUS ALTERNATIVES
-- ---------------------------------------------------------------------------
-- One deployment is EXACTLY one world (ADR-0051 §3.4). The protocol offers no
-- construction for a second: no world hierarchy, no world parameter on any RPC,
-- no operation that moves an artifact between worlds. §11.2.1 already requires
-- that choosing a fresh world destroys ALL world-bound rows, keys, wraps and
-- caches before any subsystem reopens -- a requirement that only parses if a
-- deployment has one world to REPLACE rather than a set to ADD to.
--
--   * NOT a world_id column on each table. That models a database whose rows may
--     belong to different worlds, which is exactly what the spec forbids, and it
--     manufactures a wrong-world-row failure mode that cannot exist if the value
--     has nowhere to vary. It would also invite `where world_id = $1` filtering,
--     which READS as a security control while being a no-op -- every row matches.
--
--   * NOT an environment variable or a Postgres GUC. The value must be durable,
--     auditable and provably assigned exactly once. An env var is silently
--     changeable by anyone who can restart a process, and a silent change here
--     destroys the readability of every key in the deployment. A value with that
--     blast radius must not live somewhere silent change is routine.
--
-- ---------------------------------------------------------------------------
-- MINTED HERE, ON PURPOSE, PER DEPLOYMENT
-- ---------------------------------------------------------------------------
-- The seed below uses gen_random_uuid(), so applying this migration to staging
-- mints staging's world and applying it to production mints a DIFFERENT one.
-- That is not a side effect to be worked around -- it is precisely the
-- semantics. Two deployments that ran the same migration are still two worlds,
-- which is the property the whole construction depends on.
--
-- A client cannot mint it: there are many clients per deployment, they would
-- disagree, and disagreement means every derived wrapping key differs and
-- nothing opens for anyone. Minting is server-side by necessity (ADR-0051 §3.2).
--
-- ---------------------------------------------------------------------------
-- NOT A REBUILD FROM A STALE BASE
-- ---------------------------------------------------------------------------
-- The standing repo rule is that a function is never dropped and recreated, and
-- a CREATE OR REPLACE is always built from the TRUE LATEST definition, because
-- rebuilding from a stale base silently reverts later security fixes. That rule
-- has nothing to revert here and it is worth saying so explicitly rather than
-- leaving a reader to check: `grep -rniE "\bworld\b" supabase/` returns EMPTY on
-- this branch. There is no prior public.world, no prior get_world_id, and no
-- prior definition site of any kind. Both functions below are first definitions.
--
-- IDEMPOTENCY. `create table if not exists`, an ON CONFLICT seed that cannot
-- mint a second world, `create or replace` on both functions, and
-- `create or replace trigger` on both triggers. The whole file is safe to
-- re-run. Re-running deliberately does NOT re-mint: a second world would orphan
-- every key in the deployment.
--
-- CONVENTIONS (data-model.md §7.1, mirroring 0030 / 0056 / 0062 / 0080):
-- additive, idempotent, no exception-driven control flow on the happy path.
-- Genuine failures fail loud (raise). Every function is SECURITY DEFINER with a
-- pinned empty search_path and schema-qualified identifiers (anti-injection).
-- EXECUTE is authenticated-only. Deny-all RLS; the RPC is the only door.

-- ===========================================================================
-- 1. public.world -- one row, forever
-- ===========================================================================

create table if not exists public.world (
    -- THE VALUE. A CSPRNG UUIDv4 per §11.2.1. gen_random_uuid() is backed by a
    -- strong RNG and yields the required 122 random bits with the mandatory
    -- version and variant nibbles.
    id            uuid        primary key default gen_random_uuid(),

    -- THE SINGLETON LOCK. Not a data column -- a constraint carrier. It is
    -- forced true by a CHECK and forced unique by a UNIQUE, so the table admits
    -- at most one row, structurally. This is deliberately enforced by the
    -- database rather than by convention or by an application check: "there is
    -- only one world" is the invariant every context binding in the protocol
    -- rests on, and an invariant that load-bearing should not be enforceable
    -- only by everyone remembering it.
    is_singleton  boolean     not null default true,

    created_at    timestamptz not null default now(),

    constraint world_singleton_is_true check (is_singleton),
    constraint world_singleton_unique  unique (is_singleton),

    -- STRUCTURAL UUIDv4 CHECK. §11.2.1 requires the RFC 9562 version and variant
    -- bits on every UUID field and forbids the nil UUID unless a field
    -- explicitly permits it -- this field does not permit it. uuid::text is
    -- always the lowercase canonical 8-4-4-4-12 form, so character 15 is the
    -- version nibble (must be '4') and character 20 is the variant nibble (must
    -- be 8, 9, a or b). The nil UUID has version '0' and fails this. The check
    -- cannot prove an id was CSPRNG-derived; it catches the hand-typed and
    -- wrong-version cases, which are the ones that actually happen.
    constraint world_id_is_uuid_v4 check (
        substring(id::text, 15, 1) = '4'
        and substring(id::text, 20, 1) in ('8', '9', 'a', 'b')
    )
);

comment on table public.world is
    'PROTOCOL.md §2 / §2.1, ADR-0051 -- the cryptographic security domain this deployment IS. Exactly one row, enforced by the is_singleton CHECK + UNIQUE pair. Its id is the OUTERMOST field of all seven protocol context bindings (§6.2 device-key proof and ledger envelope, §6.2.2 Stream-epoch wrap, §6.2.3 group-key recipient wrap, §6.9 all three symmetric wrap records) and of the Stream envelope salts and AAD_base (§11.2 / §11.2.1). Minted once at deployment bootstrap and IMMUTABLE thereafter: changing it orphans every key, wrap and publication in the deployment, so a "rotation" and a total destructive rebootstrap are the same event. Migration 0090.';

comment on column public.world.id is
    'The world_id. A CSPRNG UUIDv4 (§11.2.1). Public, not secret -- it is bound into AAD in the clear and appears in the §11.18 metadata inventory. It requires integrity and consistency, never confidentiality.';

comment on column public.world.is_singleton is
    'A constraint carrier, not data. CHECK forces it true and UNIQUE forces it distinct, so the table admits at most one row. One deployment is exactly one world (ADR-0051 §3.4).';

-- Deny-all RLS, like every other table (0001). The SECURITY DEFINER read below
-- is the only access path.
alter table public.world enable row level security;

-- ===========================================================================
-- 2. Immutability -- enforced, not merely intended
-- ===========================================================================
--
-- The world id is immutable for the deployment's whole life. Deny-all RLS
-- already stops the application from touching this table, but RLS does not
-- constrain the table owner, a later migration, or anything running as postgres
-- -- which is exactly the population most likely to "fix" this row by hand.
--
-- The consequence of a change is total and silent: every wrapping key in the
-- deployment derives under the old world, so an UPDATE here does not break
-- anything at the moment it runs. It makes every existing key, wrap, ledger
-- envelope and publication permanently unopenable, and the failure surfaces
-- later, elsewhere, as unexplained corruption. That gap between the action and
-- the symptom is the reason this is a trigger rather than a comment.
--
-- Fresh worlds are legitimate -- §11.2.1 permits one -- but only as part of the
-- destructive rebootstrap it specifies, which erases every world-bound row, key,
-- wrap and cache first. That is a deliberate migration that drops this trigger,
-- and it should be, because it should never be reachable by accident.
create or replace function public.world_is_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    raise exception
        'world: the world_id is immutable (PROTOCOL.md §2.1, ADR-0051). Changing or removing it orphans every key, wrap and publication in this deployment. A fresh world is only legitimate as part of the destructive rebootstrap of §11.2.1, which erases all world-bound state first and drops this trigger deliberately.';
end;
$$;

comment on function public.world_is_immutable() is
    'PROTOCOL.md §2.1 / ADR-0051 -- refuses any UPDATE or DELETE on public.world. Guards the invariant against a later migration or a hand edit running as owner, which RLS does not constrain. Migration 0090.';

create or replace trigger world_no_update
    before update on public.world
    for each row execute function public.world_is_immutable();

create or replace trigger world_no_delete
    before delete on public.world
    for each row execute function public.world_is_immutable();

-- ===========================================================================
-- 3. Mint this deployment's world -- exactly once
-- ===========================================================================
--
-- ON CONFLICT on the singleton lock, so a re-run cannot mint a second world.
-- The conflict target is the UNIQUE on is_singleton rather than the primary key,
-- because the primary key defaults to a fresh random value on every attempt and
-- would therefore never collide -- an ON CONFLICT (id) here would silently
-- insert a second world on the second run, which is the exact failure this
-- clause exists to prevent.
insert into public.world (is_singleton) values (true)
on conflict (is_singleton) do nothing;

-- ===========================================================================
-- 4. get_world_id -- the client's only door to the value
-- ===========================================================================
--
-- Returns this deployment's world id. Authenticated callers only, per the house
-- ACL (0032) -- not because the value is secret (it is public, and §11.18 lists
-- it as relay-visible metadata) but because there is no unauthenticated caller
-- with any legitimate use for it: every consumer is a crypto path that already
-- requires a signed-in principal.
--
-- FAILS LOUD ON AN UNBOOTSTRAPPED DEPLOYMENT. If no world row exists, this
-- raises rather than returning null. A null world would flow into the client's
-- context derivation and produce artifacts that are individually well-formed and
-- permanently unopenable -- corruption that surfaces later and elsewhere. The
-- no-silent-fallbacks rule is load-bearing here in the strongest sense: there is
-- no safe default value for this field, so there is no fallback to write.
--
-- The client calls this once and PINS the result (ADR-0051 §3.2). It is not a
-- per-call lookup: a client that re-read and re-adopted this value on every call
-- would follow a relay that changed its answer, which is the silent world
-- migration the pin exists to prevent.
create or replace function public.get_world_id()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_world_id uuid;
begin
    if auth.uid() is null then
        raise exception 'get_world_id: no authenticated principal';
    end if;

    -- At most one row exists by construction (§1), so this needs no ordering,
    -- no limit and no tie-break. If that ever returns more than one row the
    -- singleton constraints have been dropped, and the resulting "more than one
    -- row returned by a subquery" error is the correct, loud outcome.
    select w.id into v_world_id from public.world w;

    if v_world_id is null then
        raise exception
            'get_world_id: this deployment has no world row. It was not bootstrapped by migration 0090, or the row was removed. Every protocol context binding needs this value, so no cryptographic operation can proceed without it.';
    end if;

    return v_world_id;
end;
$$;

comment on function public.get_world_id() is
    'PROTOCOL.md §2 / §2.1, ADR-0051 -- returns this deployment''s world_id, the outermost field of all seven protocol context bindings and of the Stream envelope AAD. Authenticated callers only. Raises rather than returning null on an unbootstrapped deployment: a null world would derive well-formed, permanently unopenable artifacts. Clients call this ONCE and pin the result; it is not a per-call lookup. Migration 0090.';

-- ===========================================================================
-- 5. EXECUTE grants -- authenticated only; revoke public + anon
-- ===========================================================================
--
-- Both grantees, always, in the same statement -- the house pattern from 0032,
-- and the reason is spelled out at length in 0089's MECHANISM 0: Supabase's
-- stock bootstrap grants EXECUTE to anon explicitly AND PostgreSQL defaults to
-- EXECUTE TO PUBLIC, so severing one leaves the other standing. A revoke naming
-- only one of them is a half-fix that reads as a whole one.
revoke execute on function public.get_world_id()      from public, anon;
grant  execute on function public.get_world_id()      to   authenticated;

-- The trigger function is revoked and granted to nobody. PostgREST does not
-- expose trigger functions and a direct call raises before the body runs, so
-- this is hygiene rather than exposure -- but it keeps the schema clean against
-- the blanket assertion in 0089_no_public_anon_execute.test.sql. Per the note
-- verified there, revoking EXECUTE from PUBLIC does not break the trigger:
-- PostgreSQL checks EXECUTE on a trigger function at CREATE TRIGGER time, not at
-- fire time.
revoke execute on function public.world_is_immutable() from public, anon;
