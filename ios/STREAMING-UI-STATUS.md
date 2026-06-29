# myClick Streaming — UI ↔ live-staging integration status

## Table of contents

1. [What this is](#what-this-is)
2. [Build + run state](#build--run-state)
3. [What is wired LIVE vs MOCK vs STUBBED](#what-is-wired-live-vs-mock-vs-stubbed)
4. [The toggle and launch arguments](#the-toggle-and-launch-arguments)
5. [RPC / edge-function mapping (verified against staging)](#rpc--edge-function-mapping-verified-against-staging)
6. [What was proven against staging — and what could not be](#what-was-proven-against-staging--and-what-could-not-be)
7. [The one real bug fixed](#the-one-real-bug-fixed)
8. [Staging demo data (labelled + cleanup)](#staging-demo-data-labelled--cleanup)
9. [Screenshots](#screenshots)
10. [The remaining piece — the device-side crypto pipeline](#the-remaining-piece--the-device-side-crypto-pipeline)
11. [Final commit SHA](#final-commit-sha)

---

## What this is

The **production** SwiftUI for the two myClick Streaming surfaces (Publish / Light Table and
Stream / receive), wired to a **swappable relay seam** (`StreamRelayApiClient`) with two conforming
clients:

- `MockStreamRelayApiClient` — in-memory, no networking, no crypto. **The default.**
- `SupabaseStreamRelayApiClient` — the **LIVE** client: it calls the deployed Family-9 streaming
  RPCs and the `stream-blob-url` edge function on the Supabase **staging** branch
  (`gjwsgizrruxhviuffhqj`), reusing the app's existing `Backend.client` / `Backend.auth` plumbing.
  Selected at runtime by the `-StreamingLive` launch arg. The control plane is real; the byte/crypto
  plane is honestly stubbed.

Everything lives under `ios/MyClick/StreamingUI/`. It is reached only through a `#if DEBUG` +
launch-arg dev rig (`StreamingUIRig`), exactly like every other rig in `MyClickApp.rootView`.

## Build + run state

**Builds clean, runs clean** on the iPhone 17 Pro simulator (iOS 26.5), `MyClick` scheme, Debug
(dev flavour `camera.myclick.ios.dev`, which points at the staging backend). `xcodegen generate`
then a **clean** `build_sim` → SUCCEEDED, zero errors; the only warnings are pre-existing
camera/ModeB/roster ones untouched by this branch. Both the mock and live paths launch and render.

> Build gotcha encountered: an *incremental* rebuild after editing the rig did not relink the app's
> `MyClick.debug.dylib` into the install, so the rig silently fell through to the camera scene. A
> **clean** build fixed it. If the StreamingUI rig ever stops routing, clean-build before debugging.

## What is wired LIVE vs MOCK vs STUBBED

| Layer | State | Detail |
|---|---|---|
| **Control plane** (publish / retract / list / withdraw / scope / subscription / consent) | **LIVE** | Every protocol method maps to its deployed staging RPC, arg-for-arg. The five-clause delivery gate, CAS versions, idempotency, withdrawal — all real server-side logic — run end-to-end. |
| **Byte fetch** (`stream-blob-url` edge function) | **LIVE authz, STUBBED bytes** | The edge function's five-clause authorization runs for real (pass → reaches signing; deny → 403). The signed-URL *mint* needs a real ciphertext object, which the stubbed byte plane never uploads, so it 500s "Object not found" — the honest signal that no bytes exist yet. |
| **Crypto** (seal/upload on publish, unwrap/decrypt on receive) | **STUBBED** | On publish we send METADATA only: a placeholder `storage_path`, a well-formed placeholder wrapped-blob-key + face-regions ciphertext (base64 of zero bytes, so `decode(…,'base64')` succeeds and the gate runs), and the REAL subject person ids + current group-key-version id. No photo is sealed or uploaded. On receive we render the labelled "Encrypted — decryption pending the crypto pipeline" placeholder. We never fake a decrypted image. |
| **Default path** | **MOCK** | Unchanged. Mock vends the seeded Family/Class 3B/Swim Squad world, synthetic scenes, the `+` arrival button, and the five-clause gate's *shape* in memory. Screenshot-verified intact. |

bytea params cross the wire as **base64 TEXT** (the `put_content_key_wraps` pattern); the RPCs
`decode(…,'base64')` them. We never send a raw bytea param (the double-encode trap).

## The toggle and launch arguments

- `-StreamingUI` / `-StreamingUIPublish` / `-StreamingUIStream` — chooser / deep-launch Publish /
  deep-launch Stream (the rig gate; same as the mock path).
- `-StreamingUILapsed` — mock-only lapsed (count-only entitlement) state.
- **`-StreamingLive`** — swap the Mock for the LIVE Supabase staging client. **Default is the Mock.**
- The live path also takes a real seeded scenario (no ids hardcoded in the binary):
  - `-StreamingLiveEmail <email>` `-StreamingLivePassword <pass>` — sign the app's session in as the
    demo account via the real `AuthService.signInPassword` (signs out any other session first so the
    RPCs deterministically carry the demo's `auth.uid()`).
  - `-StreamingLiveClickID <uuid>` `-StreamingLiveClickName <text>` — the `__ui_demo__` Click (name
    resolved on-device; the relay never sees it).
  - `-StreamingLivePersonID <uuid>` — a subject the demo account guards (drives the `scope='mine'` gate).
  - `-StreamingLiveGroupKeyVersionID <uuid>` — the Click's current `group_key_version.id` (the publish
    gate's `expected_group_key_version_id`).

## RPC / edge-function mapping (verified against staging)

Read off the deployed `pg_proc` signatures on `gjwsgizrruxhviuffhqj` and matched arg-for-arg:

| Swift method | Deployed RPC / edge fn | Notes |
|---|---|---|
| `publishStreamBlob` | `publish_stream_blob(p_click_id, p_expected_group_key_version_id, p_storage_path, p_wrapped_blob_key_b64, p_face_regions_ciphertext_b64, p_subject_person_ids[], p_publish_batch_id) → uuid` | scalar return; real subjects + gkv, stub bytes. |
| `retractStreamBlob` / `adminRetractStreamBlob` | `(admin_)retract_stream_blob(p_blob_id, p_expected_version) → void` | CAS on `expected_version`. |
| `republishStreamBlob` | `republish_stream_blob(p_old_blob_id, p_storage_path, p_wrapped_blob_key_b64, p_face_regions_ciphertext_b64, p_subject_person_ids[], p_expected_version) → uuid` | |
| `listStream` / `listAllStreams` | `list_stream(p_click_id) → TABLE(entitled, deliverable_count, blobs jsonb)` | **single-row TABLE → PostgREST returns a one-element ARRAY** (see the bug fix below). `side` resolved client-side: `uploaded_by == me` → outbound. |
| `fetchStreamBlobCiphertext` | edge `stream-blob-url { blob_id, path:"deliver" }` | wraps `fetch_stream_blob_ciphertext`; signed-URL mint. |
| `fetchForReblur` | edge `stream-blob-url { blob_id, path:"reblur" }` | wraps `fetch_for_reblur`; entitlement-exempt. |
| `setDistribution` | `set_distribution(p_person_id, p_click_id, p_distribute) → void` | |
| `withdrawDistribution` | `withdraw_distribution(p_person_id, p_click_id) → integer` (new epoch) | |
| `setReceiveScope` | `set_receive_scope(p_click_id, p_scope receive_scope) → void` | enum labels `{off,mine,all}` match the Swift `ReceiveScope` raw values exactly. |
| `syncStreamSubscription` | `sync_stream_subscription(p_provider subscription_provider, p_external_ref, p_tier, p_renews_at, p_trial_ends_at) → void` | `subscription_provider` enum is `{apple_iap,web,invoice}` — the caller passes one of those. |

`subscribedClicks()` / `lightTableCaptures()` are **not** relay RPCs (on-device roster + pocket);
on the live path they're vended from the launch-arg-supplied world. There is no `seen` RPC — read
state is local-only (`ReadStateStore`).

## What was proven against staging — and what could not be

Proven against the live staging branch under a seeded, labelled `__ui_demo__` account's **real
`auth.uid()`** — via both a direct authenticated REST round-trip (real JWT from the GoTrue password
grant) AND from the **app running on the simulator**:

- ✅ **publish** — `publish_stream_blob` lands a real `stream_blob` row (stub key/face-regions decode
  server-side; real subject id + current gkv → the gate runs). Proven via REST and SQL.
- ✅ **list (deliverable)** — `list_stream` returns `entitled=true, deliverable_count=1`, the blob in
  the JSONB array. The wire shape is a **JSON array** (confirmed), `uploaded_by==me` → outbound.
- ✅ **withdraw flips listed → denied** — `withdraw_distribution` advances the epoch + inserts the
  revocation; the next `list_stream` returns `deliverable_count=0, blobs=[]`. The **real
  standing-withdrawal gate clause** denies the blob. Proven via REST.
- ✅ **edge-function authz** — `stream-blob-url` (deliver) pre-withdraw PASSES authz (reaches the
  signing step); post-withdraw returns **403 `not_authorized` "blob not deliverable (scope/withdrawal)"**.
  Proves the edge authz leg and the client's 403 mapping.
- ✅ **the live toggle + app round-trip on the sim** — `-StreamingLive` swaps the seam (pill reads the
  live Click name; the Mock-only `+` button disappears; a new `auth.sessions` row appears at launch).
  The Outbound feed renders the live blob via `list_stream` with the honest "Encrypted" placeholder,
  the YOURS badge, and a timestamp parsed from the live `+00:00` fractional-seconds `uploaded_at`.
  A `withdraw_distribution` then empties that feed on reload — the live gate reflected in the app's UI.

Could **not** be fully exercised (and why):
- ❌ **a real signed-URL byte download** — the `stream-blobs` bucket has 0 objects (byte plane stubbed),
  so the edge function's signed-URL mint 500s "Object not found" on a deliverable blob. This is the
  expected stub boundary, not a contract gap: authz passes, only the (non-existent) ciphertext can't
  be signed. Wiring real bytes is the crypto pipeline.
- ❌ **GoTrue password sign-in needed a one-time fix** — a manually-inserted `auth.users` row must have
  its token columns normalised to `''` (not NULL) or the password grant returns "Database error
  querying schema". The seed script does this; noted for anyone re-seeding.

## The one real bug fixed

`list_stream` is a single-row `RETURNS TABLE(...)` RPC. **PostgREST serialises a `RETURNS TABLE`
result as a JSON array**, even for one row (the app-wide `callTable` convention in `ApiClient` —
e.g. `peek_invite`, `list_pending_members` — all decode `[Row]` then `.first`). The WIP live client
decoded `list_stream` into a **single** `ListStreamRow`, which would fail against the real wire shape.
Fixed to decode `[ListStreamRow]` and take `.first` (fail-loud on an empty array). Confirmed against
staging: PostgREST returned `[{entitled, deliverable_count, blobs}]`.

## Staging demo data (labelled + cleanup)

Everything seeded carries the `dde0…` id prefix and the `__ui_demo__` name marker. The seed +
commented teardown live in `ios/streaming-ui-staging-demo.sql`. The scenario was left at a **clean
baseline** after verification (1 live deliverable blob, 0 revocations, epoch 0) — coherent and
clearly labelled, trivially removable. **Production (`wmfunnzchykqkkeuqmev`) was never touched.**

## Screenshots

In `ios/StreamingUI-shots/`. The `01`–`10` set is the original mock-path set (both surfaces, both
orientations). New for the live integration:

| File | Path | What it shows |
|---|---|---|
| `11-stream-mock-path-intact.png` | MOCK | The default mock Stream still renders (Family/Class 3B/Swim Squad, `+` button, synthetic scenes) — the mock path is unchanged. |
| `12-stream-LIVE-outbound-encrypted.png` | LIVE | The live blob via `list_stream` against staging: the "Encrypted — decryption pending the crypto pipeline" placeholder, the YOURS badge, the live `__ui_demo__ Click` label + parsed timestamp. |
| `13-stream-LIVE-outbound-after-withdraw-empty.png` | LIVE | The same Outbound feed AFTER `withdraw_distribution` — empty, because the real server gate flipped the blob to denied. |

## The remaining piece — the device-side crypto pipeline

The control plane is real and proven. What's left to make this a shippable product surface is the
**device-side crypto pipeline** (protocol-gated, PROTOCOL.md §11): on publish, sealing the obscured
photo + wrapping the per-blob key under the Click group key and uploading the ciphertext to the
`stream-blobs` bucket; on receive, unwrapping the group-key-sealed per-blob key and decrypting the
fetched ciphertext for display. That replaces the three stubbed pieces — the placeholder
`storage_path`/`wrapped_blob_key`/`face_regions_ciphertext` on publish, and the "Encrypted"
placeholder on receive. No control-plane or view changes are needed when it lands.

## Final commit SHA

`ad8f2aaff92039719a11a6dd0ab13984f2c6e4cf` (this doc) on `feat/streaming-ui`. The live integration
landed across: `63520a8` (clean-build verified), `93d76c5` (list_stream array-decode fix + control-
plane verification), `2f4c06c` (live sim round-trip + rig determinism), `ad8f2aa` (this doc + demo
SQL). Not merged, no PR (per the holds). Simulator only; staging backend only.
