-- 0026_capture_eligibility_by_acl.sql
--
-- DECOUPLE capture ELIGIBILITY (the Click's ACL shape) from capture LICENCE (a deferred billing
-- gate). Implements docs/data-model.md §6.1 / §7.4 — see also docs/adr/0012.
--
-- ---------------------------------------------------------------------------------------------
-- THE BUG THIS FIXES
-- ---------------------------------------------------------------------------------------------
-- Recognition is the premises-scoped UNION of every Click the photographer can capture under
-- (data-model.md §7.5; the camera keeps only list_my_clicks rows where can_capture = true AND
-- state = 'active'). A Click that contributes nothing because can_capture = false is silently
-- excluded, and its people are blurred (fail-closed).
--
-- can_capture was FALSE for EVERY membership in the database — including each account's OWN
-- family Click — for two reasons, both introduced in 0007:
--   1. create_click hard-coded the creator's membership to can_capture = false.
--   2. accept_capture only flips can_capture = true when _licence_applies_to_click() passes — the
--      DEFERRED billing/licence rule (§6.1: free_personal -> family only; paid -> any Click). No
--      billing / StoreKit / licence machinery is wired in the product yet, so NO licence ever
--      exists, so can_capture was never granted ANYWHERE.
-- Net effect: recognition was 100% dark — even an account's own family — so everyone was blurred.
--
-- ---------------------------------------------------------------------------------------------
-- CAPTURE ELIGIBILITY (this migration) vs CAPTURE LICENCE (deferred billing overlay)
-- ---------------------------------------------------------------------------------------------
-- We split the one overloaded can_capture into two distinct ideas:
--
--   * CAPTURE ELIGIBILITY (the ACL shape) — "is this account allowed to be a capturer in this
--     Click?" This follows the Click's category, per the CLAUDE.md domain model (symmetric vs
--     asymmetric Capturer ACL):
--       - family (symmetric): the creator/owner and any admitted adult member -> can_capture = true.
--       - peer   (symmetric cohort): every active member (creator + admitted)  -> can_capture = true.
--       - school (asymmetric institutional): the creator/admin -> can_capture = true; OTHER
--         admitted members -> false (granted later via the two-sided propose/accept flow — OUT OF
--         SCOPE here; they stay false until an admin proposes and the member accepts).
--     can_capture now reflects ELIGIBILITY. This is what this migration sets.
--
--   * CAPTURE LICENCE (the deferred billing gate) — "may this eligible capturer actually fire the
--     shutter under a non-family Click?" A future StoreKit-backed gate (§6.1: free_personal valid
--     for the family Click only; paid valid for any Click). The licence machinery
--     (_licence_applies_to_click, apply_capture_licence, propose_capture, accept_capture) STAYS IN
--     PLACE UNTOUCHED as the future billing overlay — it is simply NO LONGER the gate for capture
--     eligibility in the beta. It is NOT deleted; it returns as a billing overlay with StoreKit.
--
-- See docs/adr/0012-capture-eligibility-vs-billing-licence.md for the decision record, the
-- reversibility argument, and the open monetization question deferred to the founders.
--
-- ---------------------------------------------------------------------------------------------
-- CONVENTIONS (data-model.md §7.1, matching 0007/0017/0023)
-- ---------------------------------------------------------------------------------------------
-- SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE granted to authenticated
-- only (revoked from public + anon). Idempotent, state-stamped; failures fail loud. Additive +
-- idempotent: create or replace only, plus a guarded backfill UPDATE whose predicate makes a
-- re-run a no-op. Re-applying this migration over objects built piecemeal on the staging branch
-- is a no-op.

-- ===========================================================================
-- 1. create_click — the creator is capture-ELIGIBLE under their own Click (can_capture = true)
-- ===========================================================================
--
-- Based on the LATEST create_click (migration 0023 — the name arrives as base64 CIPHERTEXT sealed
-- under the group key). The ONLY change vs 0023: the creator's membership is minted with
-- can_capture = true for ALL categories. The creator is always the owner/admin of a Click they
-- just made, so they are capture-eligible under it regardless of the Click's ACL shape (a school's
-- creator is its admin; a family/peer creator is a symmetric member). Everything else — the
-- ciphertext-name handling, the 'Click <id-stub>' placeholder, the active admin membership, the
-- GroupKeyVersion v1 insert — is identical to 0023.
create or replace function public.create_click(
    p_name_ciphertext text,    -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL)
    p_category        public.click_category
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
    -- Validation: a Click must arrive with a SEALED name, never a plaintext one (migration 0023).
    if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then
        raise exception 'create_click: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Mint the Click. The legacy name column gets a temporary non-PII placeholder; the real name
    -- lands only in name_ciphertext. The placeholder is rewritten from the minted id below.
    insert into public.click (name, name_ciphertext, category)
    values ('Click', decode(p_name_ciphertext, 'base64'), p_category)
    returning id into v_click_id;

    -- Now the id exists: set the placeholder to 'Click <first-4-of-id>' (the app house style). It
    -- carries ZERO PII (derivable from the already-visible click.id) and satisfies the NOT NULL +
    -- non-empty contract; the real name stays in name_ciphertext.
    update public.click
       set name = 'Click ' || substr(replace(v_click_id::text, '-', ''), 1, 4)
     where id = v_click_id;

    -- The creator is an active admin member, and is CAPTURE-ELIGIBLE under their own Click
    -- (can_capture = true) for ALL categories — the creator is always the owner/admin, who is
    -- capture-eligible by the Click's ACL whatever its shape (migration 0026 — capture eligibility,
    -- NOT the deferred billing licence; see docs/adr/0012).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_click_id, true, true, 'active');

    -- The first group-key version. Wraps are distributed via family 6.
    insert into public.group_key_version (click_id, version)
    values (v_click_id, 1);

    return v_click_id;
end;
$$;

comment on function public.create_click(text, public.click_category) is
    'data-model.md §7.4 — mints a Click, the creator''s active admin Membership (can_capture = true: the creator is capture-ELIGIBLE under their own Click by its ACL, NOT by the deferred billing licence — migration 0026 / ADR-0012), and GroupKeyVersion 1. The display name arrives as BASE64 CIPHERTEXT (sealed under the Click''s group key, decoded in-SQL into name_ciphertext); the legacy click.name text column holds a non-PII ''Click <id-stub>'' placeholder (migration 0023).';

-- ===========================================================================
-- 2. admit_member — admission sets can_capture by the Click's ACL category
-- ===========================================================================
--
-- Based on the LATEST admit_member (migration 0017). The ONLY change vs 0017: when flipping a
-- pending member to active, we ALSO set can_capture by the Click's CATEGORY (its ACL shape):
--   * peer & family (symmetric) -> can_capture = true  (every admitted member is a capturer);
--   * school        (asymmetric) -> can_capture = false (admitted, but NOT a capturer yet — the
--     two-sided propose/accept flow grants it later; OUT OF SCOPE here).
-- Everything else — the is_admin gate, the idempotent pending->active state stamp, the no-crypto-
-- in-SQL contract (the admin device distributes the group key) — is identical to 0017.
create or replace function public.admit_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'admit_member: caller is not an admin of %', p_click_id;
    end if;

    select c.category into v_category from public.click c where c.id = p_click_id;
    if v_category is null then
        raise exception 'admit_member: click % not found', p_click_id;
    end if;

    -- Idempotent: a non-pending member (already active / left / removed / absent) matches no rows
    -- and is a silent no-op. Admission flips pending -> active; the admin device then distributes
    -- the group key. can_capture is set by the Click's ACL category (capture ELIGIBILITY, NOT the
    -- deferred billing licence — migration 0026 / ADR-0012): symmetric (peer, family) Clicks admit
    -- every member as a capturer; the asymmetric school Click admits members as NON-capturers (the
    -- two-sided propose/accept flow grants capture later).
    update public.membership
       set state       = 'active',
           can_capture = (v_category in ('peer', 'family'))
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'pending';
end;
$$;

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). can_capture is set by the Click''s ACL category: peer & family (symmetric) -> true; school (asymmetric) -> false (capture granted later via propose/accept). This is capture ELIGIBILITY, NOT the deferred billing licence (migration 0026 / ADR-0012). The group-key distribution is the admin device''s job (GroupKeyService + distribute_group_key); this RPC only flips state + eligibility.';

-- ===========================================================================
-- 3. BACKFILL — grant can_capture on existing active members of symmetric (family/peer) Clicks
-- ===========================================================================
--
-- The bug left can_capture = false on EVERY existing membership, including each account's own
-- family Click — so recognition was dark for every already-created Click. Backfill the symmetric
-- (family + peer) Clicks: every ACTIVE member of one becomes capture-eligible. School memberships
-- are NOT touched (asymmetric ACL — only the admin + selected staff are eligible, and that is
-- granted by the two-sided propose/accept flow, not by this backfill).
--
-- Idempotent: the `and m.can_capture = false` predicate makes a re-run a no-op (already-true rows
-- match nothing). State-stamped: only state = 'active' members are granted.
update public.membership m
   set can_capture = true
  from public.click c
 where m.click_id = c.id
   and m.state = 'active'
   and c.category in ('family', 'peer')
   and m.can_capture = false;

-- NOTE: school memberships are deliberately left untouched (their admins already got can_capture
-- = true at create_click time; other admitted school members stay false until proposed/accepted).

-- ===========================================================================
-- 4. EXECUTE grants — authenticated only; revoke public + anon (re-stated for the redefined
--    functions, matching 0007/0017/0023 style). The signatures are unchanged, so create or
--    replace preserves the prior grants; re-stating them is idempotent and explicit.
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category) from public, anon;
grant  execute on function public.create_click(text, public.click_category)  to authenticated;

revoke execute on function public.admit_member(uuid, uuid)                  from public, anon;
grant  execute on function public.admit_member(uuid, uuid)                  to authenticated;
