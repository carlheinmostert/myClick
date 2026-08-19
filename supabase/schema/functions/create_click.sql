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
--
-- SIGNATURE CHANGE, migration 0134: p_name_server_visible. The 3-arg overload is dropped there,
-- because a new parameter creates an overload rather than replacing anything, and a live old shape is
-- a second door into the same table (0023's reason for dropping ITS predecessor).
--
-- THE SEALED-NAME GUARD IS NOT RELAXED, AND THAT IS THE POINT. A Click's name may now be readable by
-- the server (founder decision 2026-08-18, ADR-0063 Decision 1) — but 0023's refusal to mint a Click
-- without a sealed name stays exactly as it was. ADR-0063 §3.6: that refusal "is not an obstacle to
-- route around — it is the guard that keeps every phone-created Click sealed, and it should keep
-- refusing". A console, which holds no group key and cannot seal, needs its OWN entry point that
-- accepts a readable name and no ciphertext; that entry point belongs to the portal feature and is
-- deliberately not built here. What this function gains is only the ability to carry a readable name
-- ALONGSIDE the sealed one, so an admin naming a Click on the phone can publish that name in the same
-- call instead of minting and then editing.
--
-- WHAT THIS DOES NOT DO. The readable name is NEVER written into click.name. That column keeps the
-- non-PII 'Click <id-stub>' placeholder, unchanged, because migration 0024's leak fix — the one that
-- stopped peek_invite handing a stranger a real Click name — reasons about what click.name can
-- contain, and because for pre-0023 Clicks it still holds real names typed under the promise that the
-- server could not read them (ADR-0063 §3.5).

create or replace function public.create_click(
    p_name_ciphertext     text,                                     -- base64 of AES-256-GCM(name) under the Click group key (decoded in-SQL). STILL REQUIRED: a Click is never minted without a sealed name.
    p_category            public.click_category,
    p_purposes            public.click_purpose_kind[] default '{}', -- the immutable purpose set; EMPTY allowed (family + pre-#817 default)
    p_name_server_visible text default null                         -- (0134) the same name IN READABLE FORM; NULL = this Click has no server-visible name. Blank is refused, never silently stored or trimmed away.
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
    -- 0023's guard, verbatim. See the header for why it is not being relaxed.
    if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then
        raise exception 'create_click: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- A blank-but-present readable name is a caller defect, not an instruction. Refuse it rather than
    -- storing '' (which anything that coalesces would then read as "no server-visible name") or
    -- trimming it to NULL (a silent fallback). NULL means "not given"; the two are different facts
    -- about a Click and the write is where they stop being confusable.
    if p_name_server_visible is not null and length(btrim(p_name_server_visible)) = 0 then
        raise exception 'create_click: name_server_visible must be non-blank when given (pass NULL for a Click with no server-visible name)';
    end if;

    insert into public.click (name, name_ciphertext, category, name_server_visible)
    values ('Click', decode(p_name_ciphertext, 'base64'), p_category, p_name_server_visible)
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

comment on function public.create_click(text, public.click_category, public.click_purpose_kind[], text) is
    'data-model.md §7.4 — mints a Click, the creator''s active admin Membership, GroupKeyVersion 1, and (migration 0078) the Click''s IMMUTABLE purpose set from p_purposes (consent-purposes-spec §5.3; EMPTY array = no purposes, the family / pre-#817 default). The name arrives as BASE64 CIPHERTEXT sealed under the group key (E2EE at rest, migration 0023) and that is still REQUIRED — a Click is never minted without a sealed name, which is what keeps every phone-created Click sealed (ADR-0063 §3.6); a console needs its own entry point, not this one. Migration 0134 adds the OPTIONAL p_name_server_visible: the same name in readable form, which where set IS the Click''s name by precedence (ADR-0063 §3.6). A blank server-visible name is refused rather than stored or trimmed. It is never written into click.name, which keeps its non-PII ''Click <id-stub>'' placeholder (migration 0024''s leak fix depends on that). receive_scope follows the category (migration 0055); purposes are opaque, server-blind enum tokens.';

-- EXECUTE posture. The 2-arg signature was dropped by 0078 and the 3-arg by 0134 — do not
-- revoke/grant either here (REVOKE has no IF EXISTS and aborts a canonical re-apply on any database
-- past those migrations).
-- NOTE: school memberships are deliberately left untouched (their admins already got can_capture
-- = true at create_click time; other admitted school members stay false until proposed/accepted).
revoke execute on function public.create_click(text, public.click_category, public.click_purpose_kind[], text) from public, anon;
grant  execute on function public.create_click(text, public.click_category, public.click_purpose_kind[], text)  to authenticated;
