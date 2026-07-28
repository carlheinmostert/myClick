# ADR 0048 — One account, many devices: converge on the device-key ledger the protocol already specifies

*Status: **Accepted** (2026-07-19; founder decision, Carl), **amended 2026-07-28** — see [§10](#10-amendment-2026-07-28--stage-0-also-caught-the-sequential-case). The amendment records a regression this ADR did not anticipate: Stage 0's refusal fires on a **reinstalled** device as well as a concurrent second one, which disables the recovery [ADR-0019](0019-identity-key-durability-reinstall-signout.md) chose for exactly that case — so the claim below that ADR-0019's "Option B escrow and Option D banner are both correct and stay in force" is, for a wiped device, **no longer true**. It adds a dormancy-gated reclaim to restore it, which is deliberately NOT the on-demand takeover control §3 rejected. Both §6 questions are now answered — the **own-device route is built first** (§6.1) and the **single-device-no-admin floor is accepted for v1** (§6.2) — and §7's account of that floor has been **corrected**, because the draft overstated it. Carl also decided **not to build the Stage 0 takeover control** (§3). **Extends [ADR-0019](0019-identity-key-durability-reinstall-signout.md)** to a case that ADR none of its four options considered: two devices signed into one account **at the same time**. ADR-0019 reasoned exclusively about *sequential* loss — a device is lost, reinstalled, or replaced, and a successor arrives after it. Its Option B escrow and Option D banner are both correct and stay in force; neither is weakened here. Nothing in this ADR relaxes the Enclave-bound identity posture of [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) or PROTOCOL.md §3.1 — Option A of ADR-0019 (escrow the identity key) remains rejected and is **not** revived. Refs #880; relates to #495 (the sequential variant), #501, #502.*

## Table of contents

1. [Context](#1-context)
2. [What actually happens today](#2-what-actually-happens-today)
3. [The decision](#3-the-decision)
4. [Why not the cheap fix](#4-why-not-the-cheap-fix)
5. [Staging](#5-staging)
6. [The founder calls, now decided](#6-the-founder-calls-now-decided)
7. [Honest limits](#7-honest-limits)
8. [Consequences and what is owed](#8-consequences-and-what-is-owed)
9. [Relates to](#9-relates-to)
10. [Amendment (2026-07-28) — Stage 0 also caught the sequential case](#10-amendment-2026-07-28--stage-0-also-caught-the-sequential-case)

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

**Interim, until (1)–(3) land: stop the destruction, and be honest about it.** A device that finds the account already registered to a *different* device key must not silently overwrite it, and must not touch shared key state — no re-wrap, no recovery pass. It says so plainly in the viewfinder instead. The interim deliberately does **not** grant multi-device; it converts silent mutual destruction into an honest refusal. That is a strictly smaller claim than the capability, and it is the part that is safe to ship first.

**No takeover control ships with Stage 0** (founder decision, 2026-07-19). The draft proposed pairing the refusal with a deliberate takeover action, and `claim_identity_key(p_pubkey, p_force)` exists in migration 0085 for it — but nothing calls it, on purpose. Such a control lets one phone destroy another phone's access: precisely the destruction Stage 0 exists to prevent, merely made explicit. Attaching a destructive escape hatch to a temporary holding measure invites someone to use it and lose access they did not expect to lose, and the measure is meant to be short-lived anyway. The RPC stays as unexposed plumbing; if it is still uncalled when Stages 1+2 land, it should be dropped rather than inherited.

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

## 6. The founder calls, now decided

Both were genuinely Carl's. Both are answered.

### 6.1 Who may authorise a new device — **the account's own already-pinned device, first**

PROTOCOL.md §6.2 permits either "an already-pinned device **or** a current admin", so this was never either/or in the long run; the question was which to build first.

**Decision: build the own-device route first.** It covers the overwhelmingly common case — a user replacing or adding their own phone — with no third party, no waiting on someone else's availability, and no administrative load. It is also the flow users already understand from Apple's own device-trust prompts.

The admin route is **not rejected**, it is sequenced second. It is what makes §6.2's lost-only-phone case recoverable, and it is what a school will eventually want as policy. A later decision, not owed now: whether a school Click may *require* the admin route even when the member has another eligible device. Not needed for v1.

### 6.2 The single-device member who loses their phone — **floor accepted for v1**

**The draft of this ADR overstated this gap, and the correction matters more than the decision.** It described a member with no second device and no reachable admin as having no recourse, framed as a broad hard floor. Reading it against what is actually built and what §6.1 sequences, the covered set is much larger:

| Situation | Covered? | By what |
| --- | --- | --- |
| Admin of the Click, phone lost | **Yes** | ADR-0019 Option B vault escrow — already built |
| Member, phone lost, admin reachable | **Yes** | the admin route (§6.1, sequenced second) |
| Member, phone lost, admin gone or unreachable | **No** | genuinely uncovered |

So the real floor is one narrow case: a **non-admin whose admin has vanished**. Every candidate fix for it means escrowing more key material, which widens exactly the iCloud-compromise blast radius ADR-0019 §2 was written to contain — and ADR-0019 already rejected escrowing the identity key (its Option A) for that reason.

**Decision: accept that floor for v1, and say so plainly in user-facing copy rather than leaving people to discover it.** Revisit only if it shows up in real support load.

## 7. Honest limits

- **Forward-looking only.** Devices already orphaned by a clobber do not self-heal. Group keys already lost with a device key remain lost, exactly as ADR-0019 §4 recorded.
- **Stage 0 picks a winner arbitrarily, and there is no way to change it.** Whichever device holds the slot when Stage 0 lands keeps it. With the takeover control deliberately unshipped (§3), the losing device cannot claim the account back — it is told what is wrong and must wait for Stages 1+2. On an account that has already ping-ponged, which device wins is a coin toss decided by which launched last. This is accepted: an unusable second device is strictly better than two devices destroying each other, and Stage 0 is meant to be short-lived.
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

## 10. Amendment (2026-07-28) — Stage 0 also caught the sequential case

*Founder decision, Carl, 2026-07-28. Written after the sequential failure was reproduced and root-caused on the A-B rig (workline AU). This section does not reopen §3 — the on-demand takeover control stays rejected — and does not touch Stages 1-4.*

### 10.1 What was found

The A-B rig showed a member whose Click names all rendered as neutral placeholders. The device wrote its own diagnostic for it, repeatedly:

```
reason=fetchHeldGroupKeys.unwrapFailed  heldVersion=1  heldKeyFp=nil  contentProbe=noheldkey
```

The server held a `group_key_wrap` for that account at the current version; the phone could not open it. Not a rendering fault, not a missing seal, and not a rig artefact in the part that matters: **the wrap was sealed to a public key whose private half no longer exists anywhere.**

The chain, established from the schema and the client rather than inferred:

1. The identity key is Enclave-bound and stored `kSecAttrSynchronizable = false` (`IdentityKeyStore`). Deleting the app destroys it. A reinstall mints a **new** key. That is by design ([ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md), PROTOCOL.md §3.1) and is not in question.
2. `publish_identity_key` (canonical file; true-latest from migration `0085_identity_key_no_silent_clobber.sql`) **raises** when the stored key differs from the caller's. That is Stage 0 of §3, and for a concurrent second device it is exactly right.
3. So the reinstalled device cannot register. The server keeps serving the dead public key.
4. Every subsequent `distributeCurrentGroupKey` seals to that dead key — correctly, fail-loud, against the only key it is given. The member can never open the result.

### 10.2 The regression this ADR did not anticipate

§9 of this ADR states that ADR-0019's "Options B and D stay in force". For a wiped device they do not.

ADR-0019 chose Option B: escrow the group keys you hold, then on identity-key loss **recover them from the vault and re-wrap them to your fresh identity key**. That remedy has a precondition nobody wrote down — the fresh identity key has to become the account's registered key. Stage 0 forbids precisely that, and its interim rule goes further: a device that finds a different registered key "must not touch shared key state — no re-wrap, no recovery pass" (§3).

So the later ADR silently disabled the earlier ADR's chosen recovery for the case the earlier ADR was written about. Both were individually correct. The interaction was not considered.

This is not a narrow rig condition. ADR-0019 §1.4 already said the scope plainly — any user who deletes and reinstalls, signs out and back in, or moves to a new device. What has changed since is that the failure is now **permanent for receiving**: reading still heals through the iCloud-escrowed vault key, but the account goes on advertising a dead public key, so every *future* wrap is dead on arrival. A new Click joined after the reinstall, an admin's re-send, and — worst — the rotation that fires on any leave or removal (§6.4) all seal to nothing. After the next membership change, that member is out of that Click for good, and the vault cannot help because they cannot unwrap the new version to escrow it either.

### 10.3 Why the server cannot simply tell the two apart

A reinstalled phone and a genuine second phone present the server with the identical fact: an authenticated account offering a public key that is not the registered one. There is no signal in that request which distinguishes "my only phone, wiped" from "my second phone, and my first one is in my pocket".

Only two things know the difference. The human, who §3 deliberately declined to ask. And **time** — whether the registered key has been used at all lately.

### 10.4 The decision — dormancy-gated reclaim

**A device may reclaim an account's identity-key slot when, and only when, the registered key has shown no sign of life for a dormancy window.** Default 30 days, server-side and tunable without a client release.

Mechanically:

- **Liveness is stamped, not inferred.** A new `assert_identity_key(p_pubkey)` stamps `account.identity_key_last_seen_at` only when the supplied key **byte-equals** the stored one. A device holding a different key cannot stamp it. The client calls this on launch and on foreground, not merely when it does crypto, so an in-use device is never mistaken for a dormant one.
- **`publish_identity_key` is unchanged.** Refusal stays the default and stays loud. Nothing about the concurrent case moves.
- **`reclaim_identity_key(p_pubkey)` succeeds only past the window.** Inside it, the caller is refused exactly as today. The column is backfilled to `now()` at migration time for every account already holding a key, so dormancy is always measured from real observation and never from a null.
- **Reclaim restores receiving, not the past.** Old wraps stay dead — they were dead already. What changes is that the account advertises a live key again, so ADR-0019 Option B's recovery pass can re-wrap what the vault can reach, and an admin's re-send finally lands for the rest.

### 10.5 Why this is not the control §3 rejected

§3 rejected a takeover because it "lets one phone destroy another phone's access" on demand. The objection is sound and is not being reversed. The difference is the precondition:

| | Rejected takeover (§3) | Dormancy-gated reclaim (§10.4) |
| --- | --- | --- |
| When available | Immediately, on any signed-in device | Only after the incumbent has been silent for the whole window |
| Effect on a live device | Destroys its access at once | Cannot reach it — any single launch resets the clock |
| What it asks the user | To adjudicate a question they may answer wrongly | Nothing; the condition is observed, not asserted |

An attacker holding the passkey still cannot displace a phone that is in use. They must wait out the window while the owner never once opens the app. That is a materially different risk from a button that works this afternoon.

### 10.6 Honest limits

- **A genuinely dormant device can be displaced.** A spare iPad opened twice a year is, by this rule, indistinguishable from a phone at the bottom of a lake. The window is the whole of the mitigation. Stamping on every launch — rather than only on crypto work — is what keeps the window honest.
- **Reclaim does not resurrect anything.** Wraps sealed to the lost key stay unopenable, exactly as ADR-0019 §4 and §7 above already record. Sole-member Clicks with no vault escrow remain lost.
- **The §6.2 floor is untouched.** A non-admin whose admin has vanished is no better off; that case is still accepted for v1.
- **It is still an interim.** This exists because Stages 1+2 are not built. When the device ledger lands, `reclaim_identity_key`, `assert_identity_key` and the `identity_key_last_seen_at` column retire with the single-slot column itself — the same retirement §3 prescribes for `claim_identity_key`, which stays uncalled and should still be dropped rather than inherited.

### 10.7 What is owed

- Migration: `account.identity_key_last_seen_at timestamptz`, backfilled to `now()` where `identity_public_key is not null`.
- Canonical function files for `assert_identity_key` and `reclaim_identity_key`, per [ADR-0050](0050-canonical-function-files-one-file-per-function.md). `publish_identity_key` is not edited.
- Client: stamp on launch and foreground; on a publish refusal, consult dormancy and either reclaim or report honestly.
- Copy: the secondary-device banner currently says to use the other device. It must distinguish "your other device is active" from "nothing has used this account's key in a month — set this device up", and it must not offer the second where the first is true.
- PROTOCOL.md: no normative change. This is an interim deviation from §6.2 and is recorded as one here, per §8's instruction that interim divergence be written down rather than quietly tolerated.
- A test that asserts reclaim is refused inside the window and permitted outside it, and that a stamp from the registered key resets it.
