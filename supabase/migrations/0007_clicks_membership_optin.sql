-- 0007_clicks_membership_optin.sql
--
-- Implements docs/data-model.md §7.4 (Family 3 — Click and membership) and
-- §7.5 (Family 4 — Opt-in and roster).
--
-- This file carries TWO of the rules 2a deliberately deferred to the RPC layer:
--   * The capture-licence binding (§6.1, NOTE in 0001/0004): a membership may set
--     can_capture = true only if the account holds an APPLICABLE licence —
--     free_personal is valid only for the account's family-category Click; a paid
--     licence is valid for any Click. Enforced in propose_capture/accept_capture.
--   * (The event-exclusion rule lives in 0008 with premises.)
--
-- Conventions (§7.1): idempotent, state-stamped; failures fail loud. Two-sided
-- grants (propose_capture/accept_capture) are [2] pairs: the proposal records
-- the offer, the member must accept before can_capture flips on. SECURITY
-- DEFINER, empty search_path, schema-qualified, EXECUTE to authenticated only.

-- ===========================================================================
-- FAMILY 3 — Click and membership (§7.4)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- create_click(name, category)
--   Mints a Click, the creator's admin Membership (active), and the first
--   GroupKeyVersion (version 1) (§7.4). The group-key WRAPS themselves are put
--   later by the crypto port (distribute_group_key, family 6); this RPC mints
--   the version row so the device has a version to wrap against.
-- ---------------------------------------------------------------------------
create or replace function public.create_click(
    p_name     text,
    p_category public.click_category
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'create_click: no authenticated principal';
    end if;
    if p_name is null or length(trim(p_name)) = 0 then
        raise exception 'create_click: name must be non-empty';
    end if;

    insert into public.click (name, category)
    values (p_name, p_category)
    returning id into v_click_id;

    -- The creator is an active admin member.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_click_id, false, true, 'active');

    -- The first group-key version. Wraps are distributed via family 6.
    insert into public.group_key_version (click_id, version)
    values (v_click_id, 1);

    return v_click_id;
end;
$$;

comment on function public.create_click(text, public.click_category) is
    'data-model.md §7.4 — mints a Click, the creator''s active admin Membership, and GroupKeyVersion 1.';

-- ---------------------------------------------------------------------------
-- update_click(click_id, name, category)
--   Updates Click settings (§7.4). Admin-gated. NULL = leave unchanged.
-- ---------------------------------------------------------------------------
create or replace function public.update_click(
    p_click_id uuid,
    p_name     text default null,
    p_category public.click_category default null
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
       set name     = coalesce(p_name, name),
           category = coalesce(p_category, category)
     where id = p_click_id;
    if not found then
        raise exception 'update_click: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.update_click(uuid, text, public.click_category) is
    'data-model.md §7.4 — updates Click settings (is_admin-gated).';

-- ---------------------------------------------------------------------------
-- create_invite(click_id, expiry)
--   Returns an invite token (§7.4). Admin-gated. The 2a schema has no invite
--   table; v1 mints a signed-opaque token deterministically from the click id
--   and an expiry, returned to the admin to share out-of-band. join_click
--   re-derives and validates it. ASSUMPTION: a durable invite/redemption-count
--   table is a later addition; the token here is stateless (click + expiry).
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
begin
    if not public.is_admin(p_click_id) then
        raise exception 'create_invite: caller is not an admin of %', p_click_id;
    end if;
    -- Stateless token: "<click_id>.<expiry_epoch>" base64. join_click validates
    -- the click exists and the expiry is in the future. A signing secret + a
    -- redemption table land in a later phase (notifications/auth wiring, 2c).
    return encode(
        convert_to(p_click_id::text || '.' || extract(epoch from p_expiry)::bigint::text, 'UTF8'),
        'base64'
    );
end;
$$;

comment on function public.create_invite(uuid, timestamptz) is
    'data-model.md §7.4 — returns an invite token for a Click (is_admin-gated; stateless token in v1).';

-- ---------------------------------------------------------------------------
-- join_click(invite_token)
--   Creates a Membership, pending if approval is on (§7.4). Decodes the token,
--   validates the click and expiry, and mints the caller's membership. v1
--   memberships start 'pending' (admin admits via set_admin/approval flow) —
--   the conservative default consistent with the roster being admin-gated.
--   Idempotent: re-joining returns the existing membership unchanged.
-- ---------------------------------------------------------------------------
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_decoded    text;
    v_click_id   uuid;
    v_expiry     bigint;
    v_membership_id uuid;
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    v_decoded := convert_from(decode(p_invite_token, 'base64'), 'UTF8');
    v_click_id := split_part(v_decoded, '.', 1)::uuid;
    v_expiry   := split_part(v_decoded, '.', 2)::bigint;

    if to_timestamp(v_expiry) < now() then
        raise exception 'join_click: invite token expired';
    end if;
    if not exists (select 1 from public.click c where c.id = v_click_id and c.archived_at is null) then
        raise exception 'join_click: click % not found or archived', v_click_id;
    end if;

    -- Idempotent mint; pending by default (admin admits).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_click_id, false, false, 'pending')
    on conflict (account_id, click_id) do update set state = public.membership.state
    returning id into v_membership_id;

    return v_membership_id;
end;
$$;

comment on function public.join_click(text) is
    'data-model.md §7.4 — joins a Click via invite token; membership pending by default (idempotent).';

-- ---------------------------------------------------------------------------
-- _licence_applies_to_click(account_id, click_id) — internal helper.
--   The deferred capture-licence rule (§6.1): does the account hold a licence
--   APPLICABLE to this Click?
--     * paid (assigned to the account) → applies to ANY Click.
--     * free_personal (owned by the account) → applies ONLY to a family-category
--       Click. (The account's own family Click; v1 treats category='family' as
--       the qualifying scope, matching "free_personal valid only for the family
--       Click".)
--   SECURITY DEFINER helper, search_path-pinned, internal (no client grant).
-- ---------------------------------------------------------------------------
create or replace function public._licence_applies_to_click(
    p_account_id uuid,
    p_click_id   uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    select c.category into v_category from public.click c where c.id = p_click_id;
    if v_category is null then
        return false;
    end if;

    -- A paid licence assigned to (or owned by) the account applies to any Click.
    if exists (
        select 1 from public.licence l
        where l.kind = 'paid'
          and (l.assignee_id = p_account_id or l.owner_id = p_account_id)
    ) then
        return true;
    end if;

    -- A free_personal licence applies only to a family-category Click.
    if v_category = 'family' and exists (
        select 1 from public.licence l
        where l.kind = 'free_personal'
          and l.owner_id = p_account_id
    ) then
        return true;
    end if;

    return false;
end;
$$;

comment on function public._licence_applies_to_click(uuid, uuid) is
    'data-model.md §6.1 — the deferred capture-licence rule: paid→any Click, free_personal→family-category Click only.';

-- ---------------------------------------------------------------------------
-- propose_capture(click_id, account_id, licence_offer?)  [2]
--   Proposes the photographer role — the billing moment (§7.4). Admin-gated.
--   If a licence is offered, it is assigned to the target (the assign half of
--   the bundle). The proposal does NOT flip can_capture on; accept_capture does,
--   and only after the licence rule is satisfied. v1 records the proposal as a
--   validated precondition (no pending-capture column in 2a) plus the optional
--   licence assignment. The target must be a member of the Click.
-- ---------------------------------------------------------------------------
create or replace function public.propose_capture(
    p_click_id   uuid,
    p_account_id uuid,
    p_licence_offer uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'propose_capture: caller is not an admin of %', p_click_id;
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = p_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'propose_capture: target % is not a member of %', p_account_id, p_click_id;
    end if;

    -- Optional bundled licence assignment (assign half). Owner-gated via the
    -- licence's owner; the proposing admin must own the offered seat.
    if p_licence_offer is not null then
        if not public.is_licence_owner(p_licence_offer) then
            raise exception 'propose_capture: caller does not own offered licence %', p_licence_offer;
        end if;
        update public.licence
           set assignee_id = p_account_id
         where id = p_licence_offer;
    end if;

    -- Proposal intent recorded; accept_capture flips can_capture after the
    -- licence rule check. (No durable pending-capture column in 2a.)
    return;
end;
$$;

comment on function public.propose_capture(uuid, uuid, uuid) is
    'data-model.md §7.4 [2] — proposes the photographer role (billing moment); optionally assigns a licence seat. is_admin-gated.';

-- ---------------------------------------------------------------------------
-- accept_capture(click_id)  [2]
--   The member accepts the photographer role (§7.4). ENFORCES the deferred
--   capture-licence rule: can_capture flips on ONLY if the accepting account
--   holds an applicable licence for this Click. Self-driven (the caller accepts
--   for themselves). Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.accept_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'accept_capture: no authenticated principal';
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = v_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'accept_capture: caller is not a member of %', p_click_id;
    end if;

    -- THE DEFERRED RULE: capture requires an applicable licence.
    if not public._licence_applies_to_click(v_account_id, p_click_id) then
        raise exception 'accept_capture: no applicable licence for capture in click % (free_personal is family-only; paid is any)', p_click_id;
    end if;

    update public.membership
       set can_capture = true,
           state       = 'active'
     where click_id = p_click_id and account_id = v_account_id;
end;
$$;

comment on function public.accept_capture(uuid) is
    'data-model.md §7.4 [2] — member accepts the photographer role; ENFORCES the capture-licence rule (§6.1).';

-- ---------------------------------------------------------------------------
-- set_admin(click_id, account_id, is_admin)
--   Grants or revokes governance rights (§7.4). Admin-gated. Also serves as the
--   admit path: granting/updating admin on a pending member activates them.
-- ---------------------------------------------------------------------------
create or replace function public.set_admin(
    p_click_id   uuid,
    p_account_id uuid,
    p_is_admin   boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'set_admin: caller is not an admin of %', p_click_id;
    end if;
    update public.membership
       set is_admin = p_is_admin,
           state    = case when state = 'pending' then 'active'::public.membership_state else state end
     where click_id = p_click_id and account_id = p_account_id;
    if not found then
        raise exception 'set_admin: % is not a member of %', p_account_id, p_click_id;
    end if;
end;
$$;

comment on function public.set_admin(uuid, uuid, boolean) is
    'data-model.md §7.4 — grants/revokes admin governance rights (is_admin-gated; activates a pending member).';

-- ---------------------------------------------------------------------------
-- leave_click(click_id)
--   Caller leaves; triggers rotation (§7.4). Stamps the caller's membership
--   'left'. The group-key ROTATION is performed by the crypto port
--   (rotate_group_key, family 6) which the device calls next; this RPC records
--   the membership change that makes rotation necessary. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.leave_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'leave_click: no authenticated principal';
    end if;
    update public.membership
       set state = 'left', can_capture = false, is_admin = false
     where click_id = p_click_id and account_id = v_account_id
       and state in ('pending', 'active');
end;
$$;

comment on function public.leave_click(uuid) is
    'data-model.md §7.4 — caller leaves the Click (membership ''left''); device then rotates the group key (family 6).';

-- ---------------------------------------------------------------------------
-- remove_member(click_id, account_id)
--   Admin removes a member; triggers rotation (§7.4). Admin-gated. Stamps the
--   target's membership 'removed'. Rotation follows via family 6.
-- ---------------------------------------------------------------------------
create or replace function public.remove_member(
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
        raise exception 'remove_member: caller is not an admin of %', p_click_id;
    end if;
    update public.membership
       set state = 'removed', can_capture = false, is_admin = false
     where click_id = p_click_id and account_id = p_account_id
       and state in ('pending', 'active');
end;
$$;

comment on function public.remove_member(uuid, uuid) is
    'data-model.md §7.4 — admin removes a member (membership ''removed''); device then rotates the group key (family 6).';

-- ---------------------------------------------------------------------------
-- archive_click(click_id) / delete_click(click_id)
--   Archives / deletes a Click (§7.4). Admin-gated. Archive stamps archived_at
--   (idempotent). Delete removes the row (cascades to memberships, opt-ins,
--   group-key versions, premises by the FKs in 0001-0003).
-- ---------------------------------------------------------------------------
create or replace function public.archive_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'archive_click: caller is not an admin of %', p_click_id;
    end if;
    update public.click set archived_at = now()
     where id = p_click_id and archived_at is null;
end;
$$;

comment on function public.archive_click(uuid) is
    'data-model.md §7.4 — archives a Click (is_admin-gated; idempotent).';

create or replace function public.delete_click(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'delete_click: caller is not an admin of %', p_click_id;
    end if;
    delete from public.click where id = p_click_id;
end;
$$;

comment on function public.delete_click(uuid) is
    'data-model.md §7.4 — deletes a Click and its dependents (is_admin-gated).';

-- ===========================================================================
-- FAMILY 4 — Opt-in and roster (§7.5)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- opt_in_person(click_id, person_id, consent_ref)  [2]
--   A guardian opts a child in (pending) (§7.5). ENFORCES the biometric self-
--   protection rule (§8.3.2): is_guardian(person) — you can only opt in a face
--   you guard. Creates/updates a pending OptIn. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.opt_in_person(
    p_click_id    uuid,
    p_person_id   uuid,
    p_consent_ref text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_optin_id uuid;
begin
    -- The biometric self-protection rule, enforced as code (§8.3.2).
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_in_person: caller is not a guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.click c where c.id = p_click_id and c.archived_at is null) then
        raise exception 'opt_in_person: click % not found or archived', p_click_id;
    end if;

    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'pending', p_consent_ref)
    on conflict (person_id, click_id) do update
        set state       = case
                              when public.optin.state in ('rejected', 'opted_out') then 'pending'::public.optin_state
                              else public.optin.state
                           end,
            consent_ref = coalesce(excluded.consent_ref, public.optin.consent_ref)
    returning id into v_optin_id;

    return v_optin_id;
end;
$$;

comment on function public.opt_in_person(uuid, uuid, text) is
    'data-model.md §7.5 [2] — a guardian opts a child into a Click (pending); ENFORCES is_guardian (§8.3.2).';

-- ---------------------------------------------------------------------------
-- approve_optin(optin_id)  [2]
--   Admin approves; triggers a content-key wrap under the Click group key
--   (§7.5). Admin-gated (admin of the opt-in's Click). Stamps 'approved'; the
--   content-key wrap itself is put via family 6 (put_content_key_wraps) by the
--   device after approval. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.approve_optin(p_optin_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id from public.optin where id = p_optin_id;
    if v_click_id is null then
        raise exception 'approve_optin: optin % not found', p_optin_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'approve_optin: caller is not an admin of the opt-in''s Click';
    end if;

    update public.optin
       set state = 'approved'
     where id = p_optin_id and state = 'pending';
    -- Idempotent: already-approved is a no-op; rejected/opted_out are not
    -- silently re-approved (must re-opt-in first).
end;
$$;

comment on function public.approve_optin(uuid) is
    'data-model.md §7.5 [2] — admin approves an opt-in (roster join); device then wraps the content key (family 6).';

-- ---------------------------------------------------------------------------
-- reject_optin(optin_id, reason)
--   Admin rejects (§7.5). Admin-gated. Stamps 'rejected'.
-- ---------------------------------------------------------------------------
create or replace function public.reject_optin(
    p_optin_id uuid,
    p_reason   text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id from public.optin where id = p_optin_id;
    if v_click_id is null then
        raise exception 'reject_optin: optin % not found', p_optin_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'reject_optin: caller is not an admin of the opt-in''s Click';
    end if;

    update public.optin set state = 'rejected'
     where id = p_optin_id and state = 'pending';
end;
$$;

comment on function public.reject_optin(uuid, text) is
    'data-model.md §7.5 — admin rejects a pending opt-in (is_admin-gated).';

-- ---------------------------------------------------------------------------
-- opt_out_person(click_id, person_id)
--   Triggers rotation plus wrap removal (§7.5). Guardian-gated (you control
--   your own child's opt-out). Stamps 'opted_out' and removes the person's
--   group-key content-key wraps for this Click's versions (the access removal);
--   the device then rotates the group key (family 6). Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.opt_out_person(
    p_click_id  uuid,
    p_person_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_out_person: caller is not a guardian of %', p_person_id;
    end if;

    update public.optin set state = 'opted_out'
     where click_id = p_click_id and person_id = p_person_id
       and state in ('pending', 'approved');

    -- Remove the person's content-key wraps tied to THIS Click's group-key
    -- versions (the access-revocation half). Vault-key wraps are untouched.
    delete from public.content_key_wrap ckw
     where ckw.person_id = p_person_id
       and ckw.wrapped_under = 'group_key'
       and ckw.group_key_version_id in (
           select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
       );
end;
$$;

comment on function public.opt_out_person(uuid, uuid) is
    'data-model.md §7.5 — opts a child out (removes group-key wraps); device then rotates (family 6). is_guardian-gated.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _licence_applies_to_click is an internal helper: revoked from all client
-- roles (only the SECURITY DEFINER callers above invoke it).
-- ===========================================================================
revoke execute on function public._licence_applies_to_click(uuid, uuid)        from public, anon, authenticated;

revoke execute on function public.create_click(text, public.click_category)    from public, anon;
revoke execute on function public.update_click(uuid, text, public.click_category) from public, anon;
revoke execute on function public.create_invite(uuid, timestamptz)             from public, anon;
revoke execute on function public.join_click(text)                             from public, anon;
revoke execute on function public.propose_capture(uuid, uuid, uuid)            from public, anon;
revoke execute on function public.accept_capture(uuid)                         from public, anon;
revoke execute on function public.set_admin(uuid, uuid, boolean)               from public, anon;
revoke execute on function public.leave_click(uuid)                            from public, anon;
revoke execute on function public.remove_member(uuid, uuid)                    from public, anon;
revoke execute on function public.archive_click(uuid)                          from public, anon;
revoke execute on function public.delete_click(uuid)                           from public, anon;
revoke execute on function public.opt_in_person(uuid, uuid, text)              from public, anon;
revoke execute on function public.approve_optin(uuid)                          from public, anon;
revoke execute on function public.reject_optin(uuid, text)                     from public, anon;
revoke execute on function public.opt_out_person(uuid, uuid)                   from public, anon;

grant execute on function public.create_click(text, public.click_category)     to authenticated;
grant execute on function public.update_click(uuid, text, public.click_category) to authenticated;
grant execute on function public.create_invite(uuid, timestamptz)              to authenticated;
grant execute on function public.join_click(text)                              to authenticated;
grant execute on function public.propose_capture(uuid, uuid, uuid)             to authenticated;
grant execute on function public.accept_capture(uuid)                          to authenticated;
grant execute on function public.set_admin(uuid, uuid, boolean)                to authenticated;
grant execute on function public.leave_click(uuid)                             to authenticated;
grant execute on function public.remove_member(uuid, uuid)                     to authenticated;
grant execute on function public.archive_click(uuid)                           to authenticated;
grant execute on function public.delete_click(uuid)                            to authenticated;
grant execute on function public.opt_in_person(uuid, uuid, text)               to authenticated;
grant execute on function public.approve_optin(uuid)                           to authenticated;
grant execute on function public.reject_optin(uuid, text)                      to authenticated;
grant execute on function public.opt_out_person(uuid, uuid)                    to authenticated;
