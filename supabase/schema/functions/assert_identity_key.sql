-- public.assert_identity_key
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- New in ADR-0048 §10 (amendment, 2026-07-28). Column added by 0102_identity_key_liveness_stamp.sql.

-- ---------------------------------------------------------------------------
-- assert_identity_key -- "this device still holds the registered key".
-- ---------------------------------------------------------------------------
-- The liveness half of the dormancy gate. The client calls this on launch and on foreground — NOT only
-- when it does crypto — because a device that is genuinely in use must never be mistaken for a dormant
-- one, and crypto work is far rarer than opening the app.
--
-- IT AUTHENTICATES NOTHING. Presenting a public key is not proof of anything: it is public. This is a
-- LIVENESS signal, not an authentication step, and the only thing it may do is move a timestamp forward.
-- It never writes the key, never clears it, and never fails the caller's flow — a device whose key does
-- not match simply does not stamp, and is told so in the return value rather than by an exception,
-- because being the un-registered device is an ordinary state (that is Stage 0 working), not an error.
--
-- WHY THE BYTE-EQUALITY MATTERS. It is the whole security property of the gate. If any signed-in device
-- could stamp, an attacker's device would keep the incumbent's window open — or worse, keep its own open
-- while the real device sat dormant. Only a device that already holds the registered key can extend it.
--
-- Takes TEXT and decodes in-SQL, matching claim_identity_key and 0018's create_account: a bytea
-- parameter fed a base64 string stores the base64 LITERAL, which is the bug 0018 exists to repair. Do
-- not "simplify" this to bytea.
create or replace function public.assert_identity_key(p_pubkey text)
returns text   -- 'stamped' | 'not-registered' | 'no-key-on-account'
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
        raise exception 'assert_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'assert_identity_key: pubkey must not be null';
    end if;

    v_pubkey := decode(p_pubkey, 'base64');
    if octet_length(v_pubkey) <> 65 then
        raise exception
            'assert_identity_key: expected a 65-byte P-256 X9.63 public key, got % bytes '
            '(a base64 string stored as bytes is the classic cause)', octet_length(v_pubkey);
    end if;

    select identity_public_key into v_existing
      from public.account
     where id = v_account_id and closed_at is null;

    if not found then
        raise exception 'assert_identity_key: no live account for caller';
    end if;

    -- No key registered at all: nothing to keep alive. The caller's ordinary publish path owns this.
    if v_existing is null then
        return 'no-key-on-account';
    end if;

    -- A different device holds the slot. Do NOT stamp — extending someone else's window is precisely
    -- what would break the gate. Ordinary Stage 0 state; reported, not raised.
    if v_existing <> v_pubkey then
        return 'not-registered';
    end if;

    update public.account
       set identity_key_last_seen_at = now()
     where id = v_account_id;

    return 'stamped';
end;
$$;

comment on function public.assert_identity_key(text) is
    'ADR-0048 §10 — liveness stamp for the registered identity key. Moves '
    'account.identity_key_last_seen_at forward ONLY when the caller''s key byte-equals the stored one. '
    'Returns stamped | not-registered | no-key-on-account. Authenticates nothing; it is the input to '
    'reclaim_identity_key''s dormancy gate. Retires with the single-slot column at Stages 1+2.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assert_identity_key(text) from public, anon;
grant  execute on function public.assert_identity_key(text) to authenticated;
