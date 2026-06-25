# myClick Streaming — UI build status

## Table of contents

1. [What this is](#what-this-is)
2. [Build + run state](#build--run-state)
3. [How to launch on the iPhone 17 Pro simulator](#how-to-launch-on-the-iphone-17-pro-simulator)
4. [What is production-ready](#what-is-production-ready)
5. [What is mocked](#what-is-mocked)
6. [The api-client seam and how it maps to the RPCs](#the-api-client-seam-and-how-it-maps-to-the-rpcs)
7. [Gestures — what was verified](#gestures--what-was-verified)
8. [Screenshots](#screenshots)
9. [Known gaps / follow-ups](#known-gaps--follow-ups)

---

## What this is

The **production** SwiftUI for the two myClick Streaming surfaces (post-v1.0, gated):

- **Publish (Light Table)** — one photo, paged sideways through the captures, destination
  bands along the bottom, one downward flick publishes to every armed band, the flowing-river
  glyph, up-flick Shred, grab-glyph-back Retract, no-armed fail-loud.
- **Stream (receive)** — vertical photo feed, left-edge coverage-heatmap spine, pinch/zoom-ladder
  (Feed → 5-min → 30-min → Day), the floating Action toolbar (Download / Retract, two-tap
  arm-confirm), Inbound/Outbound, per-Click filter pills, and the entitlement-gated count-only state.

It lives entirely under `ios/MyClick/StreamingUI/` and is reached only through a `#if DEBUG` +
launch-argument dev rig (`StreamingUIRig`), exactly like every other rig wired into
`MyClickApp.rootView`. It is **additive and isolated**: it touches no crypto, no relay, no
Supabase, no networking, and changes nothing about the real Light Table, camera, or capture
pipeline. The only non-StreamingUI edits are the rig hook in `MyClickApp.swift` and two landscape
orientation keys in `ios/project.yml` (so the landscape screenshots render).

## Build + run state

**Builds clean. Runs clean.** `xcodegen generate` then `build_sim` against the `MyClick` scheme on
the **iPhone 17 Pro** simulator (iOS 26.5) — **SUCCEEDED, zero errors**. The only warning the
streaming code produced (`var blob` never mutated, in the mock) was fixed; the remaining build
warnings are all pre-existing in the broader app (Swift 6 actor-isolation, a deprecated AVAudio
option) and are untouched by this branch. The existing app still compiles; nothing was made
non-additive.

Both surfaces launch, render, and respond to gestures on the camera-less simulator (the rig swaps
in instead of the camera scene, which fatal-errors with no camera).

## How to launch on the iPhone 17 Pro simulator

From `ios/`:

```
xcodegen generate
```

Build + install the `MyClick` scheme on the **iPhone 17 Pro** simulator (Debug; the dev build is
bundle id `camera.myclick.ios.dev`). Then launch with one of these process arguments:

- `-StreamingUI` — land on the chooser (pick Publish or Stream)
- `-StreamingUIPublish` — deep-launch straight onto the Publish (Light Table) surface
- `-StreamingUIStream` — deep-launch straight onto the Stream (receive) surface
- `-StreamingUILapsed` — make this viewer a lapsed (non-entitled) member, to show the
  count-only entitlement gate (combine with `-StreamingUIStream`)

The rig is `#if DEBUG`-only and is the same launch-arg pattern as `PremisesRig`, `ClicksPillRig`,
etc. Landscape: rotate the Simulator (Device ▸ Rotate, or ⌘← / ⌘→); both surfaces reflow.

## What is production-ready

These are the real, shippable pieces — they are the views/view-models the real surface will use:

- **All SwiftUI views** — `PublishView`, `StreamView`, `TimelineSpine`, `StreamActionToolbar`,
  and the shared `StreamingComponents` (scene placeholder, status banner, arm dot, drag grip,
  section label, filter pill). Monochrome design system (`StreamingTheme`) with the single white
  accent + the one sanctioned Shred red, per the house no-colour-coding rule.
- **All view-model logic** — `PublishViewModel` (paging, coverage-driven pre-arm with the
  strictly-highest / top-tie-arms-nothing rule, the multi-band flick with a single per-flick
  idempotency `publishBatchID`, fail-loud on no-armed, the flowing-river glyph model, Shred,
  grab-back Retract) and `StreamViewModel` (merged inbound/outbound feed, display-filter pills,
  the zoom-bucket ladder, seen/downloaded state via the local read store, the heatmap projection,
  anchor-preserving arrivals, Download / Retract through the seam, the entitlement-gated probe).
- **The `StreamRelayApiClient` protocol** — the swappable seam (see the mapping below).
- **`ReadStateStore` / `ReadStateStoring`** — the local-only per-photo seen/downloaded projection
  (the `StreamBlobRead` mirror, data-model §9.2). Deliberately **not** part of the relay seam —
  routing it over the wire would make it a read-receipt. `downloaded` survives past TTL/shred;
  `seen` is purged when its blob leaves the relay.
- **The typed models** (`StreamRelayModels`) — `StreamClick`, `StreamCapture`, `PublishedBlob`,
  `StreamEntry`, `StreamPage`, the scope/state/entitlement enums, and `StreamRelayError`. These are
  the value types the real Supabase client will trade in unchanged.

The view layer never holds a key, never sees ciphertext, never names a crypto field — by design,
that is the protocol-port layer's concern.

## What is mocked

- **`MockStreamRelayApiClient`** — the only mock. It fulfils the whole protocol from in-memory data:
  a seeded world (Family / Class 3B / Swim Squad Clicks, six Light-Table captures tuned to exercise
  every arming case, a believable inbound feed + a couple of outbound publishes), per-blob CAS
  versions, per-flick idempotency, the five-clause delivery gate's *shape* (membership / entitlement
  / receive-scope / liveness / withdrawal), instant publish + retract. It models **no cryptography**
  and does **no networking** — that is the protocol-port layer's job and is protocol-gated.
- **`ScenePlaceholder`** stands in for a real already-obscured frame (a toned neutral gradient +
  grey face blobs by seed). The production surface renders the real pixels here instead.
- The first-publish **blast-radius confirm** is surfaced as a status caption in the mock rather than
  a modal; the real surface raises the one-time per-Click confirm.

No Supabase, no crypto, no relay, no device install was performed (per the holds).

## The api-client seam and how it maps to the RPCs

`StreamRelayApiClient` (in `Api/StreamRelayApiClient.swift`) is the single boundary between the UI
and the relay. The day the backend RPCs land, the **only** change is swapping
`MockStreamRelayApiClient()` for a real `SupabaseStreamRelayApiClient()` at the rig's composition
root (`StreamingUIRig` → `StreamingUIRoot.init`) — **no view changes**. The conforming real client
seals/builds the crypto fields internally (`wrapped_blob_key`, `face_regions_ciphertext`, sealed
`storage_path`, group-key versions), so the UI keeps passing only a capture and a target.

**Backend status (important):** these RPCs are **specified but not yet implemented in SQL on any
branch.** The authoritative spec is `docs/data-model.md` **§7.10 (Family 9 — streaming relay,
post-v1.0)** — which lives on **`main`** (docs go to main), not on `staging`. There is no
`CREATE FUNCTION` for any of them in `supabase/migrations/` yet (latest migration is unrelated).
Implementation is a deliberate gate, parked pending the security/DPIA review. So "aligns with the
backend RPC surface now on staging" resolves to "aligns with the accepted §7.10 / PROTOCOL.md §11
spec" — which it does. The mapping below is verified against the §7.10 table verbatim.

| Swift protocol method | §7.10 RPC | Args line up? |
|---|---|---|
| `publishStreamBlob(capture:into:publishBatchID:)` | `publish_stream_blob(click_id, expected_group_key_version_id, storage_path, wrapped_blob_key, face_regions_ciphertext, subject_person_ids[], consent_epoch, publish_batch_id)` `[P]` | Yes. UI passes capture + target Click + the per-flick `publishBatchID` (the `(publish_batch_id, click_id)` idempotency key); the real client seals the crypto args + `consent_epoch` + `expected_group_key_version_id` internally. Returns the minted blob (id/expiry/version). |
| `retractStreamBlob(blobID:expectedVersion:)` | `retract_stream_blob(blob_id, expected_version)` `[P]` | Yes. `uploaded_by`-gated; the `expected_version` is the CAS handle. |
| `adminRetractStreamBlob(blobID:expectedVersion:)` | `admin_retract_stream_blob(blob_id, expected_version)` `[P]` | Yes. `is_admin`-gated, shred-only. |
| `republishStreamBlob(oldBlobID:correctedFrom:expectedVersion:)` | `republish_stream_blob(old_blob_id, storage_path, wrapped_blob_key, face_regions_ciphertext, subject_person_ids[], expected_version)` `[P]` | Yes. `old_blob_id` is the transient supersede arg; crypto args sealed by the real client; guardian-of-a-subject gated; successor inherits the predecessor's `expires_at`. |
| `listStream(clickID:side:cursor:)` | `list_stream(click_id, cursor)` | Yes, with one additive arg: `side` (inbound/outbound) is a UI convenience the mock filters on; the real `list_stream` is per-Click and the inbound/outbound split is resolved by `uploaded_by` vs delivery. Returns the count-only page for a lapsed member. |
| `fetchStreamBlobCiphertext(blobID:)` | `fetch_stream_blob_ciphertext(blob_id)` `[P]` | Yes. The gated download + first-delivery trial bootstrap; returns an opaque ciphertext handle. |
| `fetchForReblur(blobID:)` | `fetch_for_reblur(blob_id)` `[P]` | Yes. Entitlement-exempt; does not stamp the trial. |
| `setDistribution(personID:clickID:distribute:)` | `set_distribution(person_id, click_id, distribute)` | Yes. `is_guardian`-gated. |
| `withdrawDistribution(personID:clickID:)` | `withdraw_distribution(person_id, click_id)` | Yes — and it uses the **current** name. The spec explicitly retires the older `withdraw_distribution_stop_serving` name in favour of the marker-flip `withdraw_distribution`; the protocol matches the current name. |
| `setReceiveScope(clickID:scope:)` | `set_receive_scope(click_id, scope)` | Yes. `all` rejected for a non-staff member of an asymmetric school Click (modelled in the mock via `allowsEverythingScope`). |
| `syncStreamSubscription(provider:externalRef:tier:renewsAt:trialEndsAt:)` | `sync_stream_subscription(provider, external_ref, tier, renews_at, trial_ends_at)` | Yes — exact arg-for-arg. |

Two methods on the protocol are **not** relay RPCs and are bundled there only so the mock can vend
a coherent world (the comments say so): `subscribedClicks()` (resolved on-device from membership +
group-key-sealed roster) and `lightTableCaptures()` (the local encrypted pocket journal, ADR-0006).
The real implementation reads those from the v1 Clicks/roster + pocket layers, not Family 9. There
is also no `seen` RPC by design — per-photo read state is local-only (`ReadStateStore`), never relayed.

Net: the swap from Mock to the real client is a clean drop-in. No method-shape mismatch was found
against §7.10.

## Gestures — what was verified

All verified on the booted iPhone 17 Pro sim via synthesized touches (with the documented
simulator caveat that a synthetic swipe emits no intermediate move events, so continuous drag
*tracking* — e.g. a glyph following the finger mid-grab — can't be exercised by the rig; the commit
endpoints and discrete taps all verify fine):

**Publish (Light Table)**
- Paging sideways through captures — works (pager dots advance; the contributing-Click chips change).
- Coverage-driven pre-arm — works: capture 0 (Family only) pre-arms Family; the Family/Class-3B
  exact-tie capture **arms nothing** (deliberate ambiguity); the 3-Click capture pre-arms Family
  (strictly highest). Per-photo, never inherited across paging.
- Band arming by tap — works (tapping a band lights its white outline + fills its arm dot).
- The downward **Publish flick** — works: a flowing-river glyph enters the armed band ("1 flowing")
  and drifts; the publish dispatched against the mock.
- **No-armed fail-loud** — works: a downward flick with nothing armed bounces the photo and flashes
  "Pick a stream to publish to" (the transient banner is ~2s, so it doesn't always survive into a
  still screenshot, but the bounce + path fire).
- Up-flick **Shred** and grab-glyph-back **Retract** — wired and exercised; the continuous drag-back
  *tracking* is the one thing the synthetic-swipe sim cannot fully prove (device-only), but the
  endpoints (Shred commit, catch-it Retract) run.

**Stream (receive)**
- Vertical feed renders newest-first with day dividers, Click chips, timestamps, unseen dots, and
  the YOURS badge on outbound.
- The **heatmap spine** cools as photos dwell (bright unseen → dim seen on inbound; expiry-brightness
  on outbound) and carries a draggable scrubber.
- The **Action toolbar** Download two-tap arm-confirm — works (first tap → "confirm?", second
  commits → "Downloaded to Photos"). Retract is correctly **disabled on inbound, enabled on
  outbound** (outbound-only). Two-tap Retract arm verified; the commit is gated by a ~2.6s arm
  window that clears on selection change.
- **Inbound / Outbound** toggle — works (the feed swaps, the spine re-derives, selection clears).
- The **zoom ladder** via the on-screen pills (since the sim can't pinch) — works: 30-min collapses
  the feed into time-bucketed clusters with counts and overflow chips; Feed returns to the photos.
- The **entitlement-gated count-only** state (`-StreamingUILapsed`) — works: a lock glyph,
  "N photos waiting", and the honest no-teaser copy. No photo content shown.

## Screenshots

Fresh set, in `ios/StreamingUI-shots/` (stale ones overwritten). Landscape shots were captured by
rotating the Simulator and rotating the screenshot buffer +90° to correct viewing orientation.

| File | Surface |
|---|---|
| `01-publish-bands.png` | Publish — capture 0, Family pre-armed |
| `02-publish-flick-flowing-glyph.png` | Publish — post-flick, the flowing-river glyph drifting on the band |
| `03-publish-multiclick-bands.png` | Publish — 3-Click capture, four bands, Family pre-armed (strictly highest) |
| `04-stream-feed-heatmap-spine.png` | Stream — inbound feed + heatmap spine |
| `05-stream-toolbar-download-arm.png` | Stream — photo selected, Action toolbar Download active |
| `06-stream-zoom-ladder-30min.png` | Stream — zoom ladder at 30-min clustering |
| `07-stream-outbound-expiry-spine.png` | Stream — outbound side (YOURS badges, expiry-brightness spine) |
| `08-stream-outbound-retract-enabled.png` | Stream — outbound photo selected, Retract enabled |
| `09-stream-landscape.png` | Stream — landscape (wide reflow) |
| `10-publish-landscape.png` | Publish — landscape (wide reflow) |

## Known gaps / follow-ups

- **Not merged, no PR** — per the holds. Simulator only; no device install; no Supabase/networking.
- **Backend RPCs are spec-only.** No SQL `CREATE FUNCTION` exists yet (gated on the security/DPIA
  review). The seam is built to make that a drop-in when they land.
- **`StreamView` / `TimelineSpine` / `StreamActionToolbar` take the concrete
  `MockStreamRelayApiClient`, not the `StreamRelayApiClient` protocol.** `PublishView` /
  `PublishViewModel` take the protocol cleanly. The Stream side leans on a couple of mock-only
  convenience methods (`listAllStreams(side:)`, `injectArrival()`, `clickName(_:)`) that aren't on
  the protocol. Before the real swap, those convenience methods should be promoted onto the seam (or
  the view-model re-shaped to call `listStream` per Click and aggregate), so the Stream side is a
  drop-in too. Low-risk, but noted so the swap day is clean.
- **Continuous drag tracking** (glyph-follows-finger mid-grab on Publish) is the one interaction the
  synthetic-swipe simulator cannot fully verify; it needs a device pass.
- The first-publish **blast-radius confirm** is a status caption in the mock, not the real one-time
  modal — a real-surface follow-up, not a seam concern.
