# ADR 0054 — The notification path opens a Stream publication without its observation sidecar

*Status: Accepted (2026-07-26). Stream poke notifications arrive with text and no thumbnail. The cause is settled and device-confirmed: the Notification Service Extension opens blobs with the retired pre-envelope `BlobCrypto` path, while still publishes moved to `stream-envelope-v1` on 2026-07-11 (`364cdd20`). The correct opener needs the observation sidecar, and the sidecar is not in the notification payload. **Decision: move the envelope-opening primitives into the `NotificationCryptoKit` package and open the publication WITHOUT its sidecar, skipping the sidecar digest check. No server change.** This is a deliberate, bounded weakening of an integrity guarantee, on the notification path only. It is defensible because the sidecar has **no pixel-producing role** — obscuration is baked into the published pixels at publish time, and a thumbnail assembled without the sidecar is byte-identical to one assembled with it. The rejected alternative — carrying the sidecar in the APNs payload so the extension could run the full receive order — fit the 4 KB budget comfortably and was refused anyway, because the sidecar's serialized length is a near-exact readout of the recognised-face count in the photo. Specified in [PROTOCOL.md §12.2.1](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md), which §12 was reconciled to reality alongside.*

*Code line numbers below are pinned to `3521a967` on `fix/nse-stream-poke-thumbnail` — the branch that implements this ADR, three commits on top of staging `a6835a63` (build 2217). The exceptions are the citations that name the **pre-implementation defect** — §1, §1.1's first obstacle, and the replaced decode in §2.4. Those name code the implementation deleted, so they stay pinned to `a6835a63` and say so inline. `main` carries an older `ios/` tree; none of these files live there.*

## Table of contents

1. [Context](#1-context)
   - [1.1 Why the extension cannot run the full receive order](#11-why-the-extension-cannot-run-the-full-receive-order)
   - [1.2 The sidecar has no pixel-producing role](#12-the-sidecar-has-no-pixel-producing-role)
2. [Decision](#2-decision)
   - [2.1 What the sidecar-free open still authenticates](#21-what-the-sidecar-free-open-still-authenticates)
   - [2.2 The residual risk, stated plainly](#22-the-residual-risk-stated-plainly)
   - [2.3 Still-only by construction, not by convention](#23-still-only-by-construction-not-by-convention)
   - [2.4 The bounded thumbnail decode](#24-the-bounded-thumbnail-decode)
3. [Why the sidecar may not ride in the APNs payload](#3-why-the-sidecar-may-not-ride-in-the-apns-payload)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [The cross-world gap, and the fix that shipped with this ADR](#5-the-cross-world-gap-and-the-fix-that-shipped-with-this-adr)
6. [Consequences](#6-consequences)
7. [Affected artifacts](#7-affected-artifacts)
8. [Relates to](#8-relates-to)

## 1. Context

A Stream poke notification arrives correctly on device and carries no image attachment. The extension launches, finds its App Group cache, unwraps the Click group key, and decrypts the Click name — the banner shows the Click name and "N new photos", which is the extension's own wording, not the server's. It then fails at exactly one step: the blob open.

`ios/NotificationServiceExtension/NotificationService.swift:155-156`, at `a6835a63` and before this ADR's implementation, does:

```swift
let contentKey = try BlobCrypto.unwrap(wrapped, under: groupKey)
return try BlobCrypto.open(ciphertext, with: contentKey)
```

Still publishes stopped producing that format on 2026-07-11 (`364cdd20`, "Close BlobCrypto for new Stream publishes"). A published still is now sealed by `StreamEnvelopeCrypto.sealStill` (`ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift:405-411`): `wrapped_blob_key_b64` is a deterministic-CBOR transport wrap whose inner key is wrapped under `K_wrap` — an HKDF key derived from a Stream-epoch key, not the raw group key — so `BlobCrypto.unwrap` throws immediately; and the object is a CBOR envelope whose plaintext is a media manifest, not a JPEG. The throw routes to the text-only branch, which is exactly the observed symptom.

`ios/MyClick/Notifications/StreamPokePrefetcher.swift:101-102`, at the same commit, carries the identical dead code. The in-app poke prefetch has been silently broken since the same date; it returns false and the Stream falls back to the normal relay path, so it shows no symptom.

### 1.1 Why the extension cannot run the full receive order

Two structural obstacles, both real:

**The correct opener is not visible to the extension.** At `a6835a63`, `StreamEnvelopeCrypto` and `StreamStillWire` lived in the app target. The extension can only see the `NotificationCryptoKit` local SwiftPM package, so calling `StreamEnvelopeCrypto.openPublication` did not compile from there. Moving them is what this ADR's implementation did — see §7 for the split as it landed.

**The notification payload has no sidecar.** The full open requires the observation sidecar envelope. Today that is `openPublication` (`ios/MyClick/StreamingUI/Crypto/StreamEnvelopeCryptoVideo.swift:132`) delegating to the shared `openPublicationCore` (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamEnvelopeCrypto.swift:399`), whose sidecar step is `:416-427`. The claim RPC that feeds the dispatcher does not return one. `claim_stream_notification_deliveries` returns `delivery_id, target_account_id, token_hex, environment, bundle_id, blob_id, click_id, group_key_version_id, storage_path, wrapped_blob_key_b64, recent_count` — no sidecar column, and the outbox row never held one.

So the notification path either gets the sidecar plumbed to it end-to-end, or it opens without one. Those are the only two options.

### 1.2 The sidecar has no pixel-producing role

This is the fact the decision rests on, and it is checkable rather than argued.

**`OpenedPublication.sidecarCBOR` has zero consumers in the app.** Grepping `sidecarCBOR` across every Swift file in the repository returns six hits and no reader: the property declaration (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamEnvelopeCrypto.swift:236`), the single assignment that populates it (`:449`), and four `XCTAssertEqual` round-trip assertions in `ios/MyClickTests/Stream/StreamEnvelopeCryptoTests.swift` (`:91`, `:177`, `:548`, `:709`). Nothing in the receive path reads it. The receive path renders `mediaComponentCBOR` and nothing else — `SupabaseStreamRelayApiClient.swift:771-781` opens the publication and immediately feeds `publication.mediaComponentCBOR` to `StreamStillWire.decodeStillComponentJPEG`.

**Obscuration is baked into the pixels at publish time.** `SupabaseStreamRelayApiClient.swift:379-388` builds the shared copy and then encodes it (comments elided):

```swift
let shared = try StreamSharedCopy().build(reviewedJPEG: jpeg, faces: reviewedFaces,
                                          distributeByPerson: distribute, style: style,
                                          dofApplied: dof)
let caps = try StreamStillWire.measureAndValidate(image: shared.jpeg)
let component = try StreamStillWire.encodeStillComponent(image: shared.jpeg, caps: caps)
let stillSidecar = try StreamStillWire.encodeObservationSidecar(
    image: shared.jpeg, caps: caps, faces: reviewedFaces,
    blurredPersonIDs: shared.blurredPersonIDs)
```

The same already-blurred `shared.jpeg` feeds both the media component and the sidecar. The sidecar **records** what was obscured; it never **causes** obscuration. There is no client-side compositing step that applies the sidecar's regions to the pixels, because there is nothing left to apply — the pixels arrived obscured.

The consequence: **a thumbnail assembled without the sidecar is byte-identical to one assembled with it.** Skipping the sidecar cannot produce an unobscured face, a differently-obscured face, or a face the publisher did not intend to send.

## 2. Decision

Move the envelope-opening primitives into `NotificationCryptoKit` and give the notification path an open that goes transport wrap → `K_blob` → `K_payload` → media manifest → still component → JPEG, **skipping the sidecar entirely**. No server change, no migration, no payload change.

As shipped, that opener is `StreamEnvelopeCrypto.openStillJPEGWithoutSidecar` (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamEnvelopeCrypto.swift:489`), and both notification call sites share it — the extension at `NotificationService.swift:248` and the in-app poke prefetch at `StreamPokePrefetcher.swift:113`. Everything the two opens do in common was factored into a private `openPayload` (`StreamEnvelopeCrypto.swift:512`) that `openPublicationCore` calls too, so the sidecar step is the only difference between them **by construction** rather than by two parallel bodies staying in sync.

Concretely, step 6 of the [PROTOCOL.md §11.2.1](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) recipient verification order — redeem the sidecar ticket, derive `K_sidecar`, authenticate and decrypt the sidecar, require its deterministic-CBOR digest to equal the manifest's `sidecar_digest`, require its `media_digest` to match — is **not performed on the notification path**. Every other step is. This is now a named carve-out in §11.2.1 and a normative construction in §12.2.1; it applies to the notification extension and to nothing else. Every in-app receive path continues to run the full order.

### 2.1 What the sidecar-free open still authenticates

Not much is given up, and it is worth being precise about what is not.

**The transport wrap stays authenticated under `K_wrap` with `wrapAAD`**, which binds the Stream epoch id, the Stream epoch generation, and the group-key-version id on top of `AAD_base`. A wrap for a different epoch, generation, or group-key version does not open.

**The payload envelope stays authenticated under `K_payload` with `payloadAAD`**, which binds the domain label, wire version, `world_id`, `click_id`, `client_publication_id`, `publisher_account_id`, `publisher_device_id`, `root_expires_at`, `consent_epoch`, and `subject_tag_digest`.

**`decodeMediaManifest` (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamEnvelopeCrypto.swift:806-845`) equality-checks every one of those fields** against the context reconstructed from the transport binding before it returns any bytes. Any mismatch throws `Error.contextMismatch` and no media is returned. The manifest's own `media_digest` and `sidecar_digest` are still read and still bound inside the AEAD; what is skipped is fetching the sidecar and proving that a sidecar matching `sidecar_digest` actually exists.

So the property lost is precisely one: *the publisher committed to a specific observation record, and that record was really uploaded and really matches*. The properties retained are authenticity of the ciphertext, the key, the epoch and the entire publication context.

### 2.2 The residual risk, stated plainly

A Click member who **already holds `K_blob`** — that is, a party who already has the plaintext photo — could seal a manifest whose `sidecar_digest` points at a sidecar that was never uploaded, or that does not match. The extension would build a thumbnail from it.

The consequence is that the banner shows a thumbnail which the in-app Stream then **refuses to open**, because the in-app path runs the full order and fails closed on the sidecar with `contextMismatch`. The user sees a photo in a notification and an error when they tap through.

That is an **inconsistency, not a disclosure**. It is not an obscuration bypass: the attacker controls the pixels either way, because the pixels are the ones they published. It leaks nothing to anyone who did not already have it. It requires an authorised, already-admitted Click member — not the relay, not Apple, not an outsider. And it is loud rather than silent, because the two surfaces disagree visibly.

### 2.3 Still-only by construction, not by convention

[PROTOCOL.md §12.2](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) forbids the extension fetching or decrypting a MOV, a Live aggregate, X11 media, or any chunked/unknown kind. That is enforced by **splitting the crypto file** so the surface linked into `NotificationCryptoKit` exposes a still-only open and contains no video or Live decoder at all — rather than by moving AVFoundation into the notification package and relying on a runtime `guard` to never call it.

The reason to prefer the split: a convention is one refactor away from being violated, and the failure mode of violating it is an extension that pulls a 16 MB MOV into a 24 MB budget on a locked phone. A structural bar cannot be violated by accident — the code to open a movie is not present in the binary. A publication whose manifest declares a non-still kind fails closed to text.

### 2.4 The bounded thumbnail decode

Once the open works, memory becomes the next defect rather than a hypothetical. The path this replaced was `UIImage(data:)` followed by a `UIGraphicsImageRenderer` downscale (`NotificationService.swift:164-166`, `:190-192`, at `a6835a63`). `StreamStillWire.maxEdge` is `16_384` (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamStillWireDecode.swift:20`), so a maximal admitted still decodes to roughly a gigabyte of backing store — against an extension budget commonly cited near 24 MB. The extension would be killed, not degraded, and the user would see nothing.

The decode therefore moves to `CGImageSourceCreateThumbnailAtIndex` with a 360-pixel maximum pixel size — the value `thumbnailMaxEdge` already carried, now at `NotificationService.swift:16`, with the decode itself at `thumbnailJPEG` (`:295-325`). ImageIO decodes straight to the requested size, so peak working set is one 360-pixel surface plus the encoded bytes, **independent of the source dimensions**.

Two honesty notes. The 24 MB figure is the commonly-cited extension budget, **not a measured one** — no release-build physical-device harness has been run against this extension. And the measurement report §12.2 has always owed is still owed: until it lands and its constants pass review, the 360-pixel bound may not be raised and no additional decode may be added to that path. Bounding the decode by construction is what makes the path shippable now; it does not discharge the measurement.

## 3. Why the sidecar may not ride in the APNs payload

This is the most important paragraph in this record, because the alternative it rejects is the cheaper-looking one and a future reader must be able to see why it was refused.

The obvious cleaner design is to plumb the sidecar through — add it to the outbox row, to the claim RPC's return table, and to the APNs payload — and then call `openPublication` unchanged, keeping the integrity check. It is structurally tidier. It costs a migration and an edge-function change. And on size it is comfortable: measured against 22 real staging publications, the resulting payload came to roughly **1,569 of the 4,096 bytes** APNs allows.

**It was rejected on a measured privacy leak, not on size.**

The observation sidecar's serialized length is an almost-exact readout of the **number of recognised faces in the photo**. Measured over the same 22 real staging blobs: **173 bytes with zero faces, +82 bytes per additional face, ±2 bytes of jitter.** The structure is a fixed header (`sidecar_version`, `media_digest`, a 16-byte generation nonce, a render-record digest) plus one `subject-observation-still-v1` entry per recognised subject, and deterministic CBOR makes each entry a near-constant width. Encrypting the sidecar does not help: AES-GCM hides content, not length, and this protocol claims no padding, no cover traffic, and no sealed sender (§11.18).

So carrying the sidecar in the payload would hand **Apple** — and anyone with access to APNs delivery records — a per-photo counter of how many enrolled children were recognised in each photo, alongside the Click id and timestamp it already sees. Over a school Click that is a per-event attendance signal derived from biometric recognition, delivered to a third party, in the clear.

[PROTOCOL.md §12.1](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) forbids a "subject id/count" in the APNs payload by name, and §12.5's privacy invariant states that APNs receives "no subject tag/count". Both were written before this measurement and both are exactly on point. A length-correlated proxy for the count is the same disclosure as the count; the invariant would have been broken in substance while appearing intact in form.

Skipping a digest check whose subject has no pixel-producing role costs an integrity property that no attacker outside the Click can reach. Shipping a face counter to Apple costs the privacy claim the product is built on. We took the first.

## 4. Alternatives considered and rejected

- **Plumb the sidecar through the outbox, the claim RPC and the APNs payload (approach B).** Rejected on the measured face-count leak in §3. Not rejected on size — it fit in ~1,569 of 4,096 bytes — and not rejected on effort. If a future construction pads the sidecar to a fixed size or moves it behind a second authenticated fetch, this becomes viable again and should be revisited.
- **Add a second authenticated object fetch from the extension to retrieve the sidecar.** Rejected for now: it doubles the network work inside a 30-second extension budget on a cold, possibly locked, possibly poorly-connected device, for an integrity property §1.2 shows produces no pixel difference. It is the natural upgrade path if the residual of §2.2 ever needs closing, and it does not require a payload change.
- **Move `StreamEnvelopeCrypto`, `StreamStillWire`, `StreamVideoWire` and `StreamLiveWire` wholesale into `NotificationCryptoKit`.** Rejected: it drags AVFoundation into the notification package and puts a video decoder inside the extension binary, leaving §12.2's moving-media prohibition enforced only by a `guard` someone can delete. §2.3's split makes the prohibition structural.
- **Keep the legacy `BlobCrypto` path alive for notifications by publishing a second, pre-envelope copy of each still.** Rejected outright: it reintroduces the retired format `364cdd20` deliberately closed, doubles object storage, and creates a second ciphertext of the same photo under weaker binding. Publishing the same pixels twice under two constructions is a downgrade oracle.
- **Ship no thumbnail and accept the text-only banner.** Rejected: the thumbnail is the feature ([ADR-0029](0029-live-photo-notifications-stream.md) Flavor A), the whole notification crypto bridge ([ADR-0030](0030-notification-crypto-bridge-cached-group-key.md)) exists to make it possible, and the alternative is a permanently half-built path that will rot further.

## 5. The cross-world gap, and the fix that shipped with this ADR

`NotifCacheEntry` (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/NotifCache.swift:6-36`) originally carried only `clickID`, `groupKeyVersionID`, `wrappedGroupKeyB64` and `clickNameCiphertextB64` — and **no `worldID`**. An extension with no world to pass would have had to call the open with `expectedWorldID: nil`, which skips the cross-world check (`StreamEnvelopeCrypto.swift:520`, inside the shared `openPayload`). The app's production receive path has always passed its resolved world (`SupabaseStreamRelayApiClient.swift:776`).

The consequence would have been: a publication sealed in a different world whose group key collided — the restored-dump case [ADR-0051](0051-world-id-deployment-singleton-minted-by-relay-pinned-by-client.md) exists to prevent — opening in the extension where the app would reject it.

**This affected approach A and approach B equally.** Plumbing the sidecar through would not have supplied a world either; the gap was in the cache schema, not in the open. It is recorded here rather than silently carried, per ADR-0038's closing principle that a bridge must be named.

The fix was small and purely additive, and it **landed with the implementation of this ADR, not later**. `worldID` is now a field on `NotifCacheEntry` (`NotifCache.swift:21`) behind a `schemaVersion` bump to 2 (`NotifCacheFile.currentSchemaVersion`, `:42`), and the extension passes it to the open (`NotificationService.swift:92`, `:252`). The app is the **only writer** of this cache, so a version-1 entry is simply re-written on the next warm — there is no migration, no server change, and no cross-process compatibility window.

One refinement over the sketch this section originally carried. The field is `UUID?`, not `UUID`, because a version-1 entry decodes without it; and on that `nil` the extension **fails closed** rather than opening with the check disabled. It declines the thumbnail and delivers a text-only banner (`NotificationService.swift:238-241`, surfaced as the `worldUnavailable` failure case). Declining to perform a check is honest; passing `nil` down and calling the check done is not. The degradation is bounded and self-healing — the banner stays text-only until the next cache warm, which happens on every launch and on every membership or key change. The in-app poke prefetch reaches the same place by a different route: it resolves the world itself (`StreamPokePrefetcher.swift:107`) and declines the prefetch if it cannot.

## 6. Consequences

- Stream poke notifications show the obscured thumbnail again. So does the in-app poke prefetch, which has been dead since the same commit.
- The protocol carries one named, bounded exception to the §11.2.1 recipient verification order. It is written into §11.2.1 as a carve-out and into §12.2.1 as a construction, so a reader of either finds it.
- The extension binary contains no video or Live decoder. Enabling moving-media notifications is now a code change with a review, not a flag.
- The extension's peak decode is bounded by construction rather than by measurement. The measurement report §12.2 owes is unchanged and still owed; this ADR narrows what it must bless, it does not replace it.
- PROTOCOL §12 was reconciled to the shipped system in the same change. Six undocumented payload fields, the replacement of ticket redemption by a pre-signed R2 URL, the absence of any revocation call on the notification path, the non-generic alert copy, the live Live Activity path, and the `NSFileProtectionCompleteUntilFirstUserAuthentication` protection class (not `Complete`) are now specified rather than aspirational. `signed_url` and `wrapped_blob_key` were already authorised by [ADR-0030 §2.4](0030-notification-crypto-bridge-cached-group-key.md); the rest was drift.
- If the residual of §2.2 ever needs closing, the upgrade is a second authenticated fetch from the extension — not a payload field. That door stays shut.

## 7. Affected artifacts

As landed on `fix/nse-stream-poke-thumbnail` (`3521a967`):

- `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamEnvelopeCrypto.swift` — moved here from `ios/MyClick/StreamingUI/Crypto/`. Carries the seal/open core, `openPublicationCore` (`:399`), the sidecar-free `openStillJPEGWithoutSidecar` (`:489`), and the shared `openPayload` prefix (`:512`) both opens run.
- `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/StreamStillWireDecode.swift` — new. The `StreamStillWire` type, its caps, codec, errors and `decodeStillComponentJPEG`, so the extension decodes a still without linking the app.
- `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/DeterministicCBOR.swift` — moved here from `ios/MyClick/StreamingUI/Crypto/` for the same reason.
- `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/NotifCache.swift` — the `worldID`-carrying cache entry at `schemaVersion` 2 (§5).
- `ios/MyClick/StreamingUI/Crypto/StreamEnvelopeCryptoVideo.swift` — new, and the app-target half of the split: `openPublication` / `openStill` / `openVideo` / `openLive`, `sealVideo` / `sealLive`, and the Live component unpacker the app hands to `openPublicationCore`. This is where AVFoundation stays, and it is not linked into the extension.
- `ios/MyClick/StreamingUI/Crypto/StreamStillWire.swift` — keeps the encode and measure half, which needs ImageIO, CoreGraphics and the app's `FaceRecord` and is reached only from the publish path.
- `ios/NotificationServiceExtension/NotificationService.swift` — replaces the `BlobCrypto` open and the `UIImage`/`UIGraphicsImageRenderer` downscale.
- `ios/MyClick/Notifications/StreamPokePrefetcher.swift` — same replacement, same change.
- `ios/project.yml` — the test bundle now links the `NotificationCryptoKit` product, since the Stream wire tests name types the split moved there.
- `PROTOCOL.md` §11.2.1, §12 (public `myclick-protocol` repo) — the carve-out and the reconciled §12.
- No server, migration, RPC or edge-function change.

## 8. Relates to

- [ADR-0029 — Live photo notifications on the Stream](0029-live-photo-notifications-stream.md): Flavor A is the thumbnail this ADR restores.
- [ADR-0030 — Notification crypto bridge](0030-notification-crypto-bridge-cached-group-key.md): the cached group key this path unwraps, and the send-time entitlement model (§2.4) that authorises `signed_url` and `wrapped_blob_key` in the payload.
- [ADR-0038 — Stream envelope pre-production bridges](0038-stream-envelope-preproduction-bridges.md): the same envelope construction, and the discipline of naming a bridge rather than carrying it silently.
- [ADR-0051 — `world_id` is a deployment singleton](0051-world-id-deployment-singleton-minted-by-relay-pinned-by-client.md): the cross-world check §5 records — named as a gap when this ADR was written, closed by its implementation.
- [ADR-0005 — Capture on-disk posture](0005-capture-on-disk-posture.md): the same habit of stating the residual plainly rather than claiming a guarantee the implementation does not deliver.
