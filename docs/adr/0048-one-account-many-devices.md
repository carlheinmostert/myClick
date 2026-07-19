# ADR 0048 — One account, many devices: converge on the device-key ledger the protocol already specifies

*Status: **Proposed** (2026-07-19; drafted autonomously at Carl's instruction, awaiting founder decision on §3 and §6). **Extends [ADR-0019](0019-identity-key-durability-reinstall-signout.md)** to a case that ADR none of its four options considered: two devices signed into one account **at the same time**. ADR-0019 reasoned exclusively about *sequential* loss — a device is lost, reinstalled, or replaced, and a successor arrives after it. Its Option B escrow and Option D banner are both correct and stay in force; neither is weakened here. Nothing in this ADR relaxes the Enclave-bound identity posture of [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) or PROTOCOL.md §3.1 — Option A of ADR-0019 (escrow the identity key) remains rejected and is **not** revived. Refs #880; relates to #495 (the sequential variant), #501, #502.*

## Table of contents

1. [Context](#1-context)
2. [What actually happens today](#2-what-actually-happens-today)
3. [The decision](#3-the-decision)
4. [Why not the cheap fix](#4-why-not-the-cheap-fix)
5. [Staging](#5-staging)
6. [The open founder call](#6-the-open-founder-call)
7. [Honest limits](#7-honest-limits)
8. [Consequences and what is owed](#8-consequences-and-what-is-owed)
9. [Relates to](#9-relates-to)

## 1. Context

myClick authenticates with passkeys, and passkeys sync through iCloud Keychain by design. A user who sets up a passkey on one iPhone can sign in on their iPad, on a replacement phone, or on a second phone, without any recovery ceremony — that is the entire point of a passkey, and it is a property we chose deliberately.

Signing in is the easy half. The hard half is that a Secure Enclave private key **cannot** sync, by construction, and we do not want it to — that device-boundness is the property [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) and PROTOCOL.md §3.1 exist to protect, and ADR-0019 explicitly rejected escrowing it. So the second device necessarily arrives holding portable *authentication* and a brand-new *crypto identity*, with no group keys wrapped to it.

**The protocol spec already solved this.** PROTOCOL.md §6.2 specifies a per-Click **device-key ledger** that pins the exact tuple `(account_id, device_id, P-256 public key, fingerprint)` in a closed, sorted, admin-authorised, CAS-monotone record; a **device-link ceremony** in which a fresh 256-bit `S_invite` travels out of band (QR or an external E2EE channel — an HTTPS page, redirect, relay row, or APNs payload is forbidden) and yields a `device_key_proof` the admin verifies against a displayed 64-character fingerprint before approval. It states the governing rule in one sentence:

> "A replacement/new device uses the same construction with a fresh device-link secret delivered by an already-pinned device or a current admin; current membership or a server-returned key alone never authorises a new device."

§6.2.2 goes further and makes per-device recipient wraps normative for Stream epochs, requiring the data model to represent `(world_id, click_id, stream_epoch_id, stream_epoch_generation, recipient_account_id, recipient_device_id)` **explicitly**, and calling inference from current membership alone **non-conforming**.

None of that is built. The implementation shipped a one-device subset, and the subset is not merely incomplete — it is actively destructive when a second device appears. This ADR is therefore not a design exercise. The design exists and is normative. This ADR records the divergence, decides how we converge, and decides what we do about the damage in the meantime.

**This is a launch-blocking capability, not an edge case.** It covers every user who upgrades their iPhone, every household with an iPad, and every school replacing a staff device. "I got a new phone" must not silently break the old one.

## 2. What actually happens today

The account row carries a **single** identity-key slot — `account.identity_public_key`, one nullable `bytea` column (migration 0001). There is no device table anywhere in `supabase/migrations/`; the only per-account multi-row tables are APNs routing tokens, which carry no key material. Group-key wraps are keyed the same way: `unique (group_key_version_id, account_id)` (migration 0002), with no device column.

Registration overwrites unconditionally. `create_account` upserts with `set identity_public_key = coalesce(excluded.identity_public_key, ...)`, and a signing-in device always sends a non-null key, so the newcomer wins. `publish_identity_key` is blunter still — `set identity_public_key = p_pubkey` — and its own comment names the case without flagging the consequence: *"registers/replaces the caller's Secure Enclave public key (new-device path)."*

So the second device does not fail to get keys. **It takes the first device's keys away.**

And because `CryptoCore.heldGroupKeyVersion` does not consult a local cache — it fetches wraps from the server and tries to unwrap them with the local Enclave key — the damage does not settle. Each device, on each cold launch, re-registers its own key and re-wraps to itself:

| Event | Effect |
| --- | --- |
| Device A cold-launches | Re-registers A's key, recovers and re-wraps to itself — **B is orphaned** |
| Device B cold-launches | Re-registers B's key, recovers and re-wraps to itself — **A is orphaned** |

Whichever device launched most recently works. The other shows ADR-0019's Option D banner. Indefinitely. This is a **mutual-degradation loop**, not a static break, and it is invisible except through that banner — which tells the user to re-join or ask an admin to re-admit them, the *sequential* remedy, which cannot fix a concurrent conflict because the fix is immediately undone by the other device's next launch.

Two things are working correctly and are worth stating so they are not mistaken for the fault. The vault-key escrow is genuinely iCloud-synced (`kSecAttrSynchronizable = true`, accessible after first unlock rather than this-device-only), exactly as ADR-0019 Option B intended. And ADR-0019's recovery pass runs automatically on every sign-in and cold launch — it is not gated behind a debug action. Recovery works; it is simply admin-gated server-side (`distribute_group_key` raises unless the caller is an admin), so it heals only Clicks the account administers — and in healing them, it is precisely the mechanism that clobbers the other device. The sign-in method is irrelevant: magic-link and passkey converge on the identical provisioning path.

There is one vestigial trace of the intended design. `StreamEnvelopeCrypto.deviceID(fromIdentityPublicKey:)` reads like a per-device identifier but is a SHA-256 of the account's *single* identity public key — so it silently changes identity when a second device overwrites the slot. It is used for publisher envelope binding, not for registration or wrap lookup, but it is a live example of device-shaped code resting on an account-shaped fact.

## 3. The decision

**Converge on PROTOCOL.md §6.2 / §6.2.2 as written. Do not redesign, and do not implement a subset of it that skips the ledger.**

Concretely, three commitments:

1. **An account has many devices, and the server knows it.** A device table holds `(account_id, device_id, identity_public_key, fingerprint, created_at, label)`. Registering a device **adds a row**; it never overwrites another device's row. The single `account.identity_public_key` column becomes a compatibility shim during migration and is then retired.

2. **Key material is wrapped per device, never per account.** Group-key wraps and Stream-epoch recipient wraps both key on `(…, recipient_account_id, recipient_device_id)`, as §6.2.2 already requires.

3. **A new device is authorised by a ceremony, never by the server's say-so.** Admission of a device follows §6.2: an out-of-band `S_invite`, a `device_key_proof`, a human-verified fingerprint, and an atomic pin into the Click device-key ledger. Per the spec, a server-returned key alone never authorises a device — which means the relay cannot insert a decryption target on its own.

**Interim, until (1)–(3) land: stop the destruction, and be honest about it.** A device that finds the account already registered to a *different* device key must not silently overwrite it. It fails loud — "this account is already active on another device" — and the user gets a deliberate, explicit takeover action rather than a silent one. The interim deliberately does **not** grant multi-device; it converts silent mutual destruction into an honest refusal with a visible escape hatch. That is a strictly smaller claim than the capability, and it is the part that is safe to ship first.

## 4. Why not the cheap fix

The tempting shortcut is (1) and (2) without (3): add a device table, make wraps per-device, skip the ceremony and the ledger. It would make Carl's two phones work, and it is perhaps a fifth of the effort.

**It is forbidden by the spec, and the spec is right to forbid it.** Without the ledger, the set of devices a wrapping client will encrypt to is whatever the server returns. A compromised or malicious relay could add a device row and receive a valid group-key wrap for it — the relay would have inserted itself as a decryption target without any member ever approving it. §6.2 closes exactly that hole: every wrapping client authenticates the ledger and byte-compares the target public key before ECDH, and treats raw relay key columns as routing copies, never trust roots.

That is not a theoretical nicety for this product. "The company holding the servers cannot decrypt anything sensitive" is the architectural claim myClick is built on, and it is the claim a school's DPIA will be assessed against. A device list the server can extend at will would quietly convert that claim into "the company holding the servers *promises* not to decrypt anything sensitive." We would be shipping the shortcut into the one place where the shortcut is the product.

So: per-device wraps and the ledger land **together**, or neither lands.

## 5. Staging

| Stage | Content | Ships |
| --- | --- | --- |
| **0 — Stop the destruction** | Non-destructive device registration; a second device is refused with an honest message and an explicit takeover action; conflict is visible instead of silent | Interim, small, independently valuable |
| **1 — Devices exist** | Device table, device identity registration, per-device group-key wraps, distribution fans out to every device of every member account | Requires migration + RPC + client |
| **2 — The ledger** | Per-Click device-key ledger: sealed, sorted, CAS-monotone, admin-authorised; wrapping clients authenticate it and byte-compare before ECDH | The security-critical half of Stage 1; **must not ship separately from it** |
| **3 — The ceremony** | `S_invite` out-of-band delivery, `device_key_proof`, fingerprint approval UI, single-use consumption and zeroing | The user-facing half |
| **4 — Stream epochs** | Per-device Stream-epoch recipient wraps per §6.2.2; retire the account-derived `deviceID` shim | Can follow once devices exist |

Stage 0 is a bug fix. Stages 1–4 are a feature, and 1+2 are indivisible per §4.

## 6. The open founder call

Two questions are genuinely Carl's, and this ADR does not answer them:

**Who may authorise a new device?** §6.2 allows either "an already-pinned device or a current admin." For a family Click the natural answer is the account's own other device — you approve your new phone from your old one, which needs no third party and is the flow users expect from Apple. For a school Click, requiring the school admin to approve every staff device is a real administrative load but also exactly the control a school is buying. These may want different answers, and "same answer everywhere" is itself a defensible choice.

**What happens to a member with no second device and no reachable admin?** The honest answer today is that they cannot add a device, which is a hard floor for a parent whose only phone was lost. ADR-0019 Option B already covers the *admin* case via vault escrow. The non-admin, single-device, lost-phone case remains genuinely unrecoverable, and this ADR does not fix it. Whether that floor is acceptable at launch, or whether it needs a fourth recovery route, is a threat-model call of the same kind ADR-0019 §3 flagged and left to the founder.

## 7. Honest limits

- **Forward-looking only.** Devices already orphaned by a clobber do not self-heal. Group keys already lost with a device key remain lost, exactly as ADR-0019 §4 recorded.
- **Stage 0 picks a winner arbitrarily.** Whichever device holds the slot when Stage 0 lands keeps it; the other must take over explicitly. On an account that has already ping-ponged, that is a coin toss decided by which device launched last.
- **The ceremony is friction, deliberately.** Adding a device will require an approval step. That is the cost of the relay not being a trust root, and it should be presented to users as a safety property rather than apologised for.
- **This does not make an account portable to a device the user does not physically hold.** Nothing here weakens the endpoint concession: a device that legitimately holds a key can still exfiltrate what it holds.

## 8. Consequences and what is owed

- PROTOCOL.md needs **no normative change** — the spec already says all of this. What is owed is the reverse: the code must catch up, and any *interim* divergence (Stage 0's single-device refusal) should be recorded as a known, temporary deviation rather than quietly tolerated.
- The `account.identity_public_key` column and both RPCs that write it (`create_account`, `publish_identity_key`) are on a retirement path. Anything reading that column — including `StreamEnvelopeCrypto.deviceID(fromIdentityPublicKey:)` — must move to the device table.
- ADR-0019's Option D banner copy is now **wrong for the concurrent case**. It advises re-joining or asking an admin to re-admit, which cannot resolve a two-device conflict. It needs a second message for "active on another device."
- Stages 1+2 are a cryptographic change and land spec-first, code-second, with the device-key ledger tested against relay-insertion attempts specifically — a test that asserts a wrap is refused for a device absent from the ledger.
- The two-phone testing rig (workline AK) should use **two accounts**, not one account on two phones, until Stage 1 lands. One account on two devices is the broken configuration and will produce misleading results.

## 9. Relates to

- [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) — the Enclave-bound identity posture this ADR preserves
- [ADR-0019](0019-identity-key-durability-reinstall-signout.md) — the sequential-loss case; Options B and D stay in force
- [ADR-0030](0030-notification-crypto-bridge-cached-group-key.md) — the NSE group-key cache, which is per-device by nature and will need the same treatment
- PROTOCOL.md §3.1 (identity key), §6.2 (device-key ledger and link ceremony), §6.2.2 (Stream epochs and per-device recipient wraps)
- #880 (this, the concurrent case), #495 (the sequential case), #501, #502
