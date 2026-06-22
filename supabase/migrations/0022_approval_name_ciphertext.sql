-- 0022_approval_name_ciphertext.sql
--
-- E2EE AT-REST PII — FOLLOW-ON SWEEP, piece 1: the admin approval queue must decrypt the
-- pending child's REAL name. A regression the names slice (0020) introduced: a newly-enrolled
-- person's display_name text column is now a non-PII placeholder ('Person <id-stub>'), and the
-- real name lives ONLY in display_name_ciphertext. But get_pending_approvals (0011) still
-- selected the legacy plaintext display_name, so an admin approving a child saw the stub, not
-- the name — approving recognition for a child they cannot identify by name. (Fixes the name
-- half of the "nothing happens" report, #338.)
--
-- THE KEY PRINCIPLE (spec §3, identical to 0020): NO new key material. The pending child's name
-- is sealed under the person's content key. The guardian, at OPT-IN time, already wrote that
-- person's content key wrapped under THIS Click's group key (the `.group` content_key_wrap,
-- migration 0009 / PROTOCOL.md §6.3). A Click ADMIN is a Click MEMBER, so they hold that group
-- key — they can recover the pending child's content key via the Click group key and decrypt the
-- name. Exactly the audience already entitled to recognise the child (every member of the Click
-- they're being opted into) can read the pending name; nobody else; the server, neither.
--
-- WHY get_pending_approvals must carry the wrap (not rely on fetch_roster_ciphertext): the
-- roster read (0009) returns rows only for o.state = 'approved'. A PENDING opt-in is precisely
-- what the admin is approving — it is NOT yet in the roster — so its `.group` content-key wrap is
-- invisible to the roster read. So this RPC returns, per pending opt-in, BOTH the name ciphertext
-- AND the `.group` content-key wrap + its group_key_version_id, so the admin's device can unwrap
-- the content key (held group key for that version) and open the name without a second read.
--
-- STORAGE: none. This is a READ-shape change only — no column added, no data migrated. The name
-- ciphertext (0020) and the `.group` content_key_wrap (0009) already exist; this read joins them.
--
-- THE BASE64 GOTCHAS (spec §5.2; gotcha_postgres_base64_newlines_swift_decode): on READ,
-- encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes with
-- .ignoreUnknownCharacters (the decodeServerBase64 helper). The ciphertext + wrap go out as base64.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified,
-- EXECUTE authenticated-only. Additive + idempotent (the return type changes, so the old
-- function is dropped first, then re-created).

-- ===========================================================================
-- get_pending_approvals — ALSO return the name ciphertext + the `.group` wrap to decrypt it
-- ===========================================================================
--
-- The return type changes (display_name text -> display_name_ciphertext + the wrap columns), so
-- the old (uuid)-returning-table overload MUST be dropped first — CREATE OR REPLACE cannot change
-- a function's return type, and leaving the old shape would keep handing admins the placeholder.
drop function if exists public.get_pending_approvals(uuid);

create or replace function public.get_pending_approvals(p_click_id uuid)
returns table (
    optin_id                uuid,
    person_id               uuid,
    display_name_ciphertext text,     -- base64 of AES-256-GCM(name) under the person's content key (0020), or NULL for an unconverted legacy row
    name_needs_backfill     boolean,  -- derived: no ciphertext yet (a legacy plaintext row not re-encrypted by its owning client)
    group_key_version_id    uuid,     -- the Click group-key version the content key is wrapped under (the admin holds it as a member)
    wrapped_content_key     text,     -- base64 of the person's content key wrapped under that group-key version (the `.group` wrap from opt-in)
    opted_in_at             timestamptz,
    consent_ref             text,
    outlier_flag            boolean
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'get_pending_approvals: caller is not an admin of %', p_click_id;
    end if;

    -- One row per pending opt-in. The name is returned as ciphertext (the admin decrypts on-device
    -- with the content key recovered from the Click group key); the `.group` content-key wrap +
    -- its version are returned alongside so the admin needs no second read. A pending opt-in always
    -- has exactly one `.group` wrap under this Click (the guardian wrote it at opt-in, PROTOCOL.md
    -- §6.3); if it is somehow absent (a partial opt-in), the LEFT JOIN leaves the wrap columns NULL
    -- and the admin's device fails closed (no name shown) rather than blocking the queue.
    return query
        select o.id                                          as optin_id,
               o.person_id                                   as person_id,
               encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
               (p.display_name_ciphertext is null)           as name_needs_backfill,
               ckw.group_key_version_id                      as group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')     as wrapped_content_key,
               o.opted_in_at                                 as opted_in_at,
               o.consent_ref                                 as consent_ref,
               false                                         as outlier_flag   -- outlier scoring is on-device; placeholder server-side
          from public.optin o
          join public.person p
            on p.id = o.person_id
          left join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'pending'
         order by o.opted_in_at;
end;
$$;

comment on function public.get_pending_approvals(uuid) is
    'data-model.md §7.9 — lists a Click''s pending opt-ins (is_admin-gated). The child''s display name is returned as BASE64 CIPHERTEXT (0020) with a name_needs_backfill flag; the person''s `.group` content-key wrap + its group_key_version_id are returned alongside so the admin (a Click member, holding that group key) recovers the content key and decrypts the name on-device. The server never returns a readable name. Outlier flag is on-device.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (match 0011 style).
-- ===========================================================================
revoke execute on function public.get_pending_approvals(uuid) from public, anon;
grant  execute on function public.get_pending_approvals(uuid) to authenticated;
