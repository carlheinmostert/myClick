# ADR 0030 — Notification crypto bridge: cache the per-Click group key at rest, wrapped under a device-local notification keypair

*Status: Proposed (2026-06-30). Records the crypto-posture change that makes Live Notifications Flavor A ([ADR-0029](0029-live-photo-notifications-stream.md)) actually deliverable. A Notification Service Extension (NSE) is a separate process whose keychain access group is **fixed at the extension's creation**; the Secure-Enclave **identity key** (PROTOCOL.md §3) was minted in the app's own access group and **cannot be relocated into a shared one for existing users**, so the NSE cannot recover a Click group key the in-app way (unwrapping the server escrow under the identity key). To let the NSE assemble an obscured thumbnail on a **cold push**, the recipient device now **caches each of its Click group keys AT REST** — each **wrapped under a fresh, device-local notification keypair** that lives in a **shared keychain access group** (so both the app and the NSE can reach it) — inside a **file-protected (`NSFileProtectionComplete`, backup-excluded) App Group container**. The app, which alone holds the identity key, is the only writer; the NSE only reads the cache and unwraps with the notification private key, decrypts the blob, and zeroes cleartext after building the thumbnail. This is a deliberate **posture delta** versus the "nothing new persisted / no new key material" line the first draft of [PROTOCOL.md §12](../../myclick-protocol/PROTOCOL.md) asserted, and it is documented honestly there in the same change. The rejected purist alternative — re-minting the identity key under a shared access group going forward — is rejected because it strands every **existing** user with no thumbnail until re-enrolment. The change is **on-device only**: the server still holds no key and nothing it can decrypt; the wrapping keypair never leaves the device; the poke carries a signed ciphertext URL + the per-blob wrapped key, both useless without the cached group key; and entitlement is enforced **at send time** by the recipient set. Fail-safe: when the cache is absent or the device is locked, the NSE delivers a generic notification. Extends the **privacy-is-the-product** and **develop-is-the-leak-boundary** principles (the cached key is a local, file-protected, device-bound artifact, not a server concession). Builds on [ADR-0029](0029-live-photo-notifications-stream.md) and [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md), and mirrors the identity-free discipline of [ADR-0014](0014-unified-photo-provenance.md). The crypto and data-flow detail is written now in [PROTOCOL.md §12](../../myclick-protocol/PROTOCOL.md); the NSE, the `NotificationCryptoKit` package, and the App Group container land on `feat/live-notifications-push-a`; the "what we store" line (now including the wrapped group-key cache + push tokens) is owed at build time.*

> **Non-goal (2026-07-03 approval-required lane).** ADR-0029 now also covers content-light approval-required workflow pushes for pending photographer/capturer and Click member requests. Those pushes are tap-to-open routing signals only: no media, no on-device thumbnail assembly, no notification Approve/Reject actions. They do **not** use this wrapped group-key cache; this ADR remains scoped to rich Stream photo notification assembly.

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 A fresh device-local notification keypair in a shared access group](#21-a-fresh-device-local-notification-keypair-in-a-shared-access-group)
   - [2.2 The wrapped group-key cache, file-protected and on-device](#22-the-wrapped-group-key-cache-file-protected-and-on-device)
   - [2.3 The extension unwraps, decrypts, and zeroes](#23-the-extension-unwraps-decrypts-and-zeroes)
   - [2.4 Entitlement at send time; the poke carries no usable secret](#24-entitlement-at-send-time-the-poke-carries-no-usable-secret)
   - [2.5 The fail-safe](#25-the-fail-safe)
3. [Why this is necessary](#3-why-this-is-necessary)
4. [The rejected purist alternative](#4-the-rejected-purist-alternative)
5. [The posture delta, stated honestly](#5-the-posture-delta-stated-honestly)
6. [Consequences](#6-consequences)
7. [Affected artifacts](#7-affected-artifacts)
8. [Relates to](#8-relates-to)

## 1. Context

[ADR-0029](0029-live-photo-notifications-stream.md) locked the design for live photo notifications on the Stream: a content-free poke wakes a **Notification Service Extension** (NSE) on the recipient's device, which fetches the encrypted blob, decrypts it under the per-Click group key, downscales to a thumbnail, resolves the Click name locally, and assembles a rich lock-screen notification — Apple and the server staying blind relays. Flavor A is the lock-screen push that shows the already-obscured photo as a thumbnail.

That design has a hard implementation constraint that ADR-0029 did not yet resolve, and that this ADR exists to resolve. **The NSE is a separate process.** It does not share the app's full keychain. Critically, the way the in-app Stream recovers a group key is by unwrapping the server's group-key escrow **under the account's Secure-Enclave identity key** (PROTOCOL.md §3, §6). A Secure-Enclave key's **keychain access group is fixed at the moment the key is created** — it cannot be moved into a different (shared) access group afterward. Every existing user's identity key was created in the app's own access group, before any extension existed. So the NSE **cannot reach the identity key**, and therefore **cannot recover a group key the normal way**. On a cold push — phone in pocket, app not running — the NSE has the poke and nothing to decrypt with. Without a bridge, Flavor A cannot show a thumbnail at all.

This ADR records the bridge: a small, device-local crypto path that gives the NSE a way to recover the group key **without ever touching the identity key**, and the honest at-rest posture change that comes with it.

## 2. Decision

### 2.1 A fresh device-local notification keypair in a shared access group

The app mints, **fresh**, a **notification keypair** — a P-256 ECIES keypair, reusing the existing wrap primitive (PROTOCOL.md §6.3 / §3.3), not new crypto. It is created fresh **precisely because** it must live in a **shared keychain access group** that both the app and the NSE can read, and an existing Secure-Enclave identity key cannot be relocated into one. The notification keypair is **not** the identity key and never substitutes for it: its sole job is to wrap and unwrap the local group-key cache (§2.2). It may be Enclave-bound. **Its private half never leaves the device.**

### 2.2 The wrapped group-key cache, file-protected and on-device

For each of the recipient's Clicks, the app maintains a cache entry in a **file-protected App Group container** (`group.camera.myclick.ios`). Each entry holds:

- the opaque `click_id`,
- the current **group-key version id**,
- the **group key wrapped under the notification keypair's public key**, and
- the **Click name ciphertext** (already group-key-sealed, so safe to store).

The container is protected with **`NSFileProtectionComplete`** (readable only while the device is unlocked) and is **excluded from backup**. The **app is the only writer** — it alone holds the identity key. A refresher runs **on launch, on group-key rotation** (PROTOCOL.md §6.4), and **on Click-membership change**: for each Click it recovers the held group key by the ordinary identity-key path, re-wraps it under the notification public key, and writes the entry. The identity key and the in-app key stores **never enter the extension**; only the wrapped cache and the notification keypair do.

This cache **is** the new at-rest artifact. It is the honest delta from ADR-0029's "nothing new persisted" assembly step.

### 2.3 The extension unwraps, decrypts, and zeroes

On a poke for a given `click_id` + group-key version, the NSE:

1. **Reads the cache entry.** If absent or unreadable (device locked, refresher hasn't populated this Click, or version mismatch) → fail-safe (§2.5).
2. **Unwraps the group key** with the **notification private key** (ECIES unwrap) — recovering the per-Click group key **without touching the identity key**.
3. **Fetches the ciphertext blob** through the existing gated path (PROTOCOL.md §11.4) and **decrypts it** under that group key (unwrap the per-blob content key, open the blob), exactly as the in-app Stream does.
4. **Downscales** the already-obscured photo to a thumbnail and **resolves the Click name locally** by best-effort decrypt of the cached name ciphertext (generic fallback on any failure).
5. **Assembles** the rich notification for the OS.

The unwrapped group key, the decrypted photo, and the thumbnail exist **only for the moment of assembly and are zeroed** afterward (the same zeroing discipline as recognition, PROTOCOL.md §4.6). The photo itself still lands through the ordinary Stream / smart-pocket path, not through the extension.

### 2.4 Entitlement at send time; the poke carries no usable secret

The push payload carries a **signed ciphertext-blob URL** and the **per-blob wrapped content key** — **both useless without the cached group key**, which exists only on devices that legitimately hold it. Entitlement is therefore enforced **at send time, by the recipient set**: the relay only addresses the poke (and only mints the signed URL) to members the delivery gate (PROTOCOL.md §11.4) already authorises. This is a deliberate note of contrast with the in-app blob-URL path, which **gates at fetch time**. A non-entitled device is never sent the URL or the wrapped key, and even if it obtained them it could not decrypt without the group key it does not hold.

### 2.5 The fail-safe

When the cache is **absent or unreadable** — device locked (so the `NSFileProtectionComplete` container cannot be opened), refresher not yet run for this Click, or the entry is stale against the poke's version — the NSE **fails closed to a generic notification** ("N new photos") and stops. It never blocks, never crashes, never shows a thumbnail it could not legitimately assemble, and never shows another Click's content. The rich, face-bearing version appears **only** when the device genuinely held the wrapped group key and unwrapped it locally. This is the same fail-closed, reveal-less-on-doubt discipline as the rest of the pipeline.

## 3. Why this is necessary

The bridge is not a convenience; it is the **only** way Flavor A works for existing users. The chain of facts is:

- The NSE is a **separate process** and does not share the app's full keychain.
- The in-app way to recover a group key is to unwrap the server escrow **under the Secure-Enclave identity key**.
- A Secure-Enclave key's **access group is immutable** — fixed at creation.
- Every **existing** user's identity key was created **before** any extension, in the app's own access group, and can never be moved into a shared group.
- Therefore the NSE **cannot reach the identity key** and **cannot recover a group key the in-app way** on a cold push.

Given that, the recipient device must have **some** path to the group key that does **not** route through the identity key. The chosen path is: pre-wrap each group key under a **separate, fresh, shareable** notification keypair and cache it where the extension can read it. That is exactly what §2 specifies.

## 4. The rejected purist alternative

The purist alternative is **to mint the identity key itself under a shared keychain access group going forward**, so the NSE could reach it directly and recover group keys the in-app way — with no new cached artifact and no new keypair. It was **rejected**:

- It does nothing for **existing users**. Their identity key already exists in the app's own access group and, by the immutability rule, **cannot be relocated**. They would get **no thumbnail at all** until they **re-enrolled** (re-minting the identity key under the shared group) — an unacceptable, invisible regression that punishes the users we already have.
- Sharing the **identity** key with an extension also widens the blast radius of the single most load-bearing key in the system (PROTOCOL.md §3) for the sake of a notification thumbnail. The notification keypair is deliberately **scoped to one job** (wrap/unwrap the local cache) and carries none of the identity key's other authority.

A fresh, purpose-scoped notification keypair plus a file-protected on-device cache gives every existing user a working thumbnail immediately, without touching the identity key, at the honest cost of one new at-rest artifact.

## 5. The posture delta, stated honestly

ADR-0029 and the first draft of PROTOCOL.md §12 asserted that the notification assembly step **persists nothing new** and adds **no new key material**. That is no longer literally true, and the docs are corrected rather than left to imply a stronger guarantee than holds:

- **New at-rest artifact (on-device):** the wrapped group-key cache — each Click's group key wrapped under the device-local notification public key, plus the group-key-sealed Click name ciphertext, in a file-protected, backup-excluded App Group container.
- **New key material (on-device):** the device-local notification keypair, in a shared keychain access group, whose private half never leaves the device.
- **What does NOT change:** the **server** still holds **no key and nothing it can decrypt**; the wrapping keypair never leaves the device; the cache is file-protected (`NSFileProtectionComplete`) and backup-excluded; cleartext is zeroed after assembly; and the poke carries only routing handles and a per-blob wrapped key that are useless without the cached group key.

So the privacy spine — "the company holding the servers cannot decrypt anything sensitive" — is **intact**. What changed is a **local, device-bound, file-protected** cache of a key the device was already entitled to hold, written so a cold push can show an already-obscured thumbnail. PROTOCOL.md §12 now states this plainly (new at-rest artifact, server unchanged), and §12.6 records the fail-safe.

## 6. Consequences

- **Flavor A works for existing users on a cold push.** The NSE can assemble an obscured thumbnail without ever reaching the Secure-Enclave identity key.
- **The identity key's blast radius does not grow.** A purpose-scoped notification keypair does the one job; the identity key stays in the app's own access group, untouched.
- **One new on-device at-rest artifact exists, and is documented as such.** The wrapped group-key cache is file-protected, backup-excluded, device-local, and useless off-device. The honesty cost is acknowledged; the server concedes nothing.
- **Entitlement moves to send time for this path.** The relay only pokes (and only signs URLs for) authorised recipients, in contrast with the in-app gate-at-fetch path. Both end states are equivalent (a non-entitled device cannot decrypt), but the gate sits at a different point and is noted for review.
- **A new shared local SwiftPM package and an App Group + shared keychain group enter the build.** `NotificationCryptoKit` (extension-safe: ECIES unwrap, blob open, cache reader, notification-key accessor) is linked by both the app and the NSE and must **not** pull in the identity/vault stores or the Supabase client.
- **The "what we store" line grows.** It now must mention the wrapped group-key cache (on-device, encrypted, no server copy) and the push tokens (non-sensitive routing). Owed at build time, by this feature, per the triggering-feature-ships-its-own-brand-and-protocol-updates rule — **not** edited on the live page now for an unbuilt feature.

## 7. Affected artifacts

- **[PROTOCOL.md §12](../../myclick-protocol/PROTOCOL.md) — updated now.** The §12 intro, §12.2 (on-device assembly), §12.4 (no new key material **on the server**), and §12.5 (the privacy invariant) are revised to state the honest at-rest posture; a new **§12.6** records the fail-safe. Section 13 (Open questions) is unchanged.
- **The NSE + `NotificationCryptoKit` + the App Group container — `feat/live-notifications-push-a`.** The `NotificationService` extension target, the extension-safe `NotificationCryptoKit` package (ECIES unwrap, blob open, cache reader/writer, notification-key accessor), the device-local notification keypair in the shared keychain access group, the file-protected App Group container, and the cache refresher (on launch / rotation / membership change) in the app. Lands under the feature-branch → staging flow; **not** part of this ADR's scope to write.
- **[ADR-0029](0029-live-photo-notifications-stream.md) and [docs/myclick-live-notifications.md](../myclick-live-notifications.md) — amended now.** A short, dated amendment note in each points to this ADR and the at-rest posture, and extends the owed "what we store" line to include the wrapped group-key cache + push tokens.
- **The "what we store" page + user-facing copy — owed at build time.** One short line for the wrapped group-key cache (on-device, encrypted, no server copy) alongside the push-token line ADR-0029 already owed. Owed with the build, implemented by this feature; **not** changed on the live page or copy guide now.

## 8. Relates to

- **[ADR-0029](0029-live-photo-notifications-stream.md)** — the live-notifications design this ADR makes deliverable. ADR-0029 fixed the poke, the on-device assembly, and the cadence-derived live windows; it asserted "nothing new persisted" for the assembly step. This ADR records the one place that no longer holds — the wrapped group-key cache the NSE needs — and corrects the protocol text honestly.
- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the blind relay, the per-Click group key, and the delivery gate this ADR reuses unchanged. The cached group key is the **same** §6 group key; the bridge only changes **how the extension reaches it**, not the key itself.
- **[ADR-0014](0014-unified-photo-provenance.md)** — the identity-free discipline the poke mirrors: opaque blob and Click ids only, resolved to a name only on a device holding the group key.
- **[ADR-0019](0019-identity-key-durability-reinstall-signout.md)** — the Secure-Enclave identity-key durability work this ADR sits next to. The immutability of an Enclave key's access group (the reason a fresh notification keypair is required) is the same property that shapes identity-key recovery.
- **CLAUDE.md** — the **privacy-is-the-product** principle ("the company holding the servers cannot decrypt anything sensitive" — preserved: the cache is on-device and the server concedes nothing) and the **develop-is-the-leak-boundary** principle (the thumbnail is the already-obscured photo, assembled on-device). Also the **protocol-spec-first** rule (PROTOCOL.md §12 corrected before the build lands), the **no-third-party-SDK** rule (Apple-native NSE + APNs only), and the **triggering-feature-ships-its-own-brand-and-protocol-updates** rule (the "what we store" line lands with the build, owned by this feature).
