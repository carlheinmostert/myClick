-- public.reclaim_identity_key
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
-- reclaim_identity_key -- take the slot ONLY from a device that has gone quiet.
-- ---------------------------------------------------------------------------
-- THIS IS NOT claim_identity_key, AND THE DIFFERENCE IS THE WHOLE POINT. ADR-0048 §3 rejected an
-- on-demand takeover because it "lets one phone destroy another phone's access" — that rejection stands,
-- and `claim_identity_key(p_force => true)` remains deliberately uncalled plumbing awaiting deletion.
--
-- What was missing was not a way to displace a LIVE device. It was a way out for a device that is not
-- competing with anything: a wiped phone whose predecessor no longer exists. Stage 0 cannot tell the two
-- apart, because both present the identical fact — an authenticated account offering a key that is not
-- the registered one — so this function does not ask, it OBSERVES. A reclaim is permitted only once the
-- registered key has shown no sign of life for the dormancy window.
--
--   Rejected takeover:  available immediately, destroys a live device's access on demand.
--   This:               available only after silence; ANY single launch by the incumbent resets it.
--
-- An attacker holding the passkey therefore cannot displace a phone that is in use. They must wait out
-- the entire window while the owner never once opens the app — during which the owner's device is
-- stamping on every launch.
--
-- THE WINDOW IS THE SECURITY PARAMETER. 30 days, and it lives here rather than in the client so it can
-- be tightened or loosened by a server deploy without an App Store release (ADR-0048 §10.4). Changing it
-- is a security decision, not a tuning knob: shortening it shortens exactly the interval an attacker must
-- out-wait.
--
-- HONEST LIMIT, RECORDED IN THE ADR (§10.6): a genuinely dormant device — a spare iPad opened twice a
-- year — is indistinguishable from a phone at the bottom of a lake, and can be displaced. Stamping on
-- every launch rather than only on crypto work is what keeps that window honest.
--
-- WHAT IT DOES NOT DO. It resurrects nothing. Wraps sealed to the lost key stay unopenable exactly as
-- ADR-0019 §4 records. What it restores is the ability to RECEIVE: the account advertises a live key
-- again, so ADR-0019 Option B's recovery can re-wrap what the vault reaches, and an admin's re-send
-- finally lands for the rest.
--
-- Takes TEXT and decodes in-SQL for the same reason as its siblings (0018's base64-literal bug).
create or replace function public.reclaim_identity_key(p_pubkey text)
returns text   -- 'registered' | 'unchanged' | 'reclaimed'
language plpgsql
security definer
set search_path = ''
as $$
declare
    -- The dormancy window. See the header: this is the security parameter, not a tuning knob.
    c_window constant interval := interval '30 days';
    v_account_id uuid := auth.uid();
    v_pubkey bytea;
    v_existing bytea;
    v_last_seen timestamptz;
begin
    if v_account_id is null then
        raise exception 'reclaim_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'reclaim_identity_key: pubkey must not be null';
    end if;

    v_pubkey := decode(p_pubkey, 'base64');
    if octet_length(v_pubkey) <> 65 then
        raise exception
            'reclaim_identity_key: expected a 65-byte P-256 X9.63 public key, got % bytes '
            '(a base64 string stored as bytes is the classic cause)', octet_length(v_pubkey);
    end if;

    -- FOR UPDATE: two devices racing a reclaim must serialise, or both could read a dormant row and
    -- both write, leaving the loser believing it holds a slot it does not.
    select identity_public_key, identity_key_last_seen_at
      into v_existing, v_last_seen
      from public.account
     where id = v_account_id and closed_at is null
       for update;

    if not found then
        raise exception 'reclaim_identity_key: no live account for caller';
    end if;

    -- Empty slot: this is an ordinary first registration, not a reclaim. Stamp it live immediately.
    if v_existing is null then
        update public.account
           set identity_public_key = v_pubkey,
               identity_key_last_seen_at = now()
         where id = v_account_id;
        return 'registered';
    end if;

    -- Already ours. Idempotent, and it counts as liveness.
    if v_existing = v_pubkey then
        update public.account
           set identity_key_last_seen_at = now()
         where id = v_account_id;
        return 'unchanged';
    end if;

    -- A different key holds the slot. It may only be taken if it has gone quiet for the whole window.
    -- A null here means the backfill never ran for this row (0102 fills every account holding a key), so
    -- treat it as NOT dormant: refusing wrongly is recoverable, displacing wrongly is not.
    if v_last_seen is null or v_last_seen > now() - c_window then
        raise exception
            'reclaim_identity_key: this account''s key is registered to a device that was active % ago. '
            'A device can only be replaced after % of silence. If that device is yours, open myClick on '
            'it. ADR-0048 §10.',
            coalesce(age(now(), v_last_seen)::text, 'an unknown time'), c_window;
    end if;

    update public.account
       set identity_public_key = v_pubkey,
           identity_key_last_seen_at = now()
     where id = v_account_id;

    return 'reclaimed';
end;
$$;

comment on function public.reclaim_identity_key(text) is
    'ADR-0048 §10 — dormancy-gated reclaim of the single identity-key slot. Succeeds only when the '
    'registered key has not been asserted for the window (30 days). Deliberately NOT '
    'claim_identity_key(p_force): that on-demand takeover was rejected in §3 and stays uncalled. '
    'Returns registered | unchanged | reclaimed. Retires with the single-slot column at Stages 1+2.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.reclaim_identity_key(text) from public, anon;
grant  execute on function public.reclaim_identity_key(text) to authenticated;
