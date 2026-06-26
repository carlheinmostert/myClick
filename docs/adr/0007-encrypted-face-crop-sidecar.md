# ADR 0007 — Encrypted face-crop sidecar: each owned enrolment capture stores its aligned matcher crop

*Status: Accepted (2026-06-11). **Amended 2026-06-26 ([#473](https://github.com/carlheinmostert/myClick/issues/473)) — crops re-keyed onto the person's vault-recoverable content key and server-stored E2EE for reinstall / new-device durability; the local store becomes a cache. See [section 5](#5-amendment-2026-06-26-473--server-stored-recoverable-crops).** Revises the "embeddings are the only persisted biometric artefact" principle in CLAUDE.md, the enrolment spec (§16–§17), and PROTOCOL.md. Normative mechanism: myclick-protocol repo, `PROTOCOL.md` §4.8 (Enrolment capture sidecars).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)
5. [Amendment 2026-06-26 (#473) — server-stored, recoverable crops](#5-amendment-2026-06-26-473--server-stored-recoverable-crops)

## 1. Context

Four pressures converged on the same gap: the roster is blind.

- **Embeddings are unauditable.** A `QualityCapture` is a 2048-byte vector plus labels. The owner of an enrolment — the person the consent model says is in charge of it — cannot look at the roster and see what the app actually learned. A junk capture, a wrong-face capture, and a perfect capture are indistinguishable on screen.
- **Bystander findings.** The batch-2 correction-integrity work (proximity guard) showed that a review-screen correction can plausibly learn a different face than the one the user tapped. The guard prevents the worst of it going forward, but without a visible crop the owner has no way to *audit* past captures — a mislearned face would sit in the set silently, indistinguishable from a good one.
- **Staleness is invisible.** Children's faces change; templates go stale (PROTOCOL.md §4.5). With no image and no timestamp, a two-year-old capture looks exactly like yesterday's, so a parent cannot see that a set needs a re-sweep.
- **Model-upgrade lock-in.** Embeddings are model-specific. Upgrading MobileFaceNet (or replacing it) would invalidate every stored vector, and the only recovery would be re-sweeping every person in every family — a migration cliff that effectively locks the product to its launch model.

A stored image solves all four — but "we store face images" is exactly the claim this product was built to never make casually, so the decision is taken deliberately, with the narrowest possible image and the strictest possible posture, and the principle revision is stated out loud rather than buried.

## 2. Decision

Each owned enrolment capture stores **one encrypted image sidecar: the tight aligned matcher crop** — the exact image its embedding was computed from. Carl's calls, 2026-06-11: the principle revision is **confirmed**; the sidecar is **default-on**; the image is the **aligned matcher crop** (never the full frame, never a wider context crop); and **local re-embedding on a model upgrade is a named, permitted use**.

The posture, normatively specified in PROTOCOL.md §4.8:

- **Encryption:** AES-GCM under a per-file content key, wrapped by a Secure-Enclave-protected key; `NSFileProtectionComplete`; excluded from all backups.
- **Locality:** never exported, synced, or transmitted — the sidecar never leaves the device, on any path. The embedding remains the only biometric that is stored off-device or used for matching.
- **The only two decrypt uses:** (a) on-screen display to the capture's owner in the roster/enrolment UI; (b) local re-embedding when the embedding model is upgraded.
- **Lifecycle:** crypto-shredded (key destruction + file removal) the moment its capture is pruned, evicted, retaken, or its person deleted — 1:1 with the capture, no orphans, with launch-time reconciliation of any orphaned sidecars (the same journal pattern as the capture scratch posture, ADR-0005/ADR-0006).
- **Consent boundary:** identical to embeddings — sidecars exist only for owned biometrics (yourself, dependents you enrolled). Bystanders and strangers never get a capture, so they never get a sidecar; PROTOCOL.md §7.2 is untouched.
- **Alongside:** captures gain a `capturedAt` timestamp — metadata, not biometric — so staleness is visible per capture.

## 3. Alternatives considered

- **Status quo: blind roster, embeddings only.** Rejected: unauditable (the owner cannot verify what was learned, including a mislearned bystander face), stale-blind, and model-locked. The "embeddings only" purity reads well but denies the owner the very transparency the consent model promises them.
- **A wider context crop** (face plus surroundings, easier to recognise at a glance). Rejected for bystander surface: a context crop can contain other people — exactly the image class this product exists to never persist. The aligned matcher crop structurally cannot contain more than the face the embedding already represents.
- **Opt-in sidecars.** Rejected: the gallery IS the transparency story. An opt-in transparency feature is off precisely for the parents who never open settings — the ones who most need to be able to see what the app learned. Default-on, with the at-rest posture doing the protecting.

## 4. Consequences

- **DPIA scope changes.** The data inventory moves from "embeddings only" to "embeddings + device-local encrypted face crops." The DPIA engagement (founding brief §17 legal track) must cover the sidecar explicitly: storage, encryption, lifecycle, and the two named uses.
- **Brand copy and public claims.** The "what we store" page, the founding brief's claims, and any copy stating "we never store face images" must be revised to the precise new claim: the only stored image is the owner's on-device encrypted matcher crop, which never leaves the phone. Per the triggering-feature rule, these land with the feature that ships sidecars.
- **App Store presentation.** The privacy nutrition label and review notes must describe stored face crops accurately; "data not collected" claims remain true (nothing leaves the device) but the on-device description changes.
- **Protocol and spec updated first.** PROTOCOL.md §4.8 (plus every embeddings-only claim) amended in myclick-protocol PR #4, merged 2026-06-11; the enrolment spec §16/§17 and CLAUDE.md are revised in the same docs wave as this ADR — spec-first, code second.
- **Implementation obligations:** a sidecar store with per-file keys and crypto-shred, launch-time orphan reconciliation, shred hooks on prune/evict/retake/person-delete, and a re-embedding path keyed to model version. Model upgrades stop being a re-enrolment cliff.
- The residual, stated honestly: an encrypted face image now exists at rest on the owner's device. While the device is unlocked and the owner views the gallery, that crop is decrypted in-process — the same in-memory exposure enrolment and recognition already require, inside the existing compromised-device concession (PROTOCOL.md §1.2).

## 5. Amendment 2026-06-26 (#473) — server-stored, recoverable crops

The original decision above sealed each crop under a **device-bound** key (a Secure-Enclave-protected per-file key, never escrowed) and kept it **device-only**. That made the crop unrecoverable across a full uninstall-reinstall or a move to a new device: the owner's embeddings and names already survive (they are E2EE under the vault-recoverable content key and mirrored to our server), but the crops — the owner's auditable view of what the roster learned — were lost, leaving a re-installed roster blind again. [Issue #473](https://github.com/carlheinmostert/myClick/issues/473) closes that gap.

**The change (one re-key, then a server mirror).**

- **Re-keyed onto the person's content key.** The crop is still AES-GCM-encrypted under its **own per-file key**; what changes is that per-file key is now **wrapped under the person's content key** — the same vault-recoverable content key that already locks the person's embeddings and name — instead of under the non-escrowed device store key. This single re-key is what makes the crop recoverable, because the content key is itself wrapped under the owner's **iCloud-Keychain-escrowed vault key** (PROTOCOL.md §3 / §9). It extends "one embedding, many locks" to "…and the crop."
- **Server-stored E2EE.** The crop **ciphertext** and its wrapped per-file key are mirrored to **our server** as opaque blobs the server cannot decrypt — it never holds the content key, exactly as it never holds it for embeddings and names. Storage backing: the `EnrolmentCropSidecar` entity and the `store_enrolment_crop_sidecar` / `fetch_my_enrolment_crop_sidecars` RPCs in [data-model §4.5 / §7.7](../data-model.md#45-enrolment-crop-sidecars--server-stored-e2ee-473). **There is no plaintext image column anywhere** — the server holds only ciphertext and a wrap.
- **The local store becomes a cache.** The on-device crop store (`CaptureSidecarStore`) and the on-device roster (`RosterStore`) are now **caches**, rebuilt from the server on a cold start (fresh install or new device) rather than authoritative stores that vanish with the app. Names for the viewfinder and the "your people" roster are **sourced from the server's display-name ciphertext**, replacing the local roster as the name source.
- **Shred lifecycle preserved across both copies.** The 1:1 crypto-shred is unchanged in intent, now spanning two copies: deleting a person destroys the content key, shredding embeddings, name, and crops together; pruning / evicting / retaking a single capture shreds that one sidecar locally **and** on the server (wrap nulled + object deleted). No orphans; launch-time reconciliation now reconciles the cache against the server.
- **iCloud / CloudKit dropped.** CloudKit was considered as the durability mechanism and rejected: our-server E2EE handles reinstall and new device equally with less complexity and a single storage posture.

**What does NOT change.** The consent boundary is identical — crops exist only for **owned** biometrics (yourself and dependents you enrolled), the owner's own consented family. Bystanders and strangers still never get a capture and so never get a sidecar; the **"no persistent biometric for unconsented faces"** rule (PROTOCOL.md §7.2) is untouched. The posture is server-blind E2EE — the same posture the [Streaming relay](../adr/0016-streaming-relay-distribution-and-light-table-publish.md) already established for obscured photos — so #473 adds no decryptable image to the server, only a recoverable one for the owner.

**Normative mechanism:** PROTOCOL.md §4.8 (amended for #473). **Storage + RPCs:** [data-model.md §4.5 / §7.7](../data-model.md#45-enrolment-crop-sidecars--server-stored-e2ee-473). **Issue:** [#473](https://github.com/carlheinmostert/myClick/issues/473).
