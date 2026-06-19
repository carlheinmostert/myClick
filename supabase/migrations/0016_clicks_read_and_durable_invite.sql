-- 0016_clicks_read_and_durable_invite.sql
--
-- Implements docs/data-model.md §7.4 (Family 3 — Click and membership): the
-- server read foundation (list_my_clicks, peek_invite) and the durable,
-- revocable, redemption-tracked invite that replaces the forgeable stateless
-- token minted in 0007.
--
-- Conventions (§7.1): idempotent, state-stamped; failures fail loud. Every RPC
-- is SECURITY DEFINER with an empty search_path, schema-qualified, EXECUTE
-- granted to authenticated only (revoked from public + anon). Reads are gated
-- by the membership join (list_my_clicks) or by a valid live invite token
-- (peek_invite — the invitee is not a member yet, so the token IS the auth).
--
-- The new public.invite table makes invites durable: the invite row's own random
-- id is the shareable token (unguessable, revocable via revoked_at, redemption
-- tracked via used_count). create_invite/join_click keep their existing
-- signatures (uuid,timestamptz)->text and (text)->uuid, so no iOS client change
-- is needed — only the token's content changes (a uuid string, not a base64 blob).
--
-- Additive + idempotent: create table if not exists + create or replace, so
-- re-applying over objects built piecemeal on the staging branch is a no-op.

-- ===========================================================================
-- FAMILY 3 — durable invite table (§7.4)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- public.invite — durable, revocable, redemption-tracked invite.
--   The row id IS the shareable token: a random, unguessable uuid the admin
--   shares out-of-band. peek_invite / join_click validate it; revoke_invite
--   stamps revoked_at to kill it. Deny-all RLS (no policies) — access only via
--   the SECURITY DEFINER RPCs, matching every other table (data-model.md §2 / §8.1).
-- ---------------------------------------------------------------------------
create table if not exists public.invite (
    -- The id is the shareable invite token: a random, unguessable uuid. The
    -- holder presents it to peek_invite / join_click; revoke_invite kills it.
    id          uuid primary key default gen_random_uuid(),
    click_id    uuid not null references public.click (id) on delete cascade,
    created_by  uuid not null references public.account (id) on delete cascade,
    expiry      timestamptz not null,
    -- null = unlimited (reusable). Reserved for the later single-use option;
    -- join_click already enforces it when non-null.
    max_uses    integer,
    used_count  integer not null default 0,
    -- null = live; revoke_invite stamps it.
    revoked_at  timestamptz,
    created_at  timestamptz not null default now()
);

create index if not exists invite_click_idx on public.invite (click_id);

-- Deny-all RLS with no policies — access only via the SECURITY DEFINER RPCs,
-- matching every other table (data-model.md §2 / §8.1).
alter table public.invite enable row level security;

-- ===========================================================================
-- FAMILY 3 — read foundation (§7.4)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- list_my_clicks()
--   Lists the caller's Clicks (active + pending memberships) with role + an
--   active-member count (§7.4). The server-side replacement for the device-local
--   activeClickID stamp. Membership join is the gate (no separate predicate).
-- ---------------------------------------------------------------------------
create or replace function public.list_my_clicks()
returns table (
    click_id     uuid,
    name         text,
    category     public.click_category,
    can_capture  boolean,
    is_admin     boolean,
    state        public.membership_state,
    member_count integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id,
           c.name,
           c.category,
           m.can_capture,
           m.is_admin,
           m.state,
           (select count(*)::integer
              from public.membership mm
             where mm.click_id = c.id and mm.state = 'active') as member_count
    from public.membership m
    join public.click c on c.id = m.click_id
    where m.account_id = auth.uid()
      and m.state in ('active', 'pending')
      and c.archived_at is null
    order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 — lists the caller''s Clicks (active+pending memberships) with role + member count. The server-side replacement for the device-local activeClickID stamp.';

revoke execute on function public.list_my_clicks() from public, anon;
grant  execute on function public.list_my_clicks() to authenticated;

-- ---------------------------------------------------------------------------
-- peek_invite(invite_token)
--   Previews the Click behind an invite token (name/category/member count) for
--   the join screen, without joining (§7.4). No is_member guard: the invitee is
--   not a member yet — a valid, live, unrevoked, not-used-up token IS the
--   authorisation. Empty result = invalid/expired/revoked/used-up invite.
-- ---------------------------------------------------------------------------
create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id      uuid,
    click_name    text,
    click_category public.click_category,
    member_count  integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live,
    -- unrevoked, not-used-up invite token is the authorisation. Returns no rows
    -- when the token is invalid — the client shows "this invite is no longer
    -- valid" on an empty result.
    select c.id,
           c.name,
           c.category,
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
    'data-model.md §7.4 — previews the Click behind an invite token (name/category/member count) for the join screen, without joining. Empty result = invalid/expired/revoked invite.';

revoke execute on function public.peek_invite(text) from public, anon;
grant  execute on function public.peek_invite(text) to authenticated;

-- ===========================================================================
-- FAMILY 3 — durable invite RPCs (§7.4)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- create_invite(click_id, expiry) — v2, durable.
--   Mints a durable, revocable invite row (is_admin-gated) and returns its id as
--   the shareable token (§7.4). Replaces the stateless forgeable token from 0007.
--   Signature (uuid, timestamptz)->text is unchanged, so the iOS wrapper is
--   untouched — only the token's content changes (a uuid string, not base64).
-- ---------------------------------------------------------------------------
create or replace function public.create_invite(
    p_click_id uuid,
    p_expiry   timestamptz default (now() + interval '7 days')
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
    insert into public.invite (click_id, created_by, expiry)
    values (p_click_id, auth.uid(), p_expiry)
    returning id into v_token;
    return v_token::text;
end;
$$;

comment on function public.create_invite(uuid, timestamptz) is
    'data-model.md §7.4 — mints a durable, revocable invite (is_admin-gated); returns the invite id as the shareable token. Replaces the stateless forgeable token.';

revoke execute on function public.create_invite(uuid, timestamptz) from public, anon;
grant  execute on function public.create_invite(uuid, timestamptz) to authenticated;

-- ---------------------------------------------------------------------------
-- revoke_invite(invite_token)
--   Admin kills an invite (§7.4). Admin-gated on the invite's Click; idempotent
--   (re-revoke is a no-op). A revoked invite fails peek_invite and join_click.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_invite(p_invite_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id
      from public.invite
     where id = p_invite_token::uuid;
    if not found then
        raise exception 'revoke_invite: invalid invite';
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'revoke_invite: caller is not an admin of %', v_click_id;
    end if;
    update public.invite
       set revoked_at = now()
     where id = p_invite_token::uuid
       and revoked_at is null;  -- idempotent: re-revoke is a no-op
end;
$$;

comment on function public.revoke_invite(text) is
    'data-model.md §7.4 — revokes an invite (is_admin-gated; idempotent). A revoked invite fails peek_invite and join_click.';

revoke execute on function public.revoke_invite(text) from public, anon;
grant  execute on function public.revoke_invite(text) to authenticated;

-- ---------------------------------------------------------------------------
-- join_click(invite_token) — v2, durable-invite-validated.
--   Joins a Click via a durable invite token; mints an ACTIVE membership (D4 —
--   no admin-admit gate this slice) and increments the invite's used_count on a
--   new join (§7.4). Validates the token is live (unrevoked, unexpired, not
--   used-up) and the Click is not archived. Idempotent: a voluntary leaver
--   ('left') is reactivated; an admin-removed ('removed') member stays removed
--   (cannot self-rejoin); 'active'/'pending' are left unchanged. Signature
--   (text)->uuid is unchanged — the iOS joinClick wrapper is untouched.
-- ---------------------------------------------------------------------------
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    select * into v_invite from public.invite where id = p_invite_token::uuid;
    if not found then
        raise exception 'join_click: invalid invite';
    end if;
    if v_invite.revoked_at is not null then
        raise exception 'join_click: invite revoked';
    end if;
    if v_invite.expiry < now() then
        raise exception 'join_click: invite expired';
    end if;
    if v_invite.max_uses is not null and v_invite.used_count >= v_invite.max_uses then
        raise exception 'join_click: invite fully used';
    end if;
    if not exists (
        select 1 from public.click c
         where c.id = v_invite.click_id and c.archived_at is null
    ) then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    -- Mint membership ACTIVE on a fresh join (D4 — no admin-admit gate this slice).
    -- A voluntary leaver ('left') re-joining is reactivated; an admin-removed
    -- ('removed') member stays removed (cannot self-rejoin); 'active'/'pending'
    -- are left unchanged (idempotent).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_invite.click_id, false, false, 'active')
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'active'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    -- Count a redemption only on a genuinely new membership (xmax = 0 ⇒ INSERT).
    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    return v_membership_id;
end;
$$;

comment on function public.join_click(text) is
    'data-model.md §7.4 — joins a Click via a durable invite token; mints an ACTIVE membership (idempotent; left→reactivated, removed→stays removed) and increments the invite''s used_count on a new join.';

revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;
