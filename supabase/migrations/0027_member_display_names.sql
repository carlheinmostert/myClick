-- 0027_member_display_names.sql
--
-- SERVER-BLIND ACCOUNT DISPLAY NAMES — the account's own human name, sealed at rest so the server
-- can never read it. An Account had an email + UUID but NO human name; this adds a self-chosen
-- display name that resolves for FOUR audiences, each gated by a key that audience already holds.
-- See docs/superpowers/specs/2026-06-21-server-blind-member-names-design.md and docs/data-model.md
-- §9.6 for the full design.
--
-- THE KEY PRINCIPLE (PROTOCOL.md §3, mirroring migrations 0020/0023/0025): NO new key material.
-- The same name is sealed SEPARATELY under the key each reader already holds:
--   * SELF (cross-device)        → the account's VAULT key       → account.display_name_ciphertext
--   * CO-MEMBERS of a Click      → that Click's GROUP key         → membership.member_name_ciphertext
--   * the ADMITTING ADMIN        → the inviter's IDENTITY PUBKEY  → membership.pending_name_ciphertext
--     (before the group key is shared — admission distributes it; ECIES over P-256)
--   * the INVITEE (invite preview) → the Click's GROUP key (in the link, ADR-0011)
--                                                                  → invite.inviter_name_ciphertext
-- Every form is ciphertext at rest; the server reads none of them.
--
-- THE BASE64 GOTCHAS (memories gotcha_postgres_bytea_param_no_base64_decode +
-- gotcha_postgres_base64_newlines_swift_decode), identical to 0020/0023/0025:
--   * A bytea RPC PARAM does not base64-decode a base64 string — so each ciphertext param is
--     declared `text` (base64) and the body calls decode(p_..., 'base64'). The
--     put_content_key_wraps / store_embedding / 0023 pattern. NEVER a raw bytea param.
--   * On READ, encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes
--     with .ignoreUnknownCharacters (the decodeServerBase64 helper).
--
-- MIGRATION OF EXISTING ROWS: there are NO legacy account names to convert — the account name is
-- born ciphertext-only (no plaintext account-name column ever existed). A NULL ciphertext means
-- "name not set yet", handled fail-closed on read (the surface shows the id-stub placeholder).
--
-- THE BETA ASSUMPTION (pending-name path): the inviter IS the admitting admin. The pending name is
-- sealed to the INVITER's identity pubkey; the reader is the ADMIN who admits. In beta a single
-- admin both invites and admits, so this holds. A different admin admitting holds a different
-- identity private key and cannot decrypt the pending name → fail-closed to the id-stub placeholder
-- (no leak, just no name). Multi-admin reveal is post-beta. Recorded in data-model.md §9.6.
--
-- DOES NOT TOUCH create_click / admit_member / join_click BODIES (a concurrent agent owns those).
-- Member-name distribution rides on the SEPARATE RPCs below, which the client calls AFTER those
-- flows. This migration is additive + idempotent (add column if not exists + create or replace),
-- so re-applying over objects built piecemeal is a no-op.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE
-- authenticated-only (revoked from public + anon).

-- ===========================================================================
-- 1. STORAGE — the new ciphertext columns (all additive, idempotent, nullable)
-- ===========================================================================

-- 1a. account.display_name_ciphertext — the SELF-view name, sealed under the account's VAULT key.
alter table public.account
    add column if not exists display_name_ciphertext bytea;

comment on column public.account.display_name_ciphertext is
    'data-model.md §3.1 / §9.6 — the account''s own display name, AES-256-GCM sealed under the account''s VAULT key (E2EE at rest; the server cannot read it, and no other account holds the vault key). NULL ⇒ the name is not set yet (the surface shows the id-stub placeholder). Born ciphertext-only — there is no plaintext account-name column.';

-- 1b. membership.member_name_ciphertext + member_name_version — the CO-MEMBER-view name, sealed
--     under the Click's GROUP key (every co-member holds it; the server does not). The member sets
--     their OWN name once they hold the group key (creator after create_click; admitted member
--     after admission). The version lets a reader prefer the newest after a re-seal/rotation.
alter table public.membership
    add column if not exists member_name_ciphertext bytea;
alter table public.membership
    add column if not exists member_name_version int;

comment on column public.membership.member_name_ciphertext is
    'data-model.md §7.4 / §9.6 — this member''s display name, AES-256-GCM sealed under the CLICK''S GROUP KEY (E2EE at rest; every co-member decrypts it, the server cannot). The member sets their own value via set_member_name once they hold the group key. NULL ⇒ not set yet.';
comment on column public.membership.member_name_version is
    'data-model.md §9.6 — monotonic stamp bumped on each set_member_name write. Lets a reader prefer the newest re-seal and signals when a group-key rotation must re-seal the name (PROTOCOL.md §6.4).';

-- 1c. membership.pending_name_ciphertext — the PENDING-member-view name, sealed under the INVITER's
--     IDENTITY PUBLIC KEY (ECIES over P-256). The joiner seals it at join (the group key is not yet
--     shared — admission distributes it); the admitting admin (holding the matching identity private
--     key in the Secure Enclave) decrypts it from list_pending_members. Beta: inviter == admitting
--     admin (see header).
alter table public.membership
    add column if not exists pending_name_ciphertext bytea;

comment on column public.membership.pending_name_ciphertext is
    'data-model.md §7.4 / §9.6 — a PENDING member''s display name, ECIES-sealed under the INVITER''S IDENTITY PUBLIC KEY (P-256), so the admitting admin can see who they''re admitting BEFORE the group key is shared (the joiner cannot yet seal under the group key). Decrypted by the inviter/admin''s Secure Enclave private key. Beta assumption: inviter == admitting admin. NULL ⇒ not set.';

-- 1d. invite.inviter_name_ciphertext — the INVITER-name-view, sealed under the Click's GROUP key.
--     The invite link carries the group key (ADR-0011), so the invitee decrypts who invited them in
--     the invite preview. The invite table is public.invite (migration 0016); its id is the token.
alter table public.invite
    add column if not exists inviter_name_ciphertext bytea;

comment on column public.invite.inviter_name_ciphertext is
    'data-model.md §7.4 / §9.6 — the INVITER''s display name, AES-256-GCM sealed under the CLICK''S GROUP KEY, stored on the invite. The invite link carries the group key (ADR-0011), so the invitee decrypts who invited them in the invite preview (peek_invite). NULL ⇒ the inviter did not attach a name.';

-- ===========================================================================
-- 2. set_my_display_name — the SELF name (under the vault key), self-scoped.
-- ===========================================================================
--
-- Upserts the caller's own account.display_name_ciphertext. The name arrives as BASE64 CIPHERTEXT
-- (sealed under the account's vault key client-side), decoded in-SQL. Self-scoped: it writes only
-- the auth.uid() row; no other account is reachable. A plaintext name is NEVER accepted.
create or replace function public.set_my_display_name(
    p_name_ciphertext_b64 text    -- base64 of AES-256-GCM(name) under the account vault key (decoded in-SQL)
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
       set display_name_ciphertext = decode(p_name_ciphertext_b64, 'base64')
     where id = v_account_id
       and closed_at is null;
    if not found then
        raise exception 'set_my_display_name: account % not found or closed', v_account_id;
    end if;
end;
$$;

comment on function public.set_my_display_name(text) is
    'data-model.md §7.2 / §9.6 — sets the caller''s own display name as BASE64 CIPHERTEXT (sealed under the account vault key, decoded in-SQL into account.display_name_ciphertext). Self-scoped; E2EE at rest — the server stores only ciphertext.';

-- ===========================================================================
-- 3. set_member_name — the CO-MEMBER name (under the Click group key), member-gated.
-- ===========================================================================
--
-- Sets the caller's OWN membership.member_name_ciphertext for a Click and bumps member_name_version.
-- The caller must be an ACTIVE member (the audience that holds the group key). The server cannot
-- verify the ciphertext was sealed under the right key (it has no keys); the CLIENT only calls this
-- once it holds the group key, and a wrongly-sealed name simply fails closed on read. A plaintext
-- name is NEVER accepted.
create or replace function public.set_member_name(
    p_click_id            uuid,
    p_name_ciphertext_b64 text     -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL)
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
        raise exception 'set_member_name: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'set_member_name: caller is not an active member of %', p_click_id;
    end if;
    if p_name_ciphertext_b64 is null or length(trim(p_name_ciphertext_b64)) = 0 then
        raise exception 'set_member_name: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;
    update public.membership
       set member_name_ciphertext = decode(p_name_ciphertext_b64, 'base64'),
           member_name_version    = coalesce(member_name_version, 0) + 1
     where click_id   = p_click_id
       and account_id = v_account_id
       and state      = 'active';
    if not found then
        raise exception 'set_member_name: no active membership for caller in %', p_click_id;
    end if;
end;
$$;

comment on function public.set_member_name(uuid, text) is
    'data-model.md §7.4 / §9.6 — sets the caller''s OWN member name in a Click as BASE64 CIPHERTEXT (sealed under the Click group key, decoded in-SQL into membership.member_name_ciphertext) and bumps member_name_version. is_member-gated; the client calls it only once it holds the group key. E2EE at rest.';

-- ===========================================================================
-- 4. set_pending_name — the PENDING name (under the inviter identity pubkey), join-time.
-- ===========================================================================
--
-- At join, the joiner stores pending_name_ciphertext on THEIR OWN pending membership in the invite's
-- Click. The name is ECIES-sealed under the inviter's identity public key (carried in the invite,
-- ADR-0011), so the admitting admin can see who they are admitting before the group key is shared.
-- Scoped to the caller's own membership in the invite's Click; a plaintext name is NEVER accepted.
create or replace function public.set_pending_name(
    p_invite_token       text,
    p_name_ciphertext_b64 text    -- base64 of ECIES(name) under the inviter's identity pubkey (decoded in-SQL)
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'set_pending_name: no authenticated principal';
    end if;
    if p_name_ciphertext_b64 is null or length(trim(p_name_ciphertext_b64)) = 0 then
        raise exception 'set_pending_name: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Resolve the Click from the invite token (no membership gate on the token — the joiner is not
    -- yet active; a live invite is the context). The write below is gated to the caller's OWN
    -- membership row in that Click, so it can only set its own pending name.
    select click_id into v_click_id
      from public.invite
     where id = p_invite_token::uuid;
    if not found then
        raise exception 'set_pending_name: invalid invite';
    end if;

    update public.membership
       set pending_name_ciphertext = decode(p_name_ciphertext_b64, 'base64')
     where click_id   = v_click_id
       and account_id = v_account_id
       and state      = 'pending';
    if not found then
        raise exception 'set_pending_name: no pending membership for caller in click %', v_click_id;
    end if;
end;
$$;

comment on function public.set_pending_name(text, text) is
    'data-model.md §7.4 / §9.6 — at join, stores the caller''s pending_name_ciphertext (ECIES-sealed under the inviter''s identity pubkey, ADR-0011; decoded in-SQL) on their OWN pending membership in the invite''s Click, so the admitting admin sees who they''re admitting before the group key is shared. Beta: inviter == admitting admin. E2EE at rest.';

-- ===========================================================================
-- 5. list_click_members — the CO-MEMBER read (member-gated, empty for non-members).
-- ===========================================================================
--
-- Lists each ACTIVE member of a Click with the membership flags + the member name as base64
-- ciphertext (decrypted client-side by a co-member with the held group key). is_member-gated INSIDE
-- the query: a non-member caller gets an EMPTY result (the roster is invisible to non-members), not
-- an error — matching list_pending_members' admin gate. (is_biometrically_enrolled is out of scope.)
create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id              uuid,
    is_admin                boolean,
    can_capture             boolean,
    member_name_ciphertext  text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version     integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_member gate inside the WHERE: a non-member caller gets no rows (the roster is invisible),
    -- rather than an error. The member name is base64 ciphertext (sealed under the group key); a
    -- co-member decrypts it client-side.
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. is_member-gated inside the query: a non-member gets an empty result.';

-- ===========================================================================
-- 6. list_pending_members — EXTEND to also return the pending name ciphertext.
-- ===========================================================================
--
-- The return type changes (adds pending_name_ciphertext), so the old function is dropped first.
-- Admin-gated inside the query (unchanged from 0017): a non-admin caller gets an empty result.
drop function if exists public.list_pending_members(uuid);

create or replace function public.list_pending_members(p_click_id uuid)
returns table (
    account_id              uuid,
    joined_at               timestamptz,
    pending_name_ciphertext text      -- base64 of the ECIES-sealed pending name, or NULL if not set
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_admin gate inside the WHERE: a non-admin caller gets no rows (the pending queue is invisible
    -- to non-admins), rather than an error. The pending name is base64 ciphertext (ECIES-sealed under
    -- the inviter's identity pubkey); the admitting admin (the inviter, in beta) decrypts it.
    select m.account_id,
           m.created_at,
           encode(m.pending_name_ciphertext, 'base64') as pending_name_ciphertext
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'pending'
      and public.is_admin(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_pending_members(uuid) is
    'data-model.md §7.4 / §9.6 / PROTOCOL.md §6.2 — lists accounts awaiting admission (state=pending) for the admin admit queue, now including pending_name_ciphertext (base64 of the ECIES-sealed pending name, decrypted by the admitting admin). is_admin-gated inside the query: a non-admin gets an empty result.';

-- ===========================================================================
-- 7. create_invite — EXTEND to accept + store the inviter name ciphertext.
-- ===========================================================================
--
-- Adds a trailing p_inviter_name_ciphertext param with a DEFAULT NULL, so the signature change is
-- backward-compatible: the old 2-arg call site still resolves (Postgres picks the defaulted overload)
-- and the iOS wrapper that does not pass a name keeps compiling. The inviter seals THEIR OWN name
-- under the Click group key (the invitee decrypts it from the link, ADR-0011). Admin-gated (unchanged).
--
-- NB: CREATE OR REPLACE cannot change a parameter list by ADDING a defaulted trailing param when an
-- overload with the shorter list already exists — Postgres would treat them as two overloads and the
-- call become ambiguous. So drop the prior (uuid, timestamptz) overload first, then create the new
-- (uuid, timestamptz, text) function; the defaulted text param preserves 2-arg call sites.
drop function if exists public.create_invite(uuid, timestamptz);

create or replace function public.create_invite(
    p_click_id                 uuid,
    p_expiry                   timestamptz default (now() + interval '7 days'),
    p_inviter_name_ciphertext  text default null   -- base64 of AES-256-GCM(inviter name) under the Click group key
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'create_invite: caller is not an admin of %', p_click_id;
    end if;
    insert into public.invite (click_id, created_by, expiry, inviter_name_ciphertext)
    values (
        p_click_id,
        auth.uid(),
        p_expiry,
        decode(nullif(p_inviter_name_ciphertext, ''), 'base64')   -- NULL ⇒ no inviter name attached
    )
    returning id into v_token;
    return v_token::text;
end;
$$;

comment on function public.create_invite(uuid, timestamptz, text) is
    'data-model.md §7.4 / §9.6 — mints a durable, revocable invite (is_admin-gated); returns the invite id as the shareable token. Now also stores inviter_name_ciphertext (base64 of the inviter''s name sealed under the Click group key, decoded in-SQL), so the invitee can see who invited them in the preview. The name param defaults to NULL so existing 2-arg callers compile.';

-- ===========================================================================
-- 8. peek_invite — EXTEND to return the inviter name ciphertext + the inviter pubkey.
-- ===========================================================================
--
-- The return type changes, so the old function is dropped first. BUILDS ON migration 0024's shape (the
-- latest peek_invite): the CLICK name stays the DERIVED non-PII 'Click <id-stub>' placeholder and the
-- Click NAME CIPHERTEXT is deliberately NOT returned (0024 closed that — it is useless without the
-- group key and only widens the surface). This migration ADDS exactly two columns:
--   * inviter_name_ciphertext — base64 of the inviter name sealed under the Click group key. Per the
--     §3.4 design the invitee holds the group key from the invite link (ADR-0011) and decrypts it;
--     where the link does not yet carry the key, the previewer fails closed (no inviter name) — no leak.
--   * inviter_identity_pubkey — the inviter's identity PUBLIC key (public by construction, §5.1). This
--     is the joiner's WRAP TARGET: at join the joiner ECIES-seals their pending name under it
--     (set_pending_name) so the admitting admin (the inviter, in beta) reads who they're admitting. It
--     makes the pubkey available WITHOUT a link-format change (the §3.4 design has it ride the link).
-- No is_member guard (a live token is the auth, unchanged from 0016/0024).
drop function if exists public.peek_invite(text);

create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id                 uuid,
    click_name_placeholder   text,  -- DERIVED non-PII 'Click <id-stub>' (never c.name; the previewer is not a member) — per 0024
    click_category           public.click_category,
    member_count             integer,
    inviter_name_ciphertext  text,  -- base64 of the inviter name sealed under the group key (decryptable from the link, ADR-0011)
    inviter_identity_pubkey  text   -- base64 of the inviter's identity PUBLIC key (public by construction; the joiner's wrap target)
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live, unrevoked, not-used-up
    -- invite token IS the authorisation. Returns no rows when the token is invalid. The CLICK name is
    -- the DERIVED non-PII id-stub (0024 — never c.name, never the ciphertext). The INVITER name
    -- ciphertext + the inviter's identity PUBLIC key are added (see header).
    select c.id                                                          as click_id,
           'Click ' || substr(replace(c.id::text, '-', ''), 1, 4)        as click_name_placeholder,
           c.category                                                    as click_category,
           (select count(*)::integer
              from public.membership m
             where m.click_id = c.id and m.state = 'active')             as member_count,
           encode(i.inviter_name_ciphertext, 'base64')                   as inviter_name_ciphertext,
           encode(a.identity_public_key, 'base64')                       as inviter_identity_pubkey
    from public.invite i
    join public.click c on c.id = i.click_id
    join public.account a on a.id = i.created_by
    where i.id = p_invite_token::uuid
      and i.revoked_at is null
      and i.expiry >= now()
      and (i.max_uses is null or i.used_count < i.max_uses)
      and c.archived_at is null;
$$;

comment on function public.peek_invite(text) is
    'data-model.md §7.4 / §9.6 — previews an invite before joining. The CLICK name stays the DERIVED non-PII ''Click <id-stub>'' placeholder (0024 — never c.name, never the Click-name ciphertext, which is useless to a non-member). Adds the INVITER name as base64 ciphertext (sealed under the group key, decryptable with the group key carried in the invite link, ADR-0011) so the invitee sees who invited them, and the inviter''s identity PUBLIC key (public by construction) as the joiner''s wrap target for the ECIES-sealed pending name (set_pending_name). An invalid/expired/revoked token yields no rows.';

-- ===========================================================================
-- 9. EXECUTE grants — authenticated only; revoke public + anon (match 0016/0017/0023 style).
-- ===========================================================================
revoke execute on function public.set_my_display_name(text)                       from public, anon;
grant  execute on function public.set_my_display_name(text)                        to authenticated;

revoke execute on function public.set_member_name(uuid, text)                     from public, anon;
grant  execute on function public.set_member_name(uuid, text)                      to authenticated;

revoke execute on function public.set_pending_name(text, text)                    from public, anon;
grant  execute on function public.set_pending_name(text, text)                     to authenticated;

revoke execute on function public.list_click_members(uuid)                        from public, anon;
grant  execute on function public.list_click_members(uuid)                         to authenticated;

revoke execute on function public.list_pending_members(uuid)                      from public, anon;
grant  execute on function public.list_pending_members(uuid)                        to authenticated;

revoke execute on function public.create_invite(uuid, timestamptz, text)          from public, anon;
grant  execute on function public.create_invite(uuid, timestamptz, text)           to authenticated;

revoke execute on function public.peek_invite(text)                               from public, anon;
grant  execute on function public.peek_invite(text)                                to authenticated;
