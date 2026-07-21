-- public.get_click_member_verified_emails
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0081_admin_member_verified_emails.sql.
-- True-latest definition taken from 0081_admin_member_verified_emails.sql.

-- 0081_admin_member_verified_emails.sql
--
-- SCHOOL-ADMIN READ OF MEMBERS' VERIFIED ACCOUNT EMAILS (#818 / #781, guardian-binding spec §5.2, §6).
--
-- ===========================================================================
-- HELD AT THE MERGE GATE. POSTURE-CRACKING. Read this before touching it.
-- ===========================================================================
-- This RPC is a DELIBERATE, NAMED exception to a core myClick promise — "we keep no contact PII in
-- the app database, and the RPC surface does not read the account's email." It surfaces, to a SCHOOL
-- Click's ADMIN, each member's VERIFIED account email (read on demand from the AUTH layer) so the
-- school can match those emails against its own enrolment records and bind a child's consent to the
-- guardian it already holds on file (guardian-binding spec §5.2). The crack is scoped, disclosed, and
-- precedented (ADR-0040 already carved the same shape for the photographer's email in provenance).
--
-- It carries its own sign-off artifacts (ADR-0046 + a PROTOCOL.md note + a DPIA note). It is the
-- security-review focus for the staging -> main promotion. Do NOT widen its scope, relax a gate, or
-- read a byte more of auth.users than the two columns it needs (email, email_confirmed_at) without an
-- ADR update and founder sign-off.
--
-- ===========================================================================
-- WHAT IT READS, AND WHY THAT IS SAFE.
-- ===========================================================================
--   * account.id == auth.uid() (data-model.md §8.4) and account.id has an FK to auth.users(id)
--     (migration 0012). So a member's account email is exactly auth.users.email WHERE
--     auth.users.id = membership.account_id. The email lives ONLY in the auth layer; no email or
--     phone is ever stored in the app schema, and this RPC keeps it that way — it READS on demand
--     and RETURNS to the admin; it PERSISTS NOTHING.
--   * SECURITY DEFINER runs as the function OWNER (the migration role, which can read auth.users —
--     the exact mechanism migration 0072/get_account_id_by_email already relies on). EXECUTE is
--     granted to `authenticated` (this is device-callable, unlike 0072 which is service_role-only),
--     but every byte returned is gated INSIDE the body by hard, fail-closed authorization. The grant
--     says "who may invoke"; the body says "what they may see".
--
-- ===========================================================================
-- THE AUTHORIZATION MATRIX (fail-closed; every refusal RAISES — no silent empty result).
-- ===========================================================================
--   Caller is admin of the target SCHOOL Click .............. ALLOWED (verified emails + guarded kids)
--   Caller is a non-admin member of the Click .............. REFUSED (42501, not an admin)
--   Caller is NOT a member of the Click .................... REFUSED (42501; is_admin implies member)
--   Caller is admin of a PEER Click ....................... REFUSED (42501, not a school Click)
--   Caller is admin of a FAMILY Click ..................... REFUSED (42501, not a school Click)
--   No authenticated principal ............................ REFUSED (no principal)
--   Click not found / archived ............................ REFUSED (not found)
-- The gates fire in an order that never discloses the Click's category to a non-admin: the admin gate
-- runs BEFORE the category branch, so a non-admin learns only "not an admin", never whether it is a
-- school Click.
--
-- ===========================================================================
-- WHAT IS RETURNED, AND HOW THE ADMIN READS IT.
-- ===========================================================================
--   One row per ACTIVE, non-closed member of the Click:
--     * verified_email          — auth.users.email, but ONLY when email_confirmed_at IS NOT NULL;
--                                 an UNVERIFIED email is returned as NULL (excluded), never leaked.
--     * member_name_ciphertext  — the member's own name, base64 ciphertext sealed under the Click
--                                 GROUP key (migration 0027). The admin holds the group key (they are
--                                 an active member) and decrypts it on-device — E2EE, server-blind.
--     * guarded_children        — a jsonb array of the persons this member guards who are APPROVED
--                                 into THIS Click's roster (guardianship x optin), each with its name
--                                 ciphertext + the `.group` content-key wrap the admin decrypts with
--                                 the held group key (identical shape + crypto to
--                                 list_click_recognised_people, migration 0028). Empty array when the
--                                 member guards no one here.
--   Only the verified EMAIL is plaintext PII (the crack); every NAME (member and child) stays E2EE.
--   The pairing the admin then performs — school record "(this email guards this child)" against
--   myClick's fact "(this verified-email account controls this child's enrolment)" — is the binding.
--
-- ===========================================================================
-- CONVENTIONS (data-model.md §7.1, mirrored from 0005/0028/0072).
-- ===========================================================================
-- SECURITY DEFINER, pinned empty search_path (search_path = ''), every identifier schema-qualified
-- (public./auth.). STABLE (pure read, no writes anywhere in the body). EXECUTE granted to
-- authenticated only (revoked from public + anon). Additive + idempotent (create or replace), so a
-- re-apply is a no-op. No new table, column, enum, or index — this is a READ-shape RPC that persists
-- nothing. The base64 read gotcha (encode() inserts a newline every 64 chars) is handled client-side
-- by decodeServerBase64 (.ignoreUnknownCharacters), exactly as for 0027/0028.

-- ===========================================================================
-- get_click_member_verified_emails(click_id)
--   -> table(account_id, verified_email, member_name_ciphertext, member_name_version, guarded_children)
--   [authenticated; hard-gated to admins of a SCHOOL Click]
-- ===========================================================================
create or replace function public.get_click_member_verified_emails(p_click_id uuid)
returns table (
    account_id             uuid,
    verified_email         text,     -- auth.users.email WHERE email_confirmed_at IS NOT NULL, else NULL (excluded)
    member_name_ciphertext text,     -- base64, sealed under the Click GROUP key (0027); admin decrypts on-device
    member_name_version    integer,
    guarded_children       jsonb     -- [{ person_id, display_name_ciphertext, name_needs_backfill,
                                      --    group_key_version_id, wrapped_content_key, opted_in_at }, ...]
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_caller   uuid := auth.uid();
    v_category public.click_category;
begin
    -- (1) An authenticated principal is required. No anonymous read of anyone's email, ever.
    if v_caller is null then
        raise exception 'get_click_member_verified_emails: no authenticated principal'
            using errcode = '42501';
    end if;

    -- (2) The Click must exist and be live. Capture its category, but do NOT branch on it yet — a
    --     non-admin must not learn the category (see gate 4).
    select c.category
      into v_category
      from public.click c
     where c.id = p_click_id
       and c.archived_at is null;
    if not found then
        raise exception 'get_click_member_verified_emails: click % not found or archived', p_click_id
            using errcode = '42501';
    end if;

    -- (3) HARD ADMIN GATE. is_admin(click) already requires an ACTIVE membership with is_admin = true
    --     (migration 0005), so this single check refuses BOTH non-members and non-admin members. It
    --     runs before the category branch so a non-admin never learns whether this is a school Click.
    if not public.is_admin(p_click_id) then
        raise exception 'get_click_member_verified_emails: caller is not an admin of %', p_click_id
            using errcode = '42501';
    end if;

    -- (4) SCHOOL-ONLY. The email crack is legitimate only for guardian binding in a school context;
    --     peer and family Clicks are out of scope and REFUSED (guardian-binding spec §6 — "scoped").
    if v_category <> 'school' then
        raise exception 'get_click_member_verified_emails: click % is a % Click; verified-email surfacing is scoped to SCHOOL Clicks only (peer/family refused)', p_click_id, v_category
            using errcode = '42501';
    end if;

    -- Authorized. Read minimally: only email + email_confirmed_at from auth.users, and only for the
    -- active, non-closed members of THIS Click. Persist nothing.
    return query
        select
            m.account_id                                                             as account_id,
            -- `auth.users.email` is `character varying`, but this function declares `verified_email text`,
            -- and plpgsql type-checks RETURN QUERY strictly: without the cast EVERY authorized call raises
            -- "structure of query does not match function result type". The refusal gates raise BEFORE this
            -- query, so the refusal cases stay green while the allow path is dead — cast, don't drop it.
            case when u.email_confirmed_at is not null then u.email::text else null end as verified_email,
            encode(m.member_name_ciphertext, 'base64')                               as member_name_ciphertext,
            m.member_name_version                                                    as member_name_version,
            (
                -- The persons this member guards who are APPROVED into THIS Click's roster, each with
                -- their name ciphertext + `.group` content-key wrap (same crypto as 0028). DISTINCT
                -- per person; prefer the newest group-key version's wrap. Empty array when none.
                select coalesce(jsonb_agg(to_jsonb(child) order by child.opted_in_at), '[]'::jsonb)
                  from (
                        select distinct on (o.person_id)
                               o.person_id                                    as person_id,
                               encode(p.display_name_ciphertext, 'base64')    as display_name_ciphertext,
                               (p.display_name_ciphertext is null)            as name_needs_backfill,
                               ckw.group_key_version_id                       as group_key_version_id,
                               encode(ckw.wrapped_content_key, 'base64')      as wrapped_content_key,
                               o.opted_in_at                                  as opted_in_at
                          from public.guardianship g2
                          join public.optin o
                            on o.person_id = g2.person_id
                           and o.click_id  = p_click_id
                           and o.state     = 'approved'
                          join public.person p
                            on p.id = o.person_id
                          left join public.content_key_wrap ckw
                            on ckw.person_id = o.person_id
                           and ckw.wrapped_under = 'group_key'
                           and ckw.group_key_version_id in (
                                   select gkv.id
                                     from public.group_key_version gkv
                                    where gkv.click_id = p_click_id
                               )
                         where g2.account_id = m.account_id
                         order by o.person_id, ckw.group_key_version_id desc nulls last
                       ) child
            )                                                                        as guarded_children
        from public.membership m
        join public.account a
          on a.id = m.account_id
         and a.closed_at is null
        join auth.users u
          on u.id = m.account_id
        where m.click_id = p_click_id
          and m.state = 'active'
        order by m.created_at;
end;
$$;

comment on function public.get_click_member_verified_emails(uuid) is
    'guardian-binding spec §5.2 / ADR-0046 / #818 — SCHOOL-admin read of each member''s VERIFIED account email (auth.users.email where email_confirmed_at is not null; unverified returned NULL) plus the children they guard in the Click (name ciphertext + `.group` wrap, as 0028). A DELIBERATE, NAMED exception to "no contact PII in the app schema": reads the auth layer on demand, PERSISTS NOTHING. Fail-closed: raises unless the caller is an admin (is_admin implies active membership) AND the Click category is ''school'' (peer/family refused). SECURITY DEFINER, empty search_path, STABLE. HELD for founder sign-off; security-review focus for staging->main.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (match 0027/0028 style).
-- The read is device-callable (the admin's app calls it), but every byte is gated in the body.
-- ===========================================================================
revoke execute on function public.get_click_member_verified_emails(uuid) from public, anon;
grant  execute on function public.get_click_member_verified_emails(uuid)  to authenticated;
