-- 0102_identity_key_liveness_stamp.sql
--
-- ADR-0048 §10 (amendment, 2026-07-28) — the column behind the DORMANCY-GATED RECLAIM.
--
-- THE DEFECT THIS SERVES. Stage 0 (migration 0085) made `publish_identity_key` RAISE when the stored
-- key differs from the caller's. For a concurrent second device that is exactly right and is not being
-- changed here. But the same refusal fires on a REINSTALLED device — a wiped phone mints a fresh
-- Enclave key, because the identity key is stored `kSecAttrSynchronizable = false` and iOS deletes
-- keychain items with the app — and Stage 0's interim rule additionally forbids the recovery pass. That
-- disabled the remedy ADR-0019 chose for precisely the reinstall case (Option B: recover the group keys
-- from the iCloud-escrowed vault and RE-WRAP THEM TO A FRESH IDENTITY KEY), because that remedy has an
-- unwritten precondition — the fresh key has to become the account's registered key.
--
-- Reproduced on the A-B rig: the server held a `group_key_wrap` at the current version and the phone
-- could not open it (`fetchHeldGroupKeys.unwrapFailed`, `heldKeyFp=nil`). The wrap was sealed to a public
-- key whose private half no longer exists anywhere. Reading still heals through the vault; RECEIVING does
-- not, so every future wrap — a Click joined after the reinstall, an admin's re-send, the rotation that
-- fires on any leave or removal — is dead on arrival.
--
-- WHY A TIMESTAMP AND NOT A BUTTON. A reinstalled phone and a genuine second phone present the server
-- with the identical fact: an authenticated account offering a key that is not the registered one. Only
-- the human and TIME can tell them apart, and ADR-0048 §3 deliberately declined to ask the human (an
-- on-demand takeover lets one phone destroy another's access; that rejection stands). So the
-- discriminator is liveness: has the registered key been used at all lately.
--
-- LIVENESS IS STAMPED, NEVER INFERRED. Only `assert_identity_key` writes this column, and only when the
-- caller's key BYTE-EQUALS the stored one — a device holding a different key cannot stamp it. Nothing
-- infers liveness from ordinary authenticated traffic, because authentication is by passkey and says
-- nothing about which device key is in hand.
--
-- BACKFILLED TO now(), NOT LEFT NULL. A null would be indistinguishable from "dormant since forever" and
-- would make every existing account instantly reclaimable the moment this ships. Stamping starts from
-- real observation; the window is always measured against something we actually saw.
--
-- RETIREMENT. This column, `assert_identity_key` and `reclaim_identity_key` all retire together with the
-- single-slot `account.identity_public_key` when ADR-0048 Stages 1+2 land the device-key ledger. It is an
-- interim by construction (ADR-0048 §10.6).

alter table public.account
    add column if not exists identity_key_last_seen_at timestamptz;

comment on column public.account.identity_key_last_seen_at is
    'ADR-0048 §10 — when a device last PROVED it holds this account''s registered identity key, by '
    'calling assert_identity_key with a byte-equal public key. Drives the dormancy gate on '
    'reclaim_identity_key. Never inferred from ordinary traffic. Retires with the single-slot column '
    'when Stages 1+2 land the device-key ledger.';

-- Backfill: every account that already holds a key is treated as seen NOW, so dormancy is measured from
-- deployment onward rather than from a null nobody observed. Idempotent — only fills what is still null.
update public.account
   set identity_key_last_seen_at = now()
 where identity_public_key is not null
   and identity_key_last_seen_at is null;

-- The gate reads (identity_public_key is not null, identity_key_last_seen_at) for exactly one account at
-- a time, by primary key, so no index is added: a partial index here would cost writes on every launch
-- stamp and buy nothing a PK lookup does not already give.
