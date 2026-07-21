-- public.publish_identity_key
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0006_accounts_persons.sql, 0085_identity_key_no_silent_clobber.sql.
-- True-latest definition taken from 0085_identity_key_no_silent_clobber.sql.

-- ---------------------------------------------------------------------------
-- 2. publish_identity_key -- fail loud on a conflict instead of replacing.
-- ---------------------------------------------------------------------------
-- Body is 0006's (the only definition). This is an EXPLICIT publish call, so
-- unlike create_account it raises rather than quietly no-opping when the caller's
-- key differs from the stored one -- an explicit act that cannot do what it says
-- must say so (no silent fallbacks). Re-publishing the SAME key stays idempotent.
--
-- Signature is left as (bytea) deliberately. Changing it to text (the 0018
-- base64-in-text pattern) is a caller-visible break and is out of scope for a
-- stop-the-bleeding migration; this function's storage path is unchanged.
create or replace function public.publish_identity_key(p_pubkey bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_existing bytea;
begin
    if v_account_id is null then
        raise exception 'publish_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'publish_identity_key: pubkey must not be null';
    end if;

    select identity_public_key into v_existing
      from public.account
     where id = v_account_id and closed_at is null;

    if not found then
        raise exception 'publish_identity_key: no live account for caller';
    end if;

    -- Same key: idempotent no-op. This is the ordinary re-launch path.
    if v_existing is not null and v_existing = p_pubkey then
        return;
    end if;

    -- Different key: this is a second device. ADR-0048 Stage 0 -- refuse, loudly.
    -- Silently replacing here is precisely what orphaned the first device.
    if v_existing is not null then
        raise exception
            'publish_identity_key: this account is already registered to a different device. '
            'Use claim_identity_key(p_force => true) to take over deliberately (ADR-0048 Stage 0, #880).';
    end if;

    update public.account
       set identity_public_key = p_pubkey
     where id = v_account_id
       and closed_at is null;
end;
$$;

comment on function public.publish_identity_key(bytea) is
    'data-model.md §7.2 — registers the caller''s Secure Enclave public key. ADR-0048 '
    'Stage 0: idempotent for the same key, RAISES for a different one. It no longer '
    '"replaces" — the earlier new-device path silently orphaned the prior device.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.publish_identity_key(bytea)                  from public, anon;
grant execute on function public.publish_identity_key(bytea)                   to authenticated;
