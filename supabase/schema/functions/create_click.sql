-- public.create_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 5 time(s) across 0007_clicks_membership_optin.sql, 0023_pii_click_name_ciphertext.sql, 0026_capture_eligibility_by_acl.sql, 0055_receive_scope_category_default.sql, 0078_click_purpose_set.sql.
-- True-latest definition taken from 0078_click_purpose_set.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.create_click(text, public.click_category)    from public, anon;
grant execute on function public.create_click(text, public.click_category)     to authenticated;
-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (match 0007/0016/0020 style).
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category)    from public, anon;
grant  execute on function public.create_click(text, public.click_category)     to authenticated;
-- NOTE: school memberships are deliberately left untouched (their admins already got can_capture
-- = true at create_click time; other admitted school members stay false until proposed/accepted).

-- ===========================================================================
-- 4. EXECUTE grants — authenticated only; revoke public + anon (re-stated for the redefined
--    functions, matching 0007/0017/0023 style). The signatures are unchanged, so create or
--    replace preserves the prior grants; re-stating them is idempotent and explicit.
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category) from public, anon;
grant  execute on function public.create_click(text, public.click_category)  to authenticated;
-- ===========================================================================
-- 4. EXECUTE grants — authenticated only; revoke public + anon (0052 style).
--    (CREATE OR REPLACE preserves privileges; re-issued here for explicitness.)
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category) from public, anon;
grant  execute on function public.create_click(text, public.click_category)  to authenticated;
-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon (0052/0055 style).
-- ===========================================================================
revoke execute on function public.create_click(text, public.click_category, public.click_purpose_kind[]) from public, anon;
grant  execute on function public.create_click(text, public.click_category, public.click_purpose_kind[])  to authenticated;
