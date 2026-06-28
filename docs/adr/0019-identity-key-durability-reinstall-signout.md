# ADR 0019 — Identity-key durability: surviving reinstall / sign-out without orphaning peer-Click group keys

*Status: ACCEPTED (2026-06-28) — Options **B + D** chosen: keep the identity key Enclave-bound, escrow the group keys for Clicks you own/admin (seal under the vault key, stored server-side; recover + re-wrap to a fresh identity key on identity-key loss), and fail loud when a Click's key can't be opened. Option A (escrow the identity key) and Option C (peer-only re-wrap) are rejected as the primary fix — A weakens the device-bound posture for all keys, C cannot help a sole-member Click. Owns the PROTOCOL.md §3.1 / §6.7 / §10.2 delta (landing in the public myclick-protocol repo, spec-first before the crypto code). Tracks [#495](https://github.com/carlheinmostert/myClick/issues/495).*

## Table of contents

1. [Context](#1-context)
2. [The decision — four options](#2-the-decision--four-options)
3. [Recommendation](#3-recommendation)
4. [Honest limits](#4-honest-limits)
5. [Consequences](#5-consequences)
6. [References](#6-references)

## 1. Context

### 1.1 What broke

On staging, a peer Click (MostertVille) stopped being recognised by the camera even though its enrolled people are the owner's own family, and the owner's **family Click kept recognising** them. Diagnosed in code, not guessed:

- The **vault key** (which reconstructs your own family/people) is a software key **escrowed to iCloud Keychain** — so it survives reinstall and a re-sign-in. That is why family came back.
- A **peer Click needs its group key**, which the device unwraps with the **identity key**. The identity key is minted in the **Secure Enclave** and stored with `kSecAttrSynchronizable = false` — "device-bound; never to iCloud Keychain" (`ios/MyClick/Crypto/IdentityKeyStore.swift`). An Enclave private key cannot leave the device by construction.
- When the device no longer holds the original identity key, the server-side `group_key_wrap` (sealed to that key) cannot be opened. The roster decrypt for that Click fails every pass; the Click is dropped from the recognition union fail-closed (`BackendRosterProvider`), and the people fall to obscured.

The server data is fully intact (single un-rotated group key, the wrap exists, embeddings present); nothing is lost server-side. The failure is purely that the device cannot unwrap.

### 1.2 Why it is permanent for a sole-member Click

The transient cold-start variant of this (a peer Click's key not yet warmed on first launch) already self-heals via the bounded auto-retry shipped for [#493]. This is the **permanent** variant: the key is gone, not late. For a Click where the owner is the **only member** (MostertVille), there is **no other member** who could re-wrap the group key to the owner's new identity key — so the group key is genuinely orphaned and unrecoverable on the new key.

### 1.3 The constraint we are deciding against

[ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) and PROTOCOL.md §3.1 / §10.2 deliberately make the identity key **Enclave-bound and device-only**: an iCloud-account compromise alone must not be able to decrypt a Click. That is a core part of the "privacy is the product" posture. The tension: the **vault key is already escrowed to iCloud Keychain** (for family recovery), so the threat model already accepts iCloud escrow for *one* recovery path. The decision is whether — and how — to extend recoverability to the **group-key** path without giving away more of the device-bound guarantee than we mean to.

### 1.4 Scope

This is **not** dev-only. Any production user who deletes and reinstalls the app, signs out and back in, or moves to a new device will lose access to every peer/school Click's group key and stop recognising those Clicks' people, with no in-app recovery where they are the only/last admin. Today the miss is **silent**.

## 2. The decision — four options

### Option A — Escrow the identity key (software key in iCloud Keychain, like the vault key)

Make the identity key a P-256 **software** key with `kSecAttrSynchronizable = true`, exactly the pattern the vault key already uses.

- **Fixes:** every Click, every loss mode (reinstall / sign-out / new device), automatically and transparently. By far the simplest to build and maintain.
- **Cost:** the identity private key now lives in iCloud Keychain, so an **iCloud-account compromise can decrypt every Click's group key**, not just your family. This removes the device-bound property entirely and contradicts PROTOCOL.md §3.1. It is the biggest weakening of the four.

### Option B — Keep the identity key Enclave-bound; escrow GROUP keys for Clicks you own/admin

Leave the identity key in the Enclave (unchanged posture). Separately, when you **own/admin** a Click, back up that Click's **group key** to your vault (the already-escrowed path). On identity-key loss, recover the group key from the vault and **re-wrap** it to your new identity key.

- **Fixes:** the sole-member / owner orphan (you self-recover and re-wrap) while preserving the strong Enclave identity posture. The escrow surface that grows is **only the per-Click group keys you already hold**, not the master identity key.
- **Cost:** a shared secret (the group key) now also sits in one member's personal iCloud vault, so an iCloud compromise of an **owner** exposes that Click's photos (scoped, narrower than A). More moving parts: a group-key vault-backup at create/admit time plus a re-wrap recovery flow. Only covers Clicks whose key you held at backup time; a Click you joined as a non-admin and then lost your key for still needs a peer re-wrap (Option C).

### Option C — Peer / admin re-wrap on re-admission (no new escrow)

Another member re-wraps the group key to your new identity key when you re-provision.

- **Fixes:** multi-member Clicks, with no new escrow surface.
- **Cost:** **useless for sole-member Clicks** (no other member exists). Manual / requires a re-admission step.

### Option D — Fail loud (a complement to any of A/B/C, do regardless)

When a Click's group key cannot be opened on this device, surface an explicit "this Click's key can't be read on this device — re-key needed" instead of silently not recognising. Today the miss is invisible (it cost a long live debug to even attribute).

- **Fixes:** the *confusion*, not the durability. Should ship with whatever durability option is chosen.

## 3. Recommendation

**Option B + Option D**, with Option A noted as the simpler alternative if the team prefers it.

Rationale: the product's whole pitch is the strongest device-bound posture, and Option A discards that for *all* keys (the identity key unlocks everything). Option B keeps the identity key Enclave-locked and makes only the per-Click keys recoverable, and only for Clicks you own — a smaller, scoped escrow surface that still fixes the practical orphan, including the sole-member case that bit us. Option D is non-negotiable regardless of the durability choice.

Counter-argument to weigh: the vault key is **already** in iCloud, so Option A is "only" extending an accepted mechanism, and it is dramatically simpler (one key-store change vs a backup + re-wrap flow) and covers every case (incl. non-admin members). If simplicity and completeness outweigh the marginal posture loss, A is defensible. **This is a founder threat-model call.**

Either way: neither A nor B can recover the **currently** orphaned MostertVille — its key predates any fix — so it is being **recreated** now. The chosen fix prevents *future* orphans.

**Decision (2026-06-28):** accepted as recommended — **Option B + Option D**. The PROTOCOL.md §3.1 / §6.7 / §10.2 delta lands spec-first in the public myclick-protocol repo before the crypto code.

## 4. Honest limits

- The fix is forward-looking: existing orphaned group keys (and the 223 MostertVille photos sealed to the lost key) are **unrecoverable**.
- Any option that escrows more key material widens the iCloud-compromise blast radius; that trade is the substance of this decision, not a side effect.
- Option B's "re-wrap from a vault-backed group key" still depends on the vault (iCloud) being intact — it moves the single point of recovery, it does not eliminate one.

## 5. Consequences

- The chosen option lands a normative `PROTOCOL.md` §3.1 / §10.2 (identity-key persistence posture) and §6 (key distribution / recovery) update **before** code, per "protocol spec first, code second."
- Add the fail-loud (Option D) signal regardless, so an unopenable Click is never again a silent miss.
- Production reinstall/account-recovery flows must be tested against whichever option is chosen.

## 6. References

- Issue [#495](https://github.com/carlheinmostert/myClick/issues/495) — the durability bug this ADR resolves.
- [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) — roster key wrapping via Secure-Enclave self-ECDH (the identity-key posture this revisits).
- [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md) — membership / group-key distribution on admin admission.
- Issue #493 — the transient cold-start variant (self-healing auto-retry, already shipped); distinct from this permanent variant.
- `PROTOCOL.md` §3.1, §10.2, §6 — the normative crypto sections this ADR will update once decided.
