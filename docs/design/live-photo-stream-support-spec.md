# Live Photo → Stream: full-support design

## Table of contents

1. [Goal](#1-goal)
2. [Why it's blocked today](#2-why-its-blocked-today)
3. [What already exists (and what's genuinely new)](#3-what-already-exists-and-whats-genuinely-new)
4. [The design — one atomic `live` publication](#4-the-design--one-atomic-live-publication)
5. [Publish flow](#5-publish-flow)
6. [Receive flow](#6-receive-flow)
7. [Provenance, obscuring, atomicity](#7-provenance-obscuring-atomicity)
8. [Protocol amendment](#8-protocol-amendment)
9. [Error handling and edge cases](#9-error-handling-and-edge-cases)
10. [Testing](#10-testing)
11. [Scope and sequence](#11-scope-and-sequence)
12. [Open questions](#12-open-questions)

---

## 1. Goal

A photographer can share a **Live Photo** to a Click, and a recipient receives a **real, tap-and-hold Live Photo** — playable in the Stream and saveable to Apple Photos as a genuine Live Photo (one `.photo` + one `.pairedVideo`), not a flattened still and not a plain video. Founder decision, 2026-07-13: "full support."

Non-goals: changing X11 pre-roll capture (§8.21.1–8.21.5); any still-only or video-only Live "downgrade."

## 2. Why it's blocked today

`EncryptedPocketStore.sealableReviewedCopy` throws `streamVideoPublicationBlocked` for any `isLivePhoto` item (`EncryptedPocketStore.swift:347`), because PROTOCOL §8.21.8 rejects Live aggregates at §11.2.1's typed pre-row gate. §8.21.8 states the reason plainly: *"Opening Stream Live requires a separate reviewed atomic aggregate wire schema; this section neither supplies nor implies one."* This spec supplies that schema.

The block currently surfaces through the **video** error path, so a Live Photo publish attempt reads as "can't share this video." That misleading surface is what the user hit; it is also the most likely cause behind the earlier "videos won't publish" (X70) report — plain video publishes and opens correctly.

## 3. What already exists (and what's genuinely new)

The protocol has already specified the **local** Live pair completely, and much of the machinery is built:

| Layer | Status |
|---|---|
| Whole-pair recognition + obscuring (one keep/obscure verdict across still + movie) | Built — §8.21.6; the render already produces an obscured still + obscured movie |
| Local pairing + develop to Photos (shared content-id, still-image-time marker, atomic `.photo`+`.pairedVideo`) | Built — `developLivePhoto`, §8.21.7/§8.18 |
| Pocket model for a Live item (`isLivePhoto`, `livePhotoContentIdentifier`, shutter still, render movie) | Built — `putRenderingVideo(isLivePhoto:)`, `setLivePhotoShutterStill` |
| Stream **display** of a Live blob (live glyph, press-and-hold ring) | Built but **unfed** — `StreamViewModel.livePhotoBlobIDs`, `StreamLiveHoldRing`; comment at `StreamViewModel.swift:186` notes no delivery path marks a blob live yet |
| Stream envelope carrying **two** media kinds (still=0, video=1) | Built — `StreamEnvelopeCrypto` |

**Genuinely new work:** (a) a `live` media-kind in the envelope manifest carrying both components + pairing; (b) a publish path that seals the pair instead of blocking; (c) a receive path that marks the blob live and re-pairs it for display + save; (d) the protocol amendment. No new key mechanics — it rides the existing K_blob / K_payload / K_sidecar / transport-wrap hierarchy unchanged.

## 4. The design — one atomic `live` publication

A Live Photo becomes **one** logical publication (one row, one `K_blob`, one delivery), carrying both halves. This is the atomic aggregate §8.21.8 asks for: both halves authenticate together or the item fails — never a partial, never a poster escape hatch.

Extend the envelope's **media manifest** with a third `mediaKind = 2` (`live`) whose payload carries:

- `stillComponentCBOR` — the obscured full-res key still (same encoding as a `still` publication's component, `StreamStillWire`).
- `movieComponentCBOR` — the obscured ~1.5 s motion movie (same encoding as a `video` publication's component, `StreamVideoWire`).
- `pairing`: the `output_content_identifier` (UUIDv4) and the `still_image_time` marker (`P_output_still`) — the exact two facts Apple needs to reconstitute a Live Photo (§8.21.7).
- `stillDigest` + `movieDigest` — SHA-256 of each component, authenticated in the manifest AAD like today's single `mediaDigest`.

One **observation sidecar** (`K_sidecar`) covers the whole pair — one verdict set spanning still + movie (§8.21.6), exactly as the render produced it. One **provenance token** is sealed in the payload manifest (as today), and the recipient bakes it into **both** output components at save (§8.21.7 "one token, twice").

Everything else — `K_blob` wrap under the Stream epoch key, transport wrap, AAD binding, delivery, TTL/shred, revocation — is **unchanged**. The `live` aggregate is a bigger payload, not a new cryptographic construction.

## 5. Publish flow

1. `EncryptedPocketStore.SealableReviewedCopy` gains a `.live(still: Data, movie: Data, faces: [FaceRecord], timeline: VideoTrackTimeline, contentID: String, stillImageTime: CMTime)` case.
2. `sealableReviewedCopy(for:)` stops throwing for `isLivePhoto`; instead it decrypts the obscured render movie + obscured key still (exactly as `developLivePhoto` does) and returns `.live(...)`.
3. `StreamEnvelopeCrypto.sealLive(...)` (parallel to `sealStill`/`sealVideo`) seals both components + pairing under one `K_blob` into a `mediaKind = 2` manifest.
4. The seal caller (`SupabaseStreamRelayApiClient` publish path) uploads the single ciphertext + wrap + sidecar via the existing `publish_stream_blob` RPC — no schema change server-side (the pair lives inside the encrypted payload; the relay stays blind).

## 6. Receive flow

1. `StreamEnvelopeCrypto.openPublication` learns `mediaKind = 2` → returns both components + pairing (extend `OpenedPublication` with an optional `paired` payload; still/video unchanged).
2. `SupabaseStreamRelayApiClient.fetchStreamBlobCiphertext` recognises the live kind, marks the blob in `StreamViewModel.livePhotoBlobIDs` (lighting up the already-built glyph + hold-ring), and surfaces both the key still (for the grid/1-up) and the movie (for press-and-hold playback via `PHLivePhotoView`).
3. **Save to Photos** re-pairs into a real Live Photo by the **same** path as `developLivePhoto`: mint/reuse the content-id, stamp the still's MakerApple key-17 + the movie's `quickTimeMetadataContentIdentifier` + the one still-image-time marker, bake the provenance token into both, and write via one `PHAssetCreationRequest` with exactly one `.photo` + one `.pairedVideo`.

Because the local develop already does all of step 3, the receive-save is a reuse of that code against the delivered pair rather than the sealed pocket original.

## 7. Provenance, obscuring, atomicity

- **Obscuring** is whole-pair and already applied before publish (§8.21.6). The seal ships already-obscured components; the relay never sees cleartext.
- **Provenance:** one token, sealed once in the payload manifest, baked verbatim into both saved components (§8.21.7). Stamp failure in either component aborts the save — no partial.
- **Atomicity:** the manifest authenticates both digests; if either component is missing or fails its digest/AAD check, `openPublication` throws and the item shows the honest fail-closed state. There is no still-only / video-only / loose-pair fallback (§8.21.7).

## 8. Protocol amendment

Lands in `myclick-protocol/PROTOCOL.md` **before** implementation (protocol-first):

1. **New §11.2.x — "Live aggregate wire schema":** define `mediaKind = live`, the two authenticated components, the pairing fields, the single whole-pair sidecar, and the both-or-nothing atomicity rule. Reference §8.21.6/8.21.7 for the obscuring + pairing semantics it inherits.
2. **§11.2.1** typed pre-row gate: admit `live` (currently rejects it). Keep every other gate identical.
3. **§11.2.2** canonical records: extend for the pair's digests + pairing fields.
4. **§8.21.8:** change the Stream-exclusion paragraph from "rejected … requires a separate reviewed atomic aggregate wire schema" to "admitted under §11.2.x," retaining the review-gate requirement.
5. **§11.4 delivery:** unchanged — the `live` aggregate delivers through the same gate + envelope + sidecar (the sidecar is already delivered as of the 2026-07-13 X69 fix).

The banner at the top of the protocol ("Live aggregates … remain disabled") updates to reflect the new admitted schema.

## 9. Error handling and edge cases

- **Over-cap movie:** effectively impossible — a Live Photo's motion is ~1.5 s and always well under the §11.2.1 caps. Keep a **defensive fail-closed**: if a movie ever exceeds a cap, block the publish honestly (no still-only downgrade). No trim gate (unlike plain video, which can be 10 s).
- **Missing shutter still or render movie:** the item is not a complete Live pair → block publish with an honest message; never publish half.
- **Recipient on an old build** that doesn't understand `mediaKind = 2`: `openPublication` throws `unsupportedMediaKind` and the cell shows fail-closed "can't display" rather than a wrong render. (Forward-compat: gate the publish UI so Live sharing only lights up once recipients can be expected to have the capable build; or accept graceful fail-closed on laggards.)
- **Honest publish surface:** replace the misleading `streamVideoPublicationBlocked` reuse — while Live sharing is behind its review gate, the message must say "Live Photos can't be shared yet," not "can't share this video."

## 10. Testing

- **Unit (bench-free):** `sealLive` → `openPublication` round-trip returns byte-identical still + movie + pairing; digest tamper on either component fails closed; `unsupportedMediaKind` on a laggard decoder.
- **Recognition:** whole-pair obscuring already covered by the render's tests; add a case asserting the sealed pair carries the same verdict set for still + movie.
- **Device:** publish a Live Photo to a Click from CHM; a second account receives a tap-and-hold Live Photo in the Stream, and Save-to-Photos yields one Live Photo that plays in Apple Photos. Verify provenance present in both components.

## 11. Scope and sequence

1. Protocol amendment (§11.2.x, §11.2.1, §11.2.2, §8.21.8, banner) — direct to `myclick-protocol` main.
2. Envelope: `mediaKind = live` manifest + `sealLive` + `openPublication` (unit-tested).
3. Publish: `SealableReviewedCopy.live` + unblock `sealableReviewedCopy` + seal caller.
4. Receive: mark-live + display (reuse existing glyph/ring) + save-to-Photos (reuse `developLivePhoto` pairing).
5. Honest publish-surface copy.
6. Device verification, then ship through the normal feature → staging → main flow.

Each of 2–5 is an independently testable unit landing on the feature branch.

## 12. Decisions (2026-07-13, founder)

- **No dev-only flag.** Live sharing ships as a normal feature through the standard feature → staging → main pipeline — not behind a separate capability flag. The **protocol amendment of §8 (founder sign-off + the written, reviewed aggregate schema) stands as the §8.21.8 protocol/security review**; device verification on the dev TestFlight precedes the staging → main promotion, as for any feature. `#8.21.8` is amended to record the review as satisfied, not to add a runtime gate.
- **Forward-compat: accept fail-closed on old recipients.** We do not hold Live-share publish until every recipient has the capable build; an old build that can't read a `live` aggregate shows a fail-closed "can't display" (never a wrong render). Low stakes in closed beta.
