-- public.peek_invite
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0016_clicks_read_and_durable_invite.sql, 0023_pii_click_name_ciphertext.sql, 0024_click_name_no_plaintext_to_nonmembers.sql, 0027_member_display_names.sql.
-- True-latest definition taken from 0027_member_display_names.sql.

create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id                 uuid,
    click_name_placeholder   text,  -- DERIVED non-PII 'Click <id-stub>' (never c.name; the previewer is not a member) — per 0024
    click_category           public.click_category,
    member_count             integer,
    inviter_name_ciphertext  text,  -- base64 of the inviter name sealed under the group key (decryptable from the link, ADR-0011)
    inviter_identity_pubkey  text   -- base64 of the inviter's identity PUBLIC key (public by construction; the joiner's wrap target)
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live, unrevoked, not-used-up
    -- invite token IS the authorisation. Returns no rows when the token is invalid. The CLICK name is
    -- the DERIVED non-PII id-stub (0024 — never c.name, never the ciphertext). The INVITER name
    -- ciphertext + the inviter's identity PUBLIC key are added (see header).
    select c.id                                                          as click_id,
           'Click ' || substr(replace(c.id::text, '-', ''), 1, 4)        as click_name_placeholder,
           c.category                                                    as click_category,
           (select count(*)::integer
              from public.membership m
             where m.click_id = c.id and m.state = 'active')             as member_count,
           encode(i.inviter_name_ciphertext, 'base64')                   as inviter_name_ciphertext,
           encode(a.identity_public_key, 'base64')                       as inviter_identity_pubkey
    from public.invite i
    join public.click c on c.id = i.click_id
    join public.account a on a.id = i.created_by
    where i.id = p_invite_token::uuid
      and i.revoked_at is null
      and i.expiry >= now()
      and (i.max_uses is null or i.used_count < i.max_uses)
      and c.archived_at is null;
$$;

comment on function public.peek_invite(text) is
    'data-model.md §7.4 / §9.6 — previews an invite before joining. The CLICK name stays the DERIVED non-PII ''Click <id-stub>'' placeholder (0024 — never c.name, never the Click-name ciphertext, which is useless to a non-member). Adds the INVITER name as base64 ciphertext (sealed under the group key, decryptable with the group key carried in the invite link, ADR-0011) so the invitee sees who invited them, and the inviter''s identity PUBLIC key (public by construction) as the joiner''s wrap target for the ECIES-sealed pending name (set_pending_name). An invalid/expired/revoked token yields no rows.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.peek_invite(text)                               from public, anon;
grant  execute on function public.peek_invite(text)                                to authenticated;
