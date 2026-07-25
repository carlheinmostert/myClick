-- public.claim_identity_key
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0085_identity_key_no_silent_clobber.sql.
-- True-latest definition taken from 0085_identity_key_no_silent_clobber.sql.

-- ---------------------------------------------------------------------------
-- 3. claim_identity_key -- the deliberate, honest takeover.
-- ---------------------------------------------------------------------------
-- The escape hatch Stage 0 owes the user: with the slot held by another device,
-- there must be SOME way to say "this device is mine now". It is deliberately
-- explicit (p_force must be passed true) and deliberately honest in its return
-- value about what it did, so the client can tell the user the previous device
-- will stop recognising until it claims back.
--
-- Takes TEXT and decodes in-SQL, matching 0018's create_account: a bytea
-- parameter fed a base64 string stores the base64 LITERAL, which is the bug 0018
-- exists to repair. Do not "simplify" this to bytea.
--
-- Validates the 65-byte P-256 X9.63 uncompressed length (0x04 || X[32] || Y[32])
-- for the same reason 0018's repair used it: it is the cheap invariant that
-- catches a base64-string-as-bytes mis-store.
create or replace function public.claim_identity_key(
    p_pubkey text,
    p_force  boolean default false
)
returns text   -- 'registered' | 'unchanged' | 'claimed'
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_pubkey bytea;
    v_existing bytea;
begin
    if v_account_id is null then
        raise exception 'claim_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'claim_identity_key: pubkey must not be null';
    end if;

    v_pubkey := decode(p_pubkey, 'base64');
    if octet_length(v_pubkey) <> 65 then
        raise exception
            'claim_identity_key: expected a 65-byte P-256 X9.63 public key, got % bytes '
            '(a base64 string stored as bytes is the classic cause)', octet_length(v_pubkey);
    end if;

    select identity_public_key into v_existing
      from public.account
     where id = v_account_id and closed_at is null
       for update;

    if not found then
        raise exception 'claim_identity_key: no live account for caller';
    end if;

    if v_existing is null then
        update public.account set identity_public_key = v_pubkey where id = v_account_id;
        return 'registered';
    end if;

    if v_existing = v_pubkey then
        return 'unchanged';
    end if;

    if not p_force then
        raise exception
            'claim_identity_key: another device holds this account''s identity key. '
            'Pass p_force => true to take over (the other device will stop opening Clicks '
            'until it claims back). ADR-0048 Stage 0, #880.';
    end if;

    update public.account set identity_public_key = v_pubkey where id = v_account_id;
    return 'claimed';
end;
$$;

comment on function public.claim_identity_key(text, boolean) is
    'ADR-0048 Stage 0 (#880) — deliberate device takeover of the single identity-key '
    'slot. Returns registered | unchanged | claimed. p_force is required to displace '
    'another device. Retired when Stage 1 gives an account many device rows.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.claim_identity_key(text, boolean) from public, anon;
grant  execute on function public.claim_identity_key(text, boolean) to authenticated;
