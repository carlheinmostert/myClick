-- 0017_membership_admit_and_pending.sql
--
-- Realigns Click membership to PROTOCOL.md §6.2: a join is PENDING, an admin
-- admits, and admission distributes the group key. Reverses the auto-join (mint
-- ACTIVE) shortcut taken in 0016 (D4 — "no admin-admit gate this slice"). See
-- docs/adr/0011 for the decision record.
--
-- The two-sided membership grant is a legal-correctness requirement: an admin
-- can't drop someone into a biometric-recognition roster, nor can a joiner
-- enter it, without the admin's explicit admission. join_click now mints a
-- PENDING membership; list_pending_members surfaces the queue to the admin;
-- admit_member flips PENDING → ACTIVE. The actual group-key DISTRIBUTION is the
-- admin device's job (client-side GroupKeyService + distribute_group_key, which
-- already exists) — admit_member only flips the membership state; no crypto in SQL.
--
-- Conventions (data-model.md §7.1): idempotent, state-stamped; failures fail
-- loud. Every RPC is SECURITY DEFINER with an empty search_path, schema-qualified,
-- EXECUTE granted to authenticated only (revoked from public + anon). Admin-gated
-- RPCs use public.is_admin(click_id): list_pending_members returns empty for a
-- non-admin (guard inside the query); admit_member raises for a non-admin.
--
-- Additive + idempotent: create or replace only, so re-applying over objects
-- built piecemeal on the staging branch is a no-op.

-- ===========================================================================
-- FAMILY 3 — admit-gated membership (PROTOCOL.md §6.2 / data-model.md §7.4)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- join_click(invite_token) — v3, admit-gated.
--   Joins a Click via a durable invite token; mints a PENDING membership
--   (admission is admin-gated per PROTOCOL.md §6.2 — an admin admits later,
--   which distributes the group key) and increments the invite's used_count on
--   a new join (§7.4). Validates the token is live (unrevoked, unexpired, not
--   used-up) and the Click is not archived. Idempotent: a voluntary leaver
--   ('left') re-joining returns to 'pending' (must be re-admitted); an
--   admin-removed ('removed') member stays removed (cannot self-rejoin);
--   'active'/'pending' are left unchanged. Signature (text)->uuid is unchanged —
--   the iOS joinClick wrapper is untouched.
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

    -- Mint membership PENDING on a fresh join (PROTOCOL.md §6.2 — admission is
    -- admin-gated; an admin admits later, which distributes the group key).
    -- A voluntary leaver ('left') re-joining returns to 'pending' (must be
    -- re-admitted); an admin-removed ('removed') member stays removed (cannot
    -- self-rejoin); 'active'/'pending' are left unchanged (idempotent).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_invite.click_id, false, false, 'pending')
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'pending'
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
    'data-model.md §7.4 / PROTOCOL.md §6.2 — joins a Click via a durable invite token; mints a PENDING membership (admission is admin-gated — an admin admits later, distributing the group key; idempotent: left→pending, removed→stays removed) and increments the invite''s used_count on a new join.';

revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;

-- ---------------------------------------------------------------------------
-- list_pending_members(click_id)
--   Lists the accounts awaiting admission to a Click (state='pending') for the
--   admin's admit queue (data-model.md §7.4 / PROTOCOL.md §6.2). is_admin-gated
--   inside the query: a non-admin caller gets an empty result (no error), so the
--   queue is invisible to non-admins. Returns the account id + when they joined.
-- ---------------------------------------------------------------------------
create or replace function public.list_pending_members(p_click_id uuid)
returns table (
    account_id uuid,
    joined_at  timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    -- is_admin gate inside the WHERE: a non-admin caller gets no rows (the
    -- pending queue is invisible to non-admins), rather than an error.
    select m.account_id,
           m.created_at
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'pending'
      and public.is_admin(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_pending_members(uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 — lists accounts awaiting admission to a Click (state=pending) for the admin admit queue. is_admin-gated inside the query: a non-admin caller gets an empty result.';

revoke execute on function public.list_pending_members(uuid) from public, anon;
grant  execute on function public.list_pending_members(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- admit_member(click_id, account_id)
--   Admits a pending member: flips their membership state pending → active
--   (data-model.md §7.4 / PROTOCOL.md §6.2). is_admin-gated (raises for a
--   non-admin). Idempotent: a non-pending member (already active, left, removed,
--   or non-existent) is a silent no-op — the predicated UPDATE matches no rows.
--   NOTE: the actual group-key DISTRIBUTION is the admin device's job
--   (client-side GroupKeyService + distribute_group_key, which already exists);
--   this RPC only flips the membership state — no crypto in SQL.
-- ---------------------------------------------------------------------------
create or replace function public.admit_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'admit_member: caller is not an admin of %', p_click_id;
    end if;

    -- Idempotent: a non-pending member (already active / left / removed / absent)
    -- matches no rows and is a silent no-op. Admission flips pending → active;
    -- the admin device then distributes the group key.
    update public.membership
       set state = 'active'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'pending';
end;
$$;

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 — admits a pending member (state pending→active; is_admin-gated; idempotent no-op for a non-pending member). The group-key distribution is the admin device''s job (GroupKeyService + distribute_group_key); this RPC only flips the membership state.';

revoke execute on function public.admit_member(uuid, uuid) from public, anon;
grant  execute on function public.admit_member(uuid, uuid) to authenticated;
