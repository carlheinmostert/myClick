# myClick — Guardian Photo Streaming: Technical Design

*DRAFT · 2026-06-07 · Author: design session (autonomous draft for Carl's review)*

> Status: DRAFT, for review. Post-v1.0. This is the engineering complement to the roadmap proposal in [docs/myClick_guardian_photo_streaming.md](myClick_guardian_photo_streaming.md) and the decision record in [docs/adr/0006-guardian-photo-streaming-relay-posture.md](adr/0006-guardian-photo-streaming-relay-posture.md). It is written to be folded, once approved, into two canonical documents that this repo does not own in isolation: **Part A** into the public `myclick-protocol/PROTOCOL.md` (a new section), and **Part B** into [docs/data-model.md](data-model.md). Nothing here is built until it lands in those canonical docs first (protocol-spec-first rule). Terminology (content key, vault key, group key, identity key, wrap) follows PROTOCOL.md §2 and data-model.md §4.

## Table of Contents

1. [Design goals and what is preserved](#1-design-goals-and-what-is-preserved)
2. [Part A — Protocol (proposed PROTOCOL.md section)](#2-part-a--protocol-proposed-protocolmd-section)
   - [A1. The shared copy is the only thing uploaded](#a1-the-shared-copy-is-the-only-thing-uploaded)
   - [A2. Per-photo content key and per-recipient wraps](#a2-per-photo-content-key-and-per-recipient-wraps)
   - [A3. Targeted delivery is a cryptographic property](#a3-targeted-delivery-is-a-cryptographic-property)
   - [A4. Upload flow](#a4-upload-flow)
   - [A5. Receive flow: manifest, entitlement, ciphertext](#a5-receive-flow-manifest-entitlement-ciphertext)
   - [A6. On-device holding: the pending gallery](#a6-on-device-holding-the-pending-gallery)
   - [A7. Retention, expiry, crypto-shred](#a7-retention-expiry-crypto-shred)
   - [A8. Revocation and the pending-window pull-back](#a8-revocation-and-the-pending-window-pull-back)
   - [A9. What the server learns](#a9-what-the-server-learns)
   - [A10. Conceded boundaries and future hardening](#a10-conceded-boundaries-and-future-hardening)
3. [Part B — Data model (proposed data-model.md additions)](#3-part-b--data-model-proposed-data-modelmd-additions)
   - [B1. OptIn gains distribution consent](#b1-optin-gains-distribution-consent)
   - [B2. New entities: StreamPhoto and StreamPhotoWrap](#b2-new-entities-streamphoto-and-streamphotowrap)
   - [B3. Commercial: the parent streaming subscription and trial](#b3-commercial-the-parent-streaming-subscription-and-trial)
   - [B4. RPC additions](#b4-rpc-additions)
   - [B5. Access-control predicates](#b5-access-control-predicates)
4. [Part C — Decisions made (resolving the open list)](#4-part-c--decisions-made-resolving-the-open-list)
5. [Open questions that remain](#5-open-questions-that-remain)

---

## 1. Design goals and what is preserved

The feature must add streaming without weakening any standing guarantee. The invariants it keeps:

- The unobscured original never persists and is never uploaded (ADR-0005). Only an obscured copy leaves the device.
- No persistent biometric is created for unconsented faces.
- The server holds ciphertext and opaque wraps only — never a key, never plaintext.

And one guarantee it adds:

- **Targeted delivery as a cryptographic property.** A relayed photo can be decrypted only by the guardians of the children visible in it. Membership in the Click is *not* sufficient to read a relayed photo — a deliberate strengthening over the roster-embedding boundary, and what keeps the blast radius small.

---

## 2. Part A — Protocol (proposed PROTOCOL.md section)

### A1. The shared copy is the only thing uploaded

When a photo is captured (Mode A) or imported (Mode B) under a Click for which streaming is active, the device produces, in addition to the photographer's own obscured copy, a **shared copy**. The shared copy applies the obscuring pass twice over:

- Strangers (faces not in the Click's recognition roster) are blurred — as in every obscured output today.
- **Sharing-off children** (recognised roster members whose families have not granted distribution consent for this Click) are blurred as well.

Only **sharing-on children** (roster members whose families granted distribution consent) remain clear in the shared copy. The shared copy is the only artifact uploaded. The photographer's own copy (where sharing-off children may remain clear, under recognition consent) stays on the photographer's device exactly as today and is never uploaded.

At most two renditions of any photo ever exist: the photographer's own copy, and the single shared copy. There is never a per-recipient rendition.

### A2. Per-photo content key and per-recipient wraps

The relay reuses the content-key indirection from PROTOCOL.md §3 / data-model.md §4.1:

1. The device generates a fresh random **per-photo content key** and encrypts the shared copy under it (AES-GCM). This produces the **photo ciphertext**, stored once.
2. The device computes the **recipient set**: the guardians of the sharing-on children visible in the photo (see A3).
3. For each recipient, the device wraps the per-photo content key under that recipient's **identity public key** (the Secure Enclave key from PROTOCOL.md §3.1). This produces one **per-recipient wrap**.

The photo ciphertext is stored once; only the small content key is wrapped, once per recipient. This mirrors the embedding wrap chain, where one ciphertext carries many cheap wraps.

Note the difference from roster embeddings: embeddings are wrapped under the *Click group key* (any member can unwrap). Relayed photos are wrapped under *individual recipient identity keys* (only the named guardians can unwrap). That is the cryptographic basis of targeted delivery.

### A3. Targeted delivery is a cryptographic property

A relayed photo is delivered to, and decryptable by, exactly the guardians of the children who are visible (sharing-on) in it. The recipient set is computed on the uploader's device from data the server already holds and can return to a Click member:

- which roster persons are sharing-on for this Click (their distribution-consent state), and
- the guardian account ids and identity public keys for those persons.

Because a photo reaches a guardian precisely when one of that guardian's children is a visible subject, **the recipient set of a photo is the set of subject-guardians**. This identity is what later makes pending-window revocation possible without the server ever storing which child appears in which photo (A8).

This is a strengthening of the conceded authorised-member boundary (PROTOCOL.md §1.2). For roster embeddings, any Click member can decrypt; for relayed photos, only subject-guardians can. Click-wide broadcast is explicitly *not* the model — that was rejected for blast radius and because the product promise is a curated stream of *your* child, not every child.

### A4. Upload flow

On the photographer's device, after obscuring:

1. Produce the shared copy (A1).
2. Resolve the recipient set and their identity public keys (A3) via `fetch_stream_targets(click_id)`.
3. If the recipient set is empty (no sharing-on child is visible), nothing is uploaded.
4. Generate the per-photo content key; encrypt the shared copy; wrap the content key per recipient (A2).
5. Compute `expires_at` from the Click's configured TTL.
6. Call `upload_stream_photo(click_id, ciphertext, recipient_wraps[], expires_at)`.

The server stores one `StreamPhoto` and one `StreamPhotoWrap` per recipient (B2). Upload is gated on the uploader being a member with `canCapture` and a valid licence — the same gate as taking the photo at all.

### A5. Receive flow: manifest, entitlement, ciphertext

Receiving splits into a free part and a paid part, so the paywall never depends on the server reading a photo:

- **Manifest (free).** `fetch_stream_manifest()` returns, per Click, the count and timing of photos addressed to the caller (photos for which the caller holds a wrap). This drives the count surface and notifications. It carries no ciphertext.
- **Ciphertext (entitlement-gated).** `fetch_stream_photo(stream_photo_id)` returns the photo ciphertext and the caller's wrap **only if** the caller holds a wrap on it (is a subject-guardian) **and** has an active streaming entitlement (paid subscription, or the trial applies to this Click — B3). Otherwise it is refused with an explicit entitlement reason; the manifest count still shows.

On success, the device unwraps the content key with its Secure Enclave identity key, decrypts the photo, and places it in the pending gallery (A6). The server never holds a key and never decrypts; the entitlement check decides only whether the (already unreadable-to-us) ciphertext is served.

### A6. On-device holding: the pending gallery

Received photos are held in a **pending gallery** in the app container, not written to Apple Photos automatically. The holding reuses the ADR-0005 scratch mechanism:

- decrypted-on-view, but stored at rest as ciphertext under `NSFileProtectionComplete` with a per-file key, excluded from backup;
- tracked in a durable journal so a crash defers cleanup rather than orphaning a file.

A photo leaves the pending gallery in one of three ways: the guardian **saves** it (it is written to Apple Photos and `mark_stream_saved` is called), the guardian **declines** it (`delete_stream_photo_for_me` removes the local copy and the server-side wrap), or it **expires** (A7).

### A7. Retention, expiry, crypto-shred

Each `StreamPhoto` carries `expires_at`, derived from the originating Click's configured TTL (default one month, maximum three months). A server-side sweep deletes expired `StreamPhoto`s and their wraps and crypto-shreds the ciphertext — discards the stored bytes and the wraps; since the per-photo content key never existed unwrapped on the server, expiry renders the photo unrecoverable server-side. Expiry applies regardless of subscription status: we are a delivery service that forgets, not a vault.

### A8. Revocation and the pending-window pull-back

Two honest statements, both surfaced in copy:

- **Pending photos can be pulled back.** Because the recipient set of a photo *is* its set of subject-guardians (A3), withdrawal of consent by a guardian (a child opted out of the Click, or distribution turned off) lets the server identify the affected pending photos as exactly those for which the withdrawing guardian is a recipient, and delete their still-pending wraps for *all* recipients. A co-subject's unsaved copy of such a photo therefore disappears too. This is genuine retroactive removal, bounded to the unsaved window.
- **Saved photos cannot.** Once a recipient has saved a photo into Apple Photos, it is beyond reach — the long-standing forward-only limit. Copy: *"revocation applies to future photos, and to anything not yet saved."*

Granularity note: pull-back operates at guardian granularity. A guardian who guards two children in one Click and withdraws one will, in this first version, have unsaved photos of both pulled (a conservative over-removal). Per-child precision is a possible refinement.

Rotation interaction: a relayed photo's wraps are tied to recipients' identity keys, not to a group-key version, so group-key rotation on membership change does not orphan in-flight photos. A member who joins later does not receive wraps for photos uploaded before they were a subject-guardian, so they do not gain access to pre-join photos.

### A9. What the server learns

Stated plainly for the "what we store" page and the DPIA:

- The server learns, per relayed photo: the Click, the uploader account, the **recipient account set**, timestamps, expiry, and lifecycle state (pending / saved / declined / expired).
- The server does **not** learn which child appears in a photo. It learns the adult recipient set, which the conceded social graph (PROTOCOL.md §5.3) already exposes.
- The server never holds the per-photo content key, never a recipient's identity private key, and never plaintext.

### A10. Conceded boundaries and future hardening

- The recipient set is server-visible metadata. Hiding it would require sealed-sender-style techniques and is deferred alongside the rest of metadata-hiding (PROTOCOL.md §10).
- A compromised, unlocked recipient device can decrypt the photos addressed to it — the same compromised-device concession that already applies to enrolment and recognition (PROTOCOL.md §1.2).
- Targeted delivery is enforced cryptographically (per-recipient wraps) *and* at the access layer (the server only serves a wrap to its owner). The two are belt-and-braces.

---

## 3. Part B — Data model (proposed data-model.md additions)

### B1. OptIn gains distribution consent

Distribution is an attribute of the existing `OptIn` (the Person-to-Click roster join, data-model §3.3), not a new join: a child can only be distributed within a Click they are recognised in, so distribution presupposes an approved `OptIn`.

| Field added to `OptIn` | Meaning |
|---|---|
| `distribution` | `off` or `on`. Guardian-controlled. Whether photos of this child may be relayed to other subject-guardians in this Click. Default is set by Click `category` (see Part C). |

Distribution is a unilateral guardian choice (not a two-sided grant): the guardian of the child decides. It is gated by `is_guardian(person)`.

### B2. New entities: StreamPhoto and StreamPhotoWrap

| Entity | Holds | Key fields |
|---|---|---|
| `StreamPhoto` | One relayed obscured photo's ciphertext and lifecycle. | `id`; `clickId`; `uploaderAccountId`; `ciphertextRef` (storage blob); `createdAt`; `expiresAt` |
| `StreamPhotoWrap` | The per-photo content key wrapped for one recipient. | `streamPhotoId`; `recipientAccountId`; `wrappedContentKey` (wrapped under the recipient identity key); `state` (`pending` / `saved` / `declined`) |

A `StreamPhoto` has one `StreamPhotoWrap` per recipient. When all of a photo's wraps are gone (declined or expired), the `StreamPhoto` and its ciphertext are deleted. The server stores only ciphertext, wraps, and the listed metadata — consistent with data-model §4.3.

### B3. Commercial: the parent streaming subscription and trial

The streaming subscription is the receiving counterpart to the photographer `Licence` (data-model §6). It is **account-level**, not an assignable seat, so it adds a `Subscription` tier rather than a `Licence` kind.

| Construct | Shape |
|---|---|
| `Subscription.tier` gains `parent_stream` | A consumer auto-renewable subscription (Apple IAP). Extends to the household via Apple Family Sharing (data-model §6.3). Entitles the owning account to *receive* relayed photos. |
| Free trial | `Account.streamTrialClickId` (nullable). The first Click for which a non-subscriber is served a relayed photo is recorded here; that Click streams unlimited and free thereafter. Other Clicks require an active `parent_stream` subscription. |

The streaming entitlement for a fetch is: an active `parent_stream` subscription, **or** `streamTrialClickId` equals the photo's Click. Entitlement gates `fetch_stream_photo` only; it never gates the manifest.

This stays orthogonal to the photographer licence: capture rights and receive rights are independent, mirroring the model's habit of keeping member attributes orthogonal.

### B4. RPC additions

A new protocol-port family for the relay (opaque ciphertext and IDs, called by the adapter), plus small extensions to existing families. All RPCs remain idempotent and state-stamped, and write their own audit entry (data-model §7.1).

New **Family 9 — Photo relay `[P]`**:

| Function | Effect |
|---|---|
| `fetch_stream_targets(click_id)` `[P]` | Returns, for each opted-in + `distribution=on` person, the guardian account ids and identity public keys, so the uploader can wrap. Member-gated. |
| `upload_stream_photo(click_id, ciphertext, recipient_wraps[], expires_at)` `[P]` | Stores a `StreamPhoto` and its `StreamPhotoWrap`s. Gated on `is_member` + `canCapture` + valid licence. |
| `fetch_stream_manifest(click_id?)` | Returns counts and timing of pending photos addressed to the caller. No ciphertext. Free. |
| `fetch_stream_photo(stream_photo_id)` `[P]` | Returns ciphertext + caller's wrap if the caller is a recipient and is entitled (B3). Else refused with entitlement reason. |
| `mark_stream_saved(stream_photo_id)` | Caller marks their copy saved (wrap state -> `saved`). |
| `delete_stream_photo_for_me(stream_photo_id)` | Caller declines/removes their pending copy (wrap removed; blob dropped when no wraps remain). |

Extensions to existing families:

| Function | Family | Effect |
|---|---|---|
| `set_distribution(click_id, person_id, on)` | 4 (opt-in/roster) | Guardian sets distribution consent for a child in a Click. Turning `off` triggers the pending-window pull-back (A8). |
| `sync_subscription(...)` | 7 (billing) | Already provider-agnostic; now also reconciles the `parent_stream` tier. |

Server-side sweep (not a client RPC): purges expired `StreamPhoto`s and crypto-shreds (A7).

### B5. Access-control predicates

Two predicates are added to the vocabulary in data-model §8.2:

| Predicate | Gates |
|---|---|
| `is_stream_recipient(stream_photo)` | `fetch_stream_photo`, `mark_stream_saved`, `delete_stream_photo_for_me` (caller holds a wrap) |
| `has_stream_entitlement(click)` | `fetch_stream_photo` (active `parent_stream` subscription, or trial Click match) |

Existing predicates compose for the rest: `fetch_stream_targets` and `fetch_stream_manifest` are `is_member`-gated; `upload_stream_photo` is `is_member` + capture-licensed; `set_distribution` is `is_guardian(person)`.

Property to preserve (extends data-model §8.3): **ciphertext delivery is recipient-gated and entitlement-gated; legibility is crypto-gated.** A relayed photo is served only to a subject-guardian who is entitled, and is decryptable only by that guardian's Secure Enclave. The paywall is a delivery decision; it is structurally incapable of being a decryption decision.

---

## 4. Part C — Decisions made (resolving the open list)

These resolve the open items in the roadmap proposal §14. They are my calls, made while Carl was travelling, and are reversible on review.

| Decision | Resolution | Rationale |
|---|---|---|
| **Delivery model** | **Targeted**, not Click-wide broadcast. A relayed photo reaches only the guardians of the children visible in it. | Matches the actual promise ("a curated stream of *your* child"), collapses the blast-radius problem, and lets the paywall and pull-back attach to a clean recipient set. This is the single most consequential refinement; everything in Part A leans on it. |
| **Free-trial shape** | The first Click a parent engages streams in full, free; further Clicks need the subscription. (Roadmap §14 option (ii).) | Converts at peak demonstrated value, right after they have seen a real event arrive. No countdown begins before any event happens. |
| **Distribution defaults by Click category** | `family`: on. `peer` (class-mom): off, one-tap enable. `school`: off, explicit per-child enable behind an audience-size note. | Affirmative consent for anything beyond the family, scaled to how many strangers the Click contains. Targeted delivery already limits spread; default-off adds intent. |
| **Retention TTL** | Default one month, maximum three months, per-Click configurable. | Carl's call, confirmed. Short retention is the data-minimisation win. |
| **Pricing** | *Hypothesis, not locked:* a single low consumer tier around R49/month (roughly the price of a coffee), annual at ~10 months. Final number is Cat's, pending market read. | Impulse-tier, positioned against the WhatsApp scroll, not against iCloud storage. Engineering does not block on the number; the model carries one `parent_stream` tier regardless. |
| **No low-res, no credits, no metering** | Confirmed. Free tier sees a count and notifications; paid tier receives full-res, unlimited within the window. | A degraded photo of your own child as a sales lever is exactly what the brand must not do. |
| **In-product feature name** | Working name only: *"your child's photo stream"* / the surface is the *gallery*. | Brand sprint owns the real name; the design does not depend on it. |
| **School-sponsored streaming** | Documented as a future lever; not built. | Keeps "budget-holder pays" open without complicating the first build. |

## 5. Open questions that remain

For Carl and Cat, genuinely undecided:

- **Final price**, and whether there is an annual option at launch. (Business / Cat.)
- **Trial spend control** — should a parent be able to choose *which* Click spends their free trial, rather than it being the first they engage? Slightly friendlier, slightly more to build.
- **Per-child pull-back precision** — accept the conservative guardian-granularity over-removal in v1, or build per-child from the start?
- **Apple review fit** — confirm the auto-renewable consumer subscription and Family Sharing posture against current App Store guidelines; confirm "restore purchases" UX.
- **Default distribution for `school` Clicks** — is per-child explicit enable enough, or should a school admin also be able to disable streaming for a Click wholesale?
