-- 0055_receive_scope_category_default.sql
--
-- RECEIVE-SCOPE CATEGORY DEFAULT — a NEW member's default stream-receive posture
-- now follows the Click's category instead of a flat 'mine'.
--
--   * peer   -> 'all'  : a peer Click is a SYMMETRIC trust cohort (co-parents, a
--                        class parent group). A new member should receive the WHOLE
--                        stream by default — the shared-album model.
--   * school -> 'mine' : a school Click is ASYMMETRIC. An ordinary parent should
--                        receive only their OWN people's photos out of a roster of
--                        hundreds; staff opt up to 'all' via set_receive_scope (the
--                        asymmetric Click-shape gate already enforces staff-only 'all').
--   * family -> 'mine' : a family Click does NOT stream at all (set_streaming_enabled
--                        rejects it — a family photo goes to Apple Photos only), so its
--                        receive default is moot; left at the safe 'mine'.
--
-- This REPLACES the two membership-minting RPCs (create_click for the founder,
-- join_click for a joiner) so the INSERT sets receive_scope from the category. It
-- does NOT change the column DEFAULT (migration 0052's 'mine'), which stays the
-- fail-closed backstop for any insert path that does not name receive_scope.
--
-- NUMBERING / KNOWN DRIFT. The staging branch tops at 0053; 0054 is the
-- group-key-vault-escrow migration (feat/group-key-vault-escrow-495, applied to
-- staging out of band). This file is 0055 to sit one past 0054 and avoid a
-- collision when the branches reconcile.
--
-- PROD-SAFE / NO BACKFILL HERE. Like 0052, this migration does NOT rewrite any
-- existing membership row — only NEW members minted after it get the category
-- default. Existing rows are backfilled SEPARATELY on staging by the parent (a
-- deliberate, env-scoped data op), so promoting this to prod never silently flips
-- a live member's receive posture.
--
-- Also corrects the membership.receive_scope column comment: the 0052 comment
-- claimed "'all' = school-category Clicks only", which CONTRADICTS the enforced
-- set_receive_scope rule. The real rule: 'all' is open to symmetric (family/peer)
-- Clicks; in an asymmetric school Click only staff (is_admin or can_capture) may
-- take it.
--
-- Conventions (0006 §7.1, mirrored from 0007/0052): SECURITY DEFINER, pinned empty
-- search_path with schema-qualified identifiers, EXECUTE authenticated-only. Both
-- functions are CREATE OR REPLACE preserving every prior line verbatim; only the
-- receive_scope assignment (and join_click's category read) are added.

-- ===========================================================================
-- 1. create_click — the founder's membership defaults receive_scope by category
-- ===========================================================================
create or replace function public.create_click(p_name_ciphertext text, p_category public.click_category)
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

    return v_click_id;
end;
$function$;

-- ===========================================================================
-- 2. join_click — a FRESH joiner's membership defaults receive_scope by category
-- ===========================================================================
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
    v_category      public.click_category;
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

    -- Resolve the Click + its category in one read; absent/archived => raise (not silent).
    -- (Replaces the prior EXISTS check; the category drives the receive_scope default below.)
    select c.category into v_category
      from public.click c
     where c.id = v_invite.click_id and c.archived_at is null;
    if not found then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    -- Mint membership PENDING on a fresh join (PROTOCOL.md §6.2 — admission is
    -- admin-gated; an admin admits later, which distributes the group key).
    -- A voluntary leaver ('left') re-joining returns to 'pending' (must be
    -- re-admitted); an admin-removed ('removed') member stays removed (cannot
    -- self-rejoin); 'active'/'pending' are left unchanged (idempotent).
    -- receive_scope on a FRESH join follows the category (migration 0055): peer -> 'all'
    -- (symmetric whole-stream cohort); school/family -> 'mine' (a school's ordinary feed is
    -- own-people only — the asymmetric gate caps a non-staff member at 'mine' regardless;
    -- family does not stream). A re-joining member KEEPS their prior receive_scope: the
    -- conflict path updates only state, never receive_scope.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope)
    values (
        v_account_id, v_invite.click_id, false, false, 'pending',
        case when v_category = 'peer' then 'all'::public.receive_scope
             else 'mine'::public.receive_scope end
    )
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'pending'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    -- Count a redemption only on a genuinely new membership (xmax = 0 => INSERT).
    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    return v_membership_id;
end;
$function$;

-- ===========================================================================
-- 3. Correct the membership.receive_scope column comment (0052's was stale)
-- ===========================================================================
comment on column public.membership.receive_scope is
    'data-model.md §7.4 / PROTOCOL.md §11 — how much of a Click''s stream this member RECEIVES: off (nothing) | mine (only photos of the member''s own people) | all (every streamed photo). Set by the member via set_receive_scope. The ''all'' firehose is open to SYMMETRIC (family/peer) Clicks; in an ASYMMETRIC school Click only staff (is_admin or can_capture) may take it — an ordinary parent is capped at ''mine''. DEFAULT on a NEW membership follows the Click category (migration 0055): peer -> ''all'' (symmetric trust cohort), school/family -> ''mine''. The column DEFAULT (migration 0052, ''mine'') is the fail-closed backstop. Existing rows are unchanged by 0055.';

-- ===========================================================================
-- 4. EXECUTE grants — authenticated only; revoke public + anon (0052 style).
--    (CREATE OR REPLACE preserves privileges; re-issued here for explicitness.)
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category) from public, anon;
grant  execute on function public.create_click(text, public.click_category)  to authenticated;

revoke execute on function public.join_click(text)                          from public, anon;
grant  execute on function public.join_click(text)                           to authenticated;
