-- public.set_pending_name
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0027_member_display_names.sql.
-- True-latest definition taken from 0027_member_display_names.sql.

-- ===========================================================================
-- 4. set_pending_name — the PENDING name (under the inviter identity pubkey), join-time.
-- ===========================================================================
--
-- At join, the joiner stores pending_name_ciphertext on THEIR OWN pending membership in the invite's
-- Click. The name is ECIES-sealed under the inviter's identity public key (carried in the invite,
-- ADR-0011), so the admitting admin can see who they are admitting before the group key is shared.
-- Scoped to the caller's own membership in the invite's Click; a plaintext name is NEVER accepted.
create or replace function public.set_pending_name(
    p_invite_token       text,
    p_name_ciphertext_b64 text    -- base64 of ECIES(name) under the inviter's identity pubkey (decoded in-SQL)
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'set_pending_name: no authenticated principal';
    end if;
    if p_name_ciphertext_b64 is null or length(trim(p_name_ciphertext_b64)) = 0 then
        raise exception 'set_pending_name: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- Resolve the Click from the invite token (no membership gate on the token — the joiner is not
    -- yet active; a live invite is the context). The write below is gated to the caller's OWN
    -- membership row in that Click, so it can only set its own pending name.
    select click_id into v_click_id
      from public.invite
     where id = p_invite_token::uuid;
    if not found then
        raise exception 'set_pending_name: invalid invite';
    end if;

    update public.membership
       set pending_name_ciphertext = decode(p_name_ciphertext_b64, 'base64')
     where click_id   = v_click_id
       and account_id = v_account_id
       and state      = 'pending';
    if not found then
        raise exception 'set_pending_name: no pending membership for caller in click %', v_click_id;
    end if;
end;
$$;

comment on function public.set_pending_name(text, text) is
    'data-model.md §7.4 / §9.6 — at join, stores the caller''s pending_name_ciphertext (ECIES-sealed under the inviter''s identity pubkey, ADR-0011; decoded in-SQL) on their OWN pending membership in the invite''s Click, so the admitting admin sees who they''re admitting before the group key is shared. Beta: inviter == admitting admin. E2EE at rest.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_pending_name(text, text)                    from public, anon;
grant  execute on function public.set_pending_name(text, text)                     to authenticated;
