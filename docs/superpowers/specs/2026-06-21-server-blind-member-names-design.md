# Server-blind member (account display) names — design

## Table of Contents

1. [Why this exists](#1-why-this-exists)
2. [The model: one self-chosen name, four audiences](#2-the-model-one-self-chosen-name-four-audiences)
3. [The four name-visibility paths](#3-the-four-name-visibility-paths)
   - [3.1 Self-view — under the vault key](#31-self-view--under-the-vault-key)
   - [3.2 Co-member view — under each Click's group key](#32-co-member-view--under-each-clicks-group-key)
   - [3.3 Pending-member view — under the inviter's identity public key (ECIES)](#33-pending-member-view--under-the-inviters-identity-public-key-ecies)
   - [3.4 Inviter-name view — under the Click's group key (on the invite)](#34-inviter-name-view--under-the-clicks-group-key-on-the-invite)
4. [Storage columns](#4-storage-columns)
5. [RPC surface](#5-rpc-surface)
6. [CryptoCore seams](#6-cryptocore-seams)
7. [Client wiring (foundation only)](#7-client-wiring-foundation-only)
8. [The rotation implication](#8-the-rotation-implication)
9. [The beta assumption: inviter == admitting admin](#9-the-beta-assumption-inviter--admitting-admin)
10. [Fail-loud / fail-closed discipline](#10-fail-loud--fail-closed-discipline)
11. [What is out of scope](#11-what-is-out-of-scope)
12. [Conflict-risk notes (concurrent agents)](#12-conflict-risk-notes-concurrent-agents)

---

## 1. Why this exists

An Account today has an email and a UUID but **no human name**. Every surface that should show *who someone is* — a Click's member list, an admin's admit queue, an invite preview — has had to fall back to an id-stub placeholder (`Member 7QF2`). That is honest but unfriendly, and the moment we add a real name we hit the project's core promise: **the company holding the servers cannot read anything sensitive — names included.**

So the account display name is built **server-blind from the first byte**. The server stores only ciphertext for every form of the name. There is no plaintext-name column, no plaintext-name RPC parameter, and no plaintext name on any read. This is the same discipline already shipped for person names (migration 0020, under the content key), Click names (0023, under the group key), and age bands (0025, under the content key) — this slice extends it to the account's own name and introduces **no new key material**.

The hard part is that the same name has to be readable by **four different audiences**, each gated by a key that audience already holds. This document fixes which key seals each path, the storage, the RPCs, and the crypto seams — *before* the code lands (the "protocol-spec-first" rule).

---

## 2. The model: one self-chosen name, four audiences

One human, one account, one self-chosen display name (project rule: never a blank form — the field is minted with a sensible default like "You" and edited inline). That single string must resolve for four different readers, each of whom holds a *different* key:

| Audience | Surface | Key the audience holds | Sealed under |
|----------|---------|------------------------|--------------|
| **Self** (this account, across devices) | the user's own profile / settings | the account's **vault key** (escrowed in iCloud Keychain) | the vault key |
| **Co-members** of a Click | the member list (a later UI stage) | the Click's **group key** | that Click's group key, per membership |
| **The admitting admin**, before the group key is shared | the admit / approvals queue | the admin's **identity private key** (Secure Enclave) | the inviter's **identity public key** (ECIES) |
| **The invitee**, before joining | the invite preview | the Click's **group key** (carried in the invite link, ADR-0011) | that Click's group key, on the invite row |

The principle is uniform: **seal the name under the key the intended reader already holds, and nothing else.** No name ciphertext is ever readable by a party who should not see it, and the server — holding only ciphertext for every path — reads none of them.

The name is sealed **separately for each path** (four ciphertexts of the same string, under four keys). They are not derived from one another; each is produced on the device that owns the relevant key, at the moment that key is in hand.

---

## 3. The four name-visibility paths

### 3.1 Self-view — under the vault key

The account seals its own display name under its **vault key** and stores it on `account.display_name_ciphertext` via `set_my_display_name`. The vault key is per-account, escrowed in iCloud Keychain (PROTOCOL §3.1), so a new device recovers it and the self-name decrypts everywhere the account signs in — the cross-device self-view. No other account holds the vault key, so no other account can read this ciphertext; the server holds only the ciphertext.

Crypto: `CryptoCore.sealOwnDisplayName(_:)` / `openOwnDisplayName(_:)` — `BlobCrypto.seal/open` (AES-256-GCM) under `vaultKey.symmetricKey`. This is the vault-key analogue of the content-key field seal (`VaultCryptoService.sealField`), with the vault key as the symmetric key directly (no content-key indirection — the self-name has exactly one audience, self, and the vault key *is* self's private key).

### 3.2 Co-member view — under each Click's group key

For each Click the account is an **active member** of, it seals its display name under **that Click's group key** and stores it on its own `membership.member_name_ciphertext` (with a `member_name_version` bump) via `set_member_name`. Every co-member of that Click holds the group key (PROTOCOL §6.2), so every co-member decrypts the name; the server, holding only ciphertext, reads neither the roster nor the name.

This is the exact treatment Click names already get (migration 0023) — "the name is just one more thing the group key locks" — applied per membership instead of per Click. The member sets their own name (it is the caller's own `membership` row that is written), and only once they actually hold the group key:

- **the creator** holds it immediately after `create_click` distributes group-key v1 to self;
- **an admitted member** holds it after admission distributes the current group key to them.

Crypto: `CryptoCore.sealMemberName(_:forClick:)` / `openMemberName(_:forClick:)` — delegates to the existing group-key field seal (`sealClickName`/`openClickName` machinery, `GroupKeyService.sealField`/`openField`).

### 3.3 Pending-member view — under the inviter's identity public key (ECIES)

The chicken-and-egg case. The admin must see **who they are admitting before the group key is shared** (admission is the moment the group key is distributed — §6.2 — so a pending member cannot yet seal under the group key, and the admin cannot read a group-key-sealed name from a non-member). The previewer is also not yet entitled to the Click's interior.

So at join time the joiner seals their display name under the **inviter's identity public key** (ECIES over P-256 — the same asymmetric wrap that delivers group keys, PROTOCOL §3.3) and stores it on their pending `membership.pending_name_ciphertext` via `set_pending_name`. The invite link carries the inviter's identity public key (ADR-0011), so the joiner has the wrap target in hand. The admin — who holds the matching **identity private key** in the Secure Enclave — decrypts it from the `list_pending_members` read.

This is exactly the audience we want: only the holder of that one identity private key (the inviter/admin) can read a pending member's name. Not the server, not other members, not other admins (see the beta assumption, §9).

Crypto: `CryptoCore.sealNameForInviter(_:inviterIdentityPubkey:)` (ECIES encrypt-to-pubkey of the name bytes) / `openPendingMemberName(_:)` (decrypt with the account's own Enclave identity private key). The primitive is `KeyWrap` (ECIES over P-256) — the same one that wraps group keys; the name bytes are sealed under a fresh ephemeral-derived AES-256-GCM key whose ECDH target is the inviter's public key (see §6 for why we add a thin `KeyWrap.sealToPublicKey` rather than re-using `wrap`, which only takes a `SymmetricKey`).

### 3.4 Inviter-name view — under the Click's group key (on the invite)

The mirror of §3.3, the other direction. The **invitee** previewing an invite should see who invited them and the Click name. The invite link carries the Click's **group key** (ADR-0011), so the inviter seals **their own** display name under that group key and stores it on the `invite.inviter_name_ciphertext` column at `create_invite` time; `peek_invite` returns it and the previewer decrypts it with the group key from the link.

This is group-key field-seal again (§3.2's machinery), only the storage site is the invite row instead of a membership row, and the value is the *inviter's* name rather than the reader's own.

Crypto: `CryptoCore.sealInviterName(_:forClick:)` / `openInviterName(_:forClick:)` — delegates to the same group-key field seal as member/Click names.

> **Why both directions are needed.** §3.3 lets the admin see the joiner before admitting (group key not yet shared → seal to the admin's identity pubkey). §3.4 lets the invitee see the inviter before joining (invitee holds the group key from the link → seal under the group key). The two are independent ciphertexts of two different people's names, stored on two different rows.

---

## 4. Storage columns

All additive + idempotent (`add column if not exists`), all `bytea`, all nullable (a NULL ciphertext is a not-yet-set / legacy name, handled fail-closed on read). Migration **0027** (0026 is the concurrent `can_capture` agent's — do not use it):

| Table | Column | Sealed under | Set by | Read by |
|-------|--------|--------------|--------|---------|
| `account` | `display_name_ciphertext bytea` | vault key | `set_my_display_name` | the account itself (self-view) |
| `membership` | `member_name_ciphertext bytea` | the Click's group key | `set_member_name` (the member, once they hold the key) | `list_click_members` (co-members) |
| `membership` | `member_name_version int` | — | `set_member_name` (bumped) | `list_click_members` (lets a reader prefer the newest after a re-seal) |
| `membership` | `pending_name_ciphertext bytea` | the inviter's identity public key (ECIES) | `set_pending_name` (the joiner, at join) | `list_pending_members` (the admin) |
| `invite` | `inviter_name_ciphertext bytea` | the Click's group key | `create_invite` (the inviter) | `peek_invite` (the invitee) |

The `invite` table is `public.invite` (migration 0016); its `id` is the shareable token.

No plaintext name column is ever added. There is no `account.display_name` text column at all (unlike person/Click names, the account name has no legacy plaintext to retire — it is born ciphertext-only).

---

## 5. RPC surface

All `security definer`, `set search_path = ''`, schema-qualified, `EXECUTE` to `authenticated` only (revoked from `public`, `anon`) — the family conventions. PII crosses as **base64 TEXT** params decoded in-SQL with `decode(..., 'base64')` (never a raw `bytea` param — the double-encode trap), and is returned with `encode(..., 'base64')` (the client decodes with `.ignoreUnknownCharacters` for the Postgres 64-char newline wrap).

| RPC | Signature | Gate | Notes |
|-----|-----------|------|-------|
| `set_my_display_name` | `(p_name_ciphertext_b64 text) -> void` | self (`auth.uid()`) | upsert `account.display_name_ciphertext` for the caller |
| `set_member_name` | `(p_click_id uuid, p_name_ciphertext_b64 text) -> void` | active member (`is_member`) | set the caller's own `membership.member_name_ciphertext`; bump `member_name_version` |
| `set_pending_name` | `(p_invite_token text, p_name_ciphertext_b64 text) -> void` | the caller's own membership in the invite's Click | set `pending_name_ciphertext` on the caller's pending membership |
| `list_click_members` | `(p_click_id uuid) -> table(account_id uuid, is_admin bool, can_capture bool, member_name_ciphertext text, member_name_version int)` | member-only (empty for non-members) | active members; name as base64 ciphertext |
| `list_pending_members` *(extended)* | adds `pending_name_ciphertext text` to the existing row | admin-gated (existing) | base64 ciphertext of the pending name |
| `create_invite` *(extended)* | adds `p_inviter_name_ciphertext text default null` | admin-gated (existing) | stores `invite.inviter_name_ciphertext`; default keeps existing callers compiling |
| `peek_invite` *(extended)* | adds `inviter_name_ciphertext text` to the returned row | none (a live token is the auth, existing) | base64 ciphertext of the inviter name |

**`set_member_name` does not verify the caller holds the group key** — it cannot (the server has no keys). It gates on active membership. The *client* only calls it once it holds the group key; a member who somehow wrote a name they can't seal correctly simply produces a ciphertext nobody can open, which fails closed on read. This is consistent with `update_click`'s name re-seal, which is also a blind ciphertext write.

`list_click_members`, `set_member_name`, and the `list_pending_members` / `create_invite` / `peek_invite` extensions must **not** alter the bodies of `create_click` / `admit_member` / `join_click` (the concurrent `can_capture` agent owns those). Member-name distribution rides on these **separate** RPCs the client calls *after* those flows.

---

## 6. CryptoCore seams

New seams on `ios/MyClick/Crypto/CryptoCore.swift`, each reusing an existing primitive (no new cryptography):

```
// Self-view — under the vault key (the account's own private key)
func sealOwnDisplayName(_ name: String) throws -> Data
func openOwnDisplayName(_ ciphertext: Data?) throws -> String?

// Co-member view — under the Click group key (delegates to the Click-name seam)
func sealMemberName(_ name: String, forClick clickID: UUID) async throws -> Data
func openMemberName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String?

// Inviter-name view (on the invite) — also under the Click group key
func sealInviterName(_ name: String, forClick clickID: UUID) async throws -> Data
func openInviterName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String?
// (a group-key-in-hand overload for create_invite, which already holds the key:)
func sealInviterName(_ name: String, underGroupKey groupKey: GroupKey) throws -> Data

// Pending-member view — under the inviter's identity public key (ECIES)
func sealNameForInviter(_ name: String, inviterIdentityPubkey: Data) throws -> Data
func openPendingMemberName(_ ciphertext: Data?) throws -> String?
```

- **Vault-key seal/open** use `BlobCrypto.seal/open` under `vaultKey.symmetricKey` — a thin add to `VaultCryptoService` (`sealUnderVault(_:)` / `openUnderVault(_:)`) that `CryptoCore` delegates to. (The existing `sealField(_:with:)` takes a content key; the self-name has no content-key indirection, so it seals under the vault key directly.)
- **Group-key seal/open** delegate to the existing `sealClickName(_:forClick:)` / `openClickName(_:forClick:)` group-key field machinery (recovers the newest held group-key version, AES-256-GCM under it). The member-name and inviter-name seams literally call the same `groupKeyService().sealField/openField`.
- **ECIES to-pubkey** uses `KeyWrap` (ECIES over P-256). `KeyWrap.wrap` currently only seals a `SymmetricKey`; the name is arbitrary bytes, so we add a sibling `KeyWrap.sealToPublicKey(_ plaintext: Data, under: P256.KeyAgreement.PublicKey) -> Data` / `openFromIdentity(_:with: IdentityKey) -> Data` that performs the **identical** ephemeral-ECDH → HKDF-SHA256 → AES-256-GCM construction on the *plaintext bytes* instead of a key's raw bytes (the only difference is the payload). Reusing the established primitive and its exact framing — no new cryptography, no parallel construction.

`openPendingMemberName` decrypts with the account's own bootstrapped `IdentityKey` (the Secure Enclave private half performs the ECDH; on the simulator the software-key fallback does). It throws `notBootstrapped` if the identity key isn't established; an undecryptable ciphertext returns `nil` (fail-closed), never a crash or plaintext.

---

## 7. Client wiring (foundation only)

1. **"Your name" inline field.** On `SettingsView`'s Account section (ships in every build), a "Your name" row, signed-in only. Minted with a default (`"You"`) under a dashed-underline affordance (`DashedUnderline`), edited inline, persisted on focus-out — no Save button, no blank form (the project rule). On edit it:
   - seals under the vault key → `set_my_display_name`;
   - for each Click the account is an **active member** of (from `list_my_clicks`), seals under that group key → `set_member_name`, so the member list updates.
   A small per-account `AppSettings` stamp records that the name was set, so the field shows the last-saved value across launches without an extra read.

2. **Create-Click path** (`AccountProvisioner.createClickEstablishingGroupKey`): after group-key v1 is distributed to self, seal own name under that key → `set_member_name` (the creator is now a visible co-member).

3. **Admission path** (`PendingMembersModel.admit`): unchanged in order — the *admitted member's* own name was set when they sealed under the inviter pubkey at join; after admission they re-seal under the now-held group key on their next "Your name" save / first member-list read. (No admin action seals the new member's name — the admin can't; the member does.)

4. **Join path** (`JoinViewModel.join`): after `join_click`, seal own name under the **inviter's identity pubkey** (from `peek_invite`, ADR-0011) → `set_pending_name`, so the admin sees who's waiting.

5. **Invite-creation path** (`create_invite` caller): seal own name under the Click's group key → pass as `inviter_name_ciphertext`, so the invitee sees who invited them.

The **member-list / approvals / invite-preview UI is out of scope** — a later stage consumes these RPCs. This slice ships the seams, the storage, the RPCs, and the write-side wiring.

---

## 8. The rotation implication

A name sealed under the group key (`member_name_ciphertext`, `inviter_name_ciphertext`) is bound to a **group-key version**. When the group key rotates (a member leaves / is removed — PROTOCOL §6.4), a name sealed under the old version will fail-closed under the new version (no leak — just a nameless member until re-sealed). So **rotation must re-seal every group-key-sealed name field**, exactly as it already must re-seal `click.name_ciphertext`.

This is added to the existing `GroupKeyService.rotate()` M3 TODO (the one that already flags re-sealing `click.name_ciphertext`): the TODO is extended to name `membership.member_name_ciphertext` (and, where applicable, `invite.inviter_name_ciphertext`) as fields the leave/remove rotation flow must re-seal under the new version. `rotate()` has no production caller yet (leave/remove isn't shipped), so this is a documented obligation for that feature, not a behaviour change this slice makes.

The self-name (`account.display_name_ciphertext`, vault key) and the pending name (`pending_name_ciphertext`, inviter pubkey) are **not** group-key-bound and are unaffected by rotation.

---

## 9. The beta assumption: inviter == admitting admin

The pending-name path (§3.3) seals to the **inviter's** identity public key (the key carried in the invite, ADR-0011). The reader is the **admitting admin**. For the name to decrypt, **the inviter must be the admin who admits** — true in beta, where a single admin both creates the invite and works the admit queue.

If a *different* admin admits (multi-admin Clicks), they hold a different identity private key and cannot decrypt the pending name; the admit queue then fails closed to the id-stub placeholder for that row — no leak, just no name. Resolving that needs either (a) sealing the pending name to *every* current admin's pubkey, or (b) a deferred reveal once the group key is distributed at admission. Both are post-beta. This assumption is recorded here and in the data-model delta so the multi-admin gap is a known, bounded limitation, not a surprise.

---

## 10. Fail-loud / fail-closed discipline

- **Writes fail loud** (CLAUDE.md "no silent fallbacks"): a crypto error sealing any name **throws**, and the write aborts. A plaintext name is **never** sent to any RPC. If a member can't seal under the group key (not held), the member-name write is skipped loudly, not degraded to plaintext.
- **Reads fail closed**: a name that can't be decrypted (wrong/absent key, tampered ciphertext — AES-GCM is authenticated, so it throws rather than yielding junk; or a NULL legacy ciphertext) resolves to **nil**, and the surface shows a neutral id-stub placeholder. Never a crash, never a plaintext leak, never a wrong name.
- **The server reads none of it.** Every column is ciphertext; every RPC param is base64 ciphertext; every read returns base64 ciphertext. The "what we store" promise holds for the account name.

---

## 11. What is out of scope

- Member-list UI, approvals UI, invite-preview UI (later stage; consumes these RPCs).
- `is_biometrically_enrolled` on the member list (not trivially available this slice).
- Multi-admin pending-name reveal (§9 — beta assumes inviter == admitting admin).
- Applying migration 0027 to Supabase (the file is written; a human applies it).
- Editing `create_click` / `admit_member` / `join_click` bodies (the `can_capture` agent owns those).

---

## 12. Conflict-risk notes (concurrent agents)

- **Migration number**: this is **0027**. 0026 is the concurrent `can_capture` agent's. Do not touch 0026.
- **`create_click` / `admit_member` / `join_click` bodies**: NOT edited here. `list_click_members` returns `can_capture` as a plain column read, which overlaps the `can_capture`-feature agent's *surface* but not its RPC bodies — if that agent changes the `can_capture` semantics, `list_click_members` simply reflects the column.
- **`AccountProvisioner.swift`**: this slice adds a `set_member_name` call inside `createClickEstablishingGroupKey` after distribution. A UI agent touching the create-Click flow should expect that addition.
- **`ApiClient.swift` / `ApiTypes.swift`**: new methods + row types appended; extends `PendingMemberRow` (adds `pendingNameCiphertextBase64`), `PeekInviteRow` (adds `inviterNameCiphertextBase64`), and `CreateInviteParams` (adds `inviterNameCiphertextBase64`, with a defaulted init so existing callers compile). A UI agent constructing those rows in fakes should use the memberwise inits with defaults.
- **`data-model.md`**: edits confined to a **new dedicated subsection** (§9.6) to minimise conflict with the concurrent `can_capture` agent's data-model edits.
