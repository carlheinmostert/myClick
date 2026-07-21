-- public.get_pending_approvals
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0011_approvals_audit.sql, 0022_approval_name_ciphertext.sql.
-- True-latest definition taken from 0022_approval_name_ciphertext.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (match 0011 style).
-- ===========================================================================
revoke execute on function public.get_pending_approvals(uuid) from public, anon;
grant  execute on function public.get_pending_approvals(uuid) to authenticated;
