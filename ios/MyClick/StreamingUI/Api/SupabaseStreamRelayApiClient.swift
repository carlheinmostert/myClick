import Foundation
import NotificationCryptoKit
import Supabase
import CryptoKit
import os

// MARK: - SupabaseStreamRelayApiClient — the LIVE relay client (control plane + REAL device-side crypto)
//
// Conforms to `StreamRelayApiClient` by calling the DEPLOYED Family-9 streaming RPCs and the
// `stream-blob-url` edge function on the Supabase STAGING branch (gjwsgizrruxhviuffhqj), reusing the
// app's existing Supabase client / auth session / RPC plumbing (`Backend.client`, `Backend.auth`).
// It is selected at the rig's composition root by the `-StreamingLive` launch arg; the default stays
// the in-memory Mock, so nothing else changes.
//
// As of the device-crypto pipeline (PROTOCOL.md §11.3), the BYTE plane is REAL when the live client is
// constructed with its crypto dependencies (a `CryptoCore` + an `EncryptedPocketStore` + a
// `captureToPocketID` resolver + a `distributeByPerson` provider): on publish it builds the per-Click
// shared copy, seals it with `StreamCrypto`, requests a signed upload slot from the edge fn's
// `path:"upload"`, uploads the ciphertext to the private `stream-blobs` bucket, then calls
// `publish_stream_blob` with the REAL storage path + wraps; on receive it downloads the ciphertext from
// the deliver signed URL and `StreamCrypto.open`s it to a UIImage. When those deps are ABSENT (the
// no-real-scenario rig fallback) it falls back to the legacy metadata-only stub so the control-plane gate
// can still be exercised — that fallback is clearly logged, never silent.
//
// WHAT IS LIVE (the CONTROL plane):
//   - Every protocol method maps to its deployed RPC, arg-for-arg with the signatures read off staging:
//       publishStreamBlob          → publish_stream_blob(p_click_id, p_expected_group_key_version_id,
//                                       p_storage_path, p_wrapped_blob_key_b64,
//                                       p_face_regions_ciphertext_b64, p_subject_person_ids[],
//                                       p_publish_batch_id) -> uuid
//       retractStreamBlob          → retract_stream_blob(p_blob_id, p_expected_version)
//       adminRetractStreamBlob     → admin_retract_stream_blob(p_blob_id, p_expected_version)
//       republishStreamBlob        → republish_stream_blob(p_old_blob_id, p_storage_path,
//                                       p_wrapped_blob_key_b64, p_face_regions_ciphertext_b64,
//                                       p_subject_person_ids[], p_expected_version) -> uuid
//       listStream / listAllStreams→ list_stream(p_click_id) -> (entitled, deliverable_count, blobs jsonb)
//       fetchStreamBlobCiphertext  → edge fn stream-blob-url { blob_id, path:"deliver" }
//       fetchForReblur             → edge fn stream-blob-url { blob_id, path:"reblur" }
//       setDistribution            → set_distribution(p_person_id, p_click_id, p_distribute)
//       withdrawDistribution       → withdraw_distribution(p_person_id, p_click_id) -> int (new epoch)
//       setReceiveScope            → set_receive_scope(p_click_id, p_scope)
//       syncStreamSubscription     → sync_stream_subscription(p_provider, p_external_ref, p_tier,
//                                       p_renews_at, p_trial_ends_at)
//   - The five-clause delivery gate, CAS versions, idempotency, withdrawal — all the REAL server-side
//     logic — are exercised end-to-end through these calls.
//   - bytea params cross as base64 TEXT (the `put_content_key_wraps` pattern): the RPC `decode(…,'base64')`s
//     them server-side. We never send a raw bytea param (the double-encode trap).
//
// WHAT IS STUBBED (the BYTE / CRYPTO plane) — THE NEXT PROTOCOL-GATED PIECE, OUT OF SCOPE HERE:
//   - On PUBLISH we do NOT encrypt the photo. We send blob METADATA only: a placeholder `storage_path`,
//     a PLACEHOLDER wrapped blob key (`kStubWrappedBlobKeyB64`), a placeholder face-regions ciphertext,
//     and the real subject person ids + the current group-key-version id — so the gate / consent /
//     withdrawal logic runs for real. No bytes are uploaded to the `stream-blobs` bucket.
//   - On RECEIVE we DO call the edge function and obtain the real signed URL + wrapped key, but we do
//     NOT decrypt. The view renders a clearly-labelled "encrypted — decryption pending the crypto
//     pipeline" placeholder. We never fake a decrypted image.
//   - `expected_group_key_version_id` is resolved by reading the Click's current group-key version via
//     the existing key-distribution read path; the actual per-blob key wrap under that version is the
//     crypto pipeline's job and is stubbed.
//
// The remaining piece to make this a real product surface is the DEVICE-SIDE CRYPTO PIPELINE: sealing
// the photo + wrapping the per-blob key under the Click group key on publish, and unwrapping +
// decrypting on receive. That is protocol-gated (PROTOCOL.md §11) and explicitly NOT built here.

/// The opened media the off-main receive decrypt yields — either a FLAT still/video (JPEG or video-component
/// bytes in one slot, unchanged from the pre-Live path) or a §11.2.3 LIVE pair (both obscured halves + the
/// pairing facts). Sendable so it crosses the `Task.detached` boundary back to the `@MainActor` client.
private enum OpenedStreamMedia: Sendable {
    case flat(jpeg: Data, provenanceToken: String?)
    case live(stillJPEG: Data, movie: Data, contentIdentifier: UUID,
              stillImageTimescale: UInt32, stillImageTimeValue: UInt64, provenanceToken: String?)
}

@MainActor
final class SupabaseStreamRelayApiClient: StreamRelayApiClient {

    private let client: SupabaseClient
    private let auth: AuthService
    /// On-device roster of the Clicks this account streams to/from. Injected so the live client can
    /// resolve Click facets (name, TTL, asymmetric, staff) WITHOUT the relay ever seeing a name — the
    /// relay is blind. The rig passes the same world the Mock vends, scoped to the live test account.
    /// The Clicks this client reads/publishes against. SEEDED from the rig config (mock/launch-args), then —
    /// in the live, account-driven path — REPLACED by the account's REAL streaming-enabled Clicks on the first
    /// `subscribedClicks()` (so `listAllStreams`/`ttlDays` follow the real world, not the seed). `var` for that
    /// one in-place swap.
    private var clickWorld: [StreamClick]
    /// The capture pocket the Light Table publishes from (local, ADR-0006). Injected for the same reason.
    private let captureWorld: [StreamCapture]
    /// Resolver for a Click's CURRENT group-key-version id (the publish gate's `expected_*` arg). The
    /// real app reads this from the family-6 key layer; the rig injects a resolver so this file stays
    /// crypto-free. Returns `nil` when unknown (publish then fails loud, never silently wrong-keyed).
    private let currentGroupKeyVersionID: (ClickID) async -> UUID?

    // MARK: Device-crypto dependencies (PROTOCOL.md §11.3). When ALL are present the byte plane is REAL;
    // when any is nil the client falls back to the metadata-only stub (logged loudly), so the
    // control-plane gate can still be exercised against a rig that didn't supply a real photo source.

    /// The bootstrapped crypto core (`Backend.crypto`) — the held group-key source for seal/open.
    private let crypto: CryptoCore?
    /// The Light Table pocket store — the source of a reviewed capture's obscured bytes + face set.
    private let pocket: EncryptedPocketStore?
    /// Resolve a StreamCapture (the publish UI's model) to a REAL pocket record id whose bytes can be
    /// sealed. `nil` for a demo-only capture with no backing pocket item.
    private let captureToPocketID: (CaptureID) -> UUID?
    /// A FRESH read of per-person distribution consent for a Click (PROTOCOL.md §11.16). FAIL-CLOSED: a
    /// person id absent from the returned map is treated as sharing-OFF (blurred). The rig supplies the
    /// demo's explicitly-cleared set; the real app must back this with an authoritative distribution read.
    private let distributeByPerson: (ClickID) async -> [PersonID: Bool]

    /// The deployment world resolver (AN6, PROTOCOL.md §2.1 / §11.2.1, ADR-0051). Every seal and every
    /// envelope open binds the world this vends via `streamWorldID()` — the outer `AAD_base` field and every
    /// HKDF salt. Injected (never a hardcoded constant) so staging binds its 0091-resolved world; a Release
    /// build ignores it and binds the legacy `productionFallbackWorldID` (see `streamWorldID()`).
    private let worldResolver: WorldResolver

    /// blob id → its Click id, learned from `listStream` (the deliver edge fn doesn't echo the Click, but
    /// the receiver listed the blob under a known Click). The receive decrypt needs the Click to pick the
    /// group key. Populated on every `listStream`; a fetch for an unlisted blob falls back to the stub path.
    private var blobClickID: [BlobID: ClickID] = [:]

    /// The seal/open primitive (pure; no networking — this file owns the upload/download).
    private let streamCrypto = StreamCrypto()
    /// The per-Click shared-copy masker (blurs sharing-off subjects via the app's existing obscurer).
    private let sharedCopy = StreamSharedCopy()

    private static let log = Logger(subsystem: "camera.myclick", category: "stream-relay")

    /// A clearly-fake placeholder wrapped blob key (base64). It is NOT a real key — used ONLY on the
    /// no-crypto-deps fallback path so the RPC's `decode(…,'base64')` succeeds and the metadata row lands,
    /// exercising the gate. 32 zero bytes. The real path sends `StreamCrypto`'s genuine wrap.
    nonisolated static let kStubWrappedBlobKeyB64 = Data(repeating: 0, count: 32).base64EncodedString()
    /// A clearly-fake placeholder face-regions ciphertext (base64). Same rationale.
    nonisolated static let kStubFaceRegionsB64 = Data(repeating: 0, count: 16).base64EncodedString()

    init(client: SupabaseClient = Backend.client,
         auth: AuthService = Backend.auth,
         clickWorld: [StreamClick],
         captureWorld: [StreamCapture],
         currentGroupKeyVersionID: @escaping (ClickID) async -> UUID?,
         crypto: CryptoCore? = nil,
         pocket: EncryptedPocketStore? = nil,
         captureToPocketID: @escaping (CaptureID) -> UUID? = { _ in nil },
         distributeByPerson: @escaping (ClickID) async -> [PersonID: Bool] = { _ in [:] },
         worldResolver: WorldResolver = Backend.worldResolver) {
        self.client = client
        self.auth = auth
        self.clickWorld = clickWorld
        self.captureWorld = captureWorld
        self.currentGroupKeyVersionID = currentGroupKeyVersionID
        self.crypto = crypto
        self.pocket = pocket
        self.captureToPocketID = captureToPocketID
        self.distributeByPerson = distributeByPerson
        self.worldResolver = worldResolver
    }

    /// The `world_id` every seal and every envelope open in this client binds (AN6, PROTOCOL.md §2.1 /
    /// §11.2.1, ADR-0051). Async and **resolve-on-demand**: both callers (the seal main path and the receive
    /// open) are already async boundaries, so this awaits a resolve when the world has not been pinned yet
    /// rather than failing loud on a launch seam that simply had not fired.
    ///
    /// **STAGING (Debug / `MYCLICK_STAGING`):** `worldResolver.ensureResolved()` — the resolver-pinned
    /// deployment world (migration 0091's `get_world_id`), pinned NOW (with transient-failure retry) if the
    /// best-effort launch resolve had not landed. This is the fix for the fresh-install publish regression: a
    /// client that reached the seal before `resolveDeploymentWorldIfStaging()` completed used to throw
    /// `WorldError.notResolved`. It still fails loud — no world, no cryptography — but ONLY when the world
    /// genuinely cannot be obtained (real network/RPC/unbootstrapped-DB failure), never merely because a
    /// launch task had not run. A resolved-but-DIFFERENT served world is still refused (`WorldError.changed`),
    /// never silently re-pinned, so cross-world safety is unchanged.
    ///
    /// **PRODUCTION (Release):** the legacy `StreamEnvelopeCrypto.productionFallbackWorldID`. This is the
    /// prod GUARDRAIL: production has no `world` row yet (migration 0091 unapplied there), so `get_world_id`
    /// raises and a resolve could never succeed — which would make ALL Stream crypto fail loud on the live
    /// backend the instant this shipped. Binding the constant on Release keeps a production build
    /// byte-identical to every prior build (and prod carries no Stream data anyway), until production
    /// performs its own deliberate §11.2.1 break (apply 0091, wipe, version floor). The `#if` — not a
    /// runtime `SupabaseConfig.isStagingBranch` check — is deliberate: the fallback must be compiled OUT of
    /// staging so a staging build can never silently bind the dead constant, and NO resolve is ever attempted
    /// on Release.
    ///
    /// The rule itself lives in `StreamCryptoWorld` (Crypto/World.swift) rather than here, because the poke
    /// prefetch and the NSE key-cache write must bind the SAME value this seal does or their opens fail
    /// `worldMismatch`; one home is what stops them drifting.
    private func streamWorldID() async throws -> UUID {
        try await StreamCryptoWorld.resolved(worldResolver)
    }

    /// True when the client has everything it needs to run the REAL byte plane for a given capture: a
    /// crypto core, a pocket store, and a resolvable pocket id for that capture. When false, the publish
    /// falls back to the metadata-only stub (logged) so the control-plane gate still runs.
    private func realCryptoReady(for captureID: CaptureID) -> (crypto: CryptoCore, pocket: EncryptedPocketStore, pocketID: UUID)? {
        guard let crypto, let pocket, let pocketID = captureToPocketID(captureID) else { return nil }
        return (crypto, pocket, pocketID)
    }

    private func myAccountID() async throws -> UUID {
        // The dev rig signs the demo account in on a sibling `.task`, which can land AFTER the first
        // `load()`. Briefly wait for the session rather than racing it to an empty feed. In production
        // the session is already present (the user is signed in before reaching the Stream), so this
        // resolves on the first probe.
        for _ in 0..<20 {
            if let id = await auth.currentAccountID() { return id }
            try? await Task.sleep(nanoseconds: 250_000_000) // 250ms × 20 = up to 5s
        }
        throw StreamRelayError.notAMember
    }

    private func ttlDays(for click: ClickID) -> Int {
        clickWorld.first { $0.id == click }?.streamTTLDays ?? 30
    }

    // MARK: Read-side scaffolding (resolved on-device; not relay RPCs)

    public func subscribedClicks() async throws -> [StreamClick] {
        // ACCOUNT-DRIVEN (live): the REAL streaming-enabled Clicks this account is a member of, sourced from
        // `list_my_clicks` (migration 0016 + the `streaming_enabled` / `stream_ttl_days` columns from 0052) and
        // names decrypted ON-DEVICE with the held group key (the relay never returns a readable name). This
        // replaces the launch-arg/mock `clickWorld` seed so the ring's Stream shows the user's real received
        // photos — `listStream` then gates entitlement server-side per Click. The result is cached into
        // `clickWorld` so `listAllStreams` + `ttlDays` follow the same real world.
        //
        // The fallback (no crypto — the camera-less mock world) keeps returning the seeded `clickWorld`, so the
        // dev chooser / sim rigs are unchanged.
        guard let crypto else { return clickWorld }
        let rows = try await Backend.api.listMyClicks()
        var out: [StreamClick] = []
        for row in rows where row.streamingEnabled {
            // The SERVER-VISIBLE name first when the Click has one (migration 0134): ADR-0063 §3.6
            // resolves the sealed and readable names by PRECEDENCE — where a readable name exists it
            // IS the Click's name, on every surface, and this is one of the surfaces. Otherwise
            // decrypt on-device (the exact pattern the Clicks list uses); then fall back to the
            // member-only legacy plaintext, then to an id stub — never a blank.
            let name: String
            if row.nameServerVisibleIsSet,
               let published = row.nameServerVisible?.trimmingCharacters(in: .whitespacesAndNewlines),
               !published.isEmpty {
                name = published
            } else {
                let bytes = row.nameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
                let decrypted = try? await crypto.openClickName(bytes, forClick: row.clickID)
                name = decrypted ?? row.namePlaintextForBackfill ?? String(row.clickID.uuidString.prefix(8))
            }
            out.append(StreamClick(id: row.clickID,
                                   name: name,
                                   streamingEnabled: true,
                                   streamTTLDays: row.streamTtlDays,
                                   // Receive-side defaults; the asymmetric/staff flags only gate the publish
                                   // "Everything" scope, wired with the publish side in a follow-up.
                                   isAsymmetric: false,
                                   viewerIsStaff: row.isAdmin || row.canCapture))
        }
        clickWorld = out
        return out
    }
    public func lightTableCaptures() async throws -> [StreamCapture] { captureWorld }

    // MARK: Publish — publish_stream_blob

    public func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                                  onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        // The subjects FOR THE CLICK BEING PUBLISHED INTO — the recognised, sharing-on (kept-clear) people of
        // this capture in `click` (per-Click because distribution is per-Click). These become the relay's
        // `p_subject_person_ids`, which the `receive_scope='mine'` gate (`_stream_blob_deliverable_to`) reads to
        // route the blob to members who guardian one of its subjects. Empty when the capture has no kept-clear
        // subject in this Click — the blob still lands (visible to `.all` members), it just reaches no
        // 'mine'-scope member, which is correct (there's no own-child subject to match).
        let subjects = capture.subjectPersonIDs(in: click)

        // The byte-carrying args: a REAL seal+upload when crypto deps are present, else the metadata-only
        // stub (logged) so the control-plane gate can still run. Either way the gate's `expected_*` arg is
        // the group-key version the wrap was made under.
        let bytes: (storagePath: String, wrappedBlobKeyB64: String, faceRegionsCiphertextB64: String, groupKeyVersionID: UUID, sizeBytes: Int)

        if let ready = realCryptoReady(for: capture.id) {
            // REAL byte plane: the upload reports genuine bytes-on-the-wire to `onProgress` via a URLSession
            // upload task (didSendBodyData). Progress only reaches ~1.0 as the last byte is sent; the caller
            // departs the glyph (server ack) when THIS method returns (the publish RPC after the upload).
            bytes = try await sealAndUpload(pocketID: ready.pocketID, into: click,
                                            crypto: ready.crypto, pocket: ready.pocket,
                                            trimVideoToDistributionCap: capture.trimToDistributionCap,
                                            onProgress: onProgress)
        } else {
            // FALLBACK (no real photo source supplied): metadata-only stub. The `expected_*` arg still
            // needs the current group-key version; without one we fail loud (never publish wrong-keyed).
            guard let gkv = await currentGroupKeyVersionID(click) else {
                throw StreamRelayError.groupKeyUnavailable
            }
            Self.log.notice("publishStreamBlob: crypto deps absent for capture \(capture.id, privacy: .public) — METADATA-ONLY STUB (no bytes uploaded)")
            // No real upload happens on the stub path, so there are no real bytes to report. Drive the
            // progress straight to full so the caller's glyph completes its travel and departs on the RPC
            // ack — honest: the stub has nothing on the wire to pace against, and the row still lands.
            onProgress?(1)
            bytes = (storagePath: "stub/\(click.uuidString)/\(capture.id.uuidString).enc",
                     wrappedBlobKeyB64: Self.kStubWrappedBlobKeyB64,
                     faceRegionsCiphertextB64: Self.kStubFaceRegionsB64,
                     groupKeyVersionID: gkv,
                     sizeBytes: 0)
        }

        let params = PublishStreamBlobParams(
            clickID: click,
            expectedGroupKeyVersionID: bytes.groupKeyVersionID,
            storagePath: bytes.storagePath,
            wrappedBlobKeyB64: bytes.wrappedBlobKeyB64,
            faceRegionsCiphertextB64: bytes.faceRegionsCiphertextB64,
            subjectPersonIDs: subjects,
            publishBatchID: publishBatchID,
            sizeBytes: bytes.sizeBytes
        )
        let newID: UUID = try await rpcReturning("publish_stream_blob", params, mapping: publishErrorMap)
        let now = Date()
        let expires = now.addingTimeInterval(Double(ttlDays(for: click)) * 86400)
        return PublishedBlob(id: newID, clickID: click, captureID: capture.id,
                             uploadedAt: now, expiresAt: expires, version: 0)
    }

    /// The REAL publish byte path (PROTOCOL.md §11.3): decrypt the reviewed pocket copy → build the
    /// per-Click shared copy (sharing-off children blurred, fail-closed) → seal under a fresh per-blob key
    /// wrapped to the Click group key → request a signed upload slot from the edge fn (`path:"upload"`) →
    /// upload the ciphertext to the private `stream-blobs` bucket → return the storage path + wraps + the
    /// group-key version id for the publish RPC. FAIL-LOUD at every step (no silent fallback to the stub
    /// once we are on the real path — that would publish wrong/absent bytes).
    private func sealAndUpload(pocketID: UUID, into click: ClickID,
                               crypto: CryptoCore, pocket: EncryptedPocketStore,
                               trimVideoToDistributionCap: Bool = false,
                               onProgress: (@Sendable (Double) -> Void)? = nil)
        async throws -> (storagePath: String, wrappedBlobKeyB64: String, faceRegionsCiphertextB64: String, groupKeyVersionID: UUID, sizeBytes: Int) {
        // THREADING (build 897). The seal path used to run ALL of its CPU work INLINE on the @MainActor
        // (this client is @MainActor): decrypt the reviewed pocket copy, blur sharing-off subjects + RE-ENCODE
        // the multi-MB JPEG, and AES-GCM encrypt that JPEG. On a real publish that froze the UI (the Matrix
        // flow + the glyph stopped) for the whole seal, only resuming once the off-main URLSession upload
        // began. Fix: keep ONLY the Enclave-touching group-key recovery + the async distribution read on the
        // main path, and run the heavy decrypt + blur/encode + bulk symmetric seal in a DETACHED task off the
        // main actor. The output is byte-identical (same fresh per-blob key, same BlobCrypto calls); only the
        // thread changes. Marshalling back to UI/@Published is unaffected — this method returns its plain
        // result and the caller (LightTablePublishModel, @MainActor) hops back for the UI updates.

        // (a) ENCLAVE STEP — on the main path. Recover the Click's current group key; this is the only step
        //     that may touch the Secure Enclave / keychain (CryptoCore owns that). Fail loud if we hold none.
        guard let gkv = try await crypto.heldGroupKeyVersion(forClick: click) else {
            throw StreamRelayError.groupKeyUnavailable   // hold no group key — not a rotation; fail loud
        }
        let groupKey = gkv.key.symmetricKey
        let groupKeyVersionID = gkv.versionID
        let publisherAccountID = try await myAccountID()
        let publisherDeviceID = StreamEnvelopeCrypto.deviceID(
            fromIdentityPublicKey: try crypto.ownIdentityPublicKey().x963Representation)
        let ttl = ttlDays(for: click)
        let rootExpiresAt = UInt64(Date().addingTimeInterval(Double(ttl) * 86400).timeIntervalSince1970)
        // AN6 (§2.1 / §11.2.1, ADR-0051): the deployment world every PublicationContext below binds — the
        // outer `AAD_base` field and every HKDF salt. Resolved ON DEMAND on the MAIN path (staging awaits
        // `WorldResolver.ensureResolved()`, pinning now if the best-effort launch resolve had not landed), so
        // a fresh install that publishes immediately no longer aborts on `WorldError.notResolved`; it fails
        // loud only when the world genuinely cannot be obtained. Captured into the detached seal as a plain
        // Sendable UUID. This is the repoint off the retired hardcoded constant.
        let streamWorld = try await streamWorldID()

        // The accountable PHOTOGRAPHER's account email (ADR-0040 §2.4), resolved at the seal boundary — the
        // pocket record stores no PII at rest, so the publishing account resolves its own email here (auth is
        // main-actor; keep it OFF the detached seal closure). It seals INSIDE the E2EE payload with the rest of
        // the stamp; `nil` when signed out / offline (the stamp still seals — a marker, not court-proof).
        let photographerEmail = await auth.currentSession()?.user.email

        // (b) The FRESH per-Click distribution read (async; not CPU-heavy) — on the main path.
        let distribute = await distributeByPerson(click)

        // (c) HEAVY CPU — OFF the main actor. Decrypt the reviewed pocket copy, build the per-Click shared
        //     copy (blur sharing-off subjects + JPEG re-encode), serialise the sidecar, and run the bulk
        //     symmetric seal (AES-GCM on the multi-MB JPEG + the two small wraps). Enclave-FREE: the group key
        //     is already a recovered `SymmetricKey` here. `pocket` is `@unchecked Sendable`; `groupKey`/`Data`/
        //     ids are Sendable; we build a fresh `StreamSharedCopy()` inside rather than capture `self`.
        let sealed: StreamCrypto.SealedBlob = try await Task.detached(priority: .userInitiated) {
            // 1. The reviewed obscured rendition + face set (no Photos write, no shred). Videos return the
            // render MOVIE — never the poster (poster escape would silently flatten motion to a still).
            let reviewed = try pocket.sealableReviewedCopy(for: pocketID)
            // The accountable photographer's COMPLETE provenance stamp for THIS published copy (ADR-0040 §2.4):
            // the SAME token the photographer's own develop writes (assembled from the pocket record), re-scoped
            // to the single target Click and carrying the photographer's email. Sealed INSIDE the payload
            // manifest below (still + video), so it travels E2EE to Click members and NEVER to the blind relay.
            let baseStamp = try pocket.baseProvenanceStamp(for: pocketID)
            let provenanceToken = try ProvenanceStamp
                .forPublishedStreamCopy(base: baseStamp, targetClick: click,
                                        photographerEmail: photographerEmail)
                .encode()
            switch reviewed {
            case let .image(jpeg, reviewedFaces, styleToken, dof):
                let style = styleToken.flatMap(ObscureStyle.init(token:))
                    ?? AppSettings.storedObscureStyle()
                let shared = try StreamSharedCopy().build(reviewedJPEG: jpeg, faces: reviewedFaces,
                                                          distributeByPerson: distribute, style: style,
                                                          dofApplied: dof)
                // §11.2.1: full stream-envelope-v1 for stills (same plane as video).
                // Fail loud — no silent BlobCrypto / FaceRegionSidecar JSON for new still publishes.
                let caps = try StreamStillWire.measureAndValidate(image: shared.jpeg)
                let component = try StreamStillWire.encodeStillComponent(image: shared.jpeg, caps: caps)
                let stillSidecar = try StreamStillWire.encodeObservationSidecar(
                    image: shared.jpeg, caps: caps, faces: reviewedFaces,
                    blurredPersonIDs: shared.blurredPersonIDs)
                var tags: [UUID] = []
                var seen = Set<UUID>()
                for face in reviewedFaces {
                    if let id = face.personID, !seen.contains(id) {
                        seen.insert(id); tags.append(id)
                    }
                }
                let context = try StreamEnvelopeCrypto.PublicationContext(
                    worldID: streamWorld,
                    clickID: click,
                    clientPublicationID: UUID(),
                    publisherAccountID: publisherAccountID,
                    publisherDeviceID: publisherDeviceID,
                    rootExpiresAt: rootExpiresAt,
                    consentEpoch: 0,
                    subjectTags: tags)
                let env = try StreamEnvelopeCrypto.sealStill(
                    context: context,
                    stillComponentCBOR: component,
                    observationSidecarCBOR: stillSidecar,
                    groupKey: groupKey,
                    groupKeyVersionID: groupKeyVersionID,
                    provenanceToken: provenanceToken)
                return StreamCrypto.SealedBlob(
                    wrappedBlobKeyB64: env.transportWrap.base64EncodedString(),
                    faceRegionsCiphertextB64: env.sidecarEnvelope.base64EncodedString(),
                    ciphertext: env.payloadEnvelope,
                    groupKeyVersionID: env.groupKeyVersionID)
            case let .video(movie, reviewedFaces, timeline):
                // "Publish the first 10 seconds" (the honest gate's trim option): cut the DISTRIBUTED copy to the
                // §11.2.1 duration cap before sealing. The full clip is untouched in the pocket and in Apple
                // Photos — only the wire copy is length-limited. A normal publish (flag false) seals the whole
                // reviewed movie. Trim is sample-copy (no re-encode), so it stays ≤1080p and under the byte cap.
                let publishMovie = trimVideoToDistributionCap
                    ? try StreamVideoTrimmer.trimToDistributionCap(movie: movie, cap: .current)
                    : movie
                let shared = try VideoStreamSharedCopy().build(reviewedMovie: publishMovie, timeline: timeline,
                                                                distributeByPerson: distribute)
                // §11.2.1: full stream-envelope-v1 (HKDF K_payload/K_sidecar + AAD + Stream-epoch wrap).
                // Fail loud — no silent BlobCrypto / FaceRegionSidecar legacy for new video publishes.
                do {
                    let caps = try StreamVideoWire.measureAndValidate(movie: shared.movie)
                    let component = try StreamVideoWire.encodeVideoComponent(movie: shared.movie, caps: caps)
                    let videoSidecar = try StreamVideoWire.encodeObservationSidecar(
                        movie: shared.movie, caps: caps, faces: reviewedFaces,
                        blurredPersonIDs: shared.blurredPersonIDs, timeline: timeline)
                    var tags: [UUID] = []
                    var seen = Set<UUID>()
                    for track in timeline.tracks {
                        if let id = track.personID, !seen.contains(id) {
                            seen.insert(id); tags.append(id)
                        }
                    }
                    for face in reviewedFaces {
                        if let id = face.personID, !seen.contains(id) {
                            seen.insert(id); tags.append(id)
                        }
                    }
                    let context = try StreamEnvelopeCrypto.PublicationContext(
                        worldID: streamWorld,
                        clickID: click,
                        clientPublicationID: UUID(),
                        publisherAccountID: publisherAccountID,
                        publisherDeviceID: publisherDeviceID,
                        rootExpiresAt: rootExpiresAt,
                        consentEpoch: 0,
                        subjectTags: tags)
                    let env = try StreamEnvelopeCrypto.sealVideo(
                        context: context,
                        videoComponentCBOR: component,
                        observationSidecarCBOR: videoSidecar,
                        groupKey: groupKey,
                        groupKeyVersionID: groupKeyVersionID,
                        provenanceToken: provenanceToken)
                    return StreamCrypto.SealedBlob(
                        wrappedBlobKeyB64: env.transportWrap.base64EncodedString(),
                        faceRegionsCiphertextB64: env.sidecarEnvelope.base64EncodedString(),
                        ciphertext: env.payloadEnvelope,
                        groupKeyVersionID: env.groupKeyVersionID)
                } catch let wire as StreamVideoWire.WireError {
                    // Over-DURATION is the one gateable over-cap case: surface it as the typed gate signal so the
                    // publish model offers the honest first-N-seconds gate instead of a red failure. Once we have
                    // ALREADY trimmed and it is STILL over, that's a genuine rare fallback (fail loud) — never a
                    // gate loop. Every other WireError (byte/resolution/frame/codec/malformed) is a fail-loud block.
                    if case .overDuration = wire, !trimVideoToDistributionCap {
                        throw StreamRelayError.videoOverDistributionCap
                    }
                    throw StoreError.streamVideoPublicationBlocked(pocketID)
                } catch is StreamEnvelopeCrypto.Error {
                    throw StoreError.streamVideoPublicationBlocked(pocketID)
                }
            case let .live(still, movie, reviewedFaces, timeline, contentIdentifier,
                           stillImageTimescale, stillImageTimeValue, styleToken, dof):
                // §11.2.3 Live aggregate: BOTH halves get the per-Click consent re-blur (sharing-off subjects
                // blurred, fail-closed) — the still via `StreamSharedCopy` (so its texture matches the reviewed
                // render's style/DoF), the movie via `VideoStreamSharedCopy` (per-track re-mask). Then ONE
                // `sealLive` welds both bounded components + ONE whole-pair sidecar + the pairing under ONE
                // `K_blob`, sealing the SAME provenance token inside. Both-or-nothing; never a still-only /
                // movie-only path; over-budget rejected fail-closed (never downgraded).
                let style = styleToken.flatMap(ObscureStyle.init(token:)) ?? AppSettings.storedObscureStyle()
                let sharedStill = try StreamSharedCopy().build(reviewedJPEG: still, faces: reviewedFaces,
                                                               distributeByPerson: distribute, style: style,
                                                               dofApplied: dof)
                let sharedMovie = try VideoStreamSharedCopy().build(reviewedMovie: movie, timeline: timeline,
                                                                    distributeByPerson: distribute)
                do {
                    // Each half bounded under §11.2.1 caps (still edge/byte; video duration/frame/res/codec/byte)
                    // before the aggregate seal.
                    let stillCaps = try StreamStillWire.measureAndValidate(image: sharedStill.jpeg)
                    let stillComponent = try StreamStillWire.encodeStillComponent(image: sharedStill.jpeg, caps: stillCaps)
                    let movieCaps = try StreamVideoWire.measureAndValidate(movie: sharedMovie.movie)
                    let movieComponent = try StreamVideoWire.encodeVideoComponent(movie: sharedMovie.movie, caps: movieCaps)
                    // ONE whole-pair observation-sidecar-live-v1 (one verdict set spanning still + movie), built
                    // over the SAME obscured bytes the components carry so its aggregate digest matches sealLive's.
                    let liveSidecar = try StreamLiveWire.encodeObservationSidecar(
                        stillImage: sharedStill.jpeg, stillCaps: stillCaps,
                        movie: sharedMovie.movie, movieCaps: movieCaps,
                        faces: reviewedFaces,
                        blurredPersonIDs: sharedStill.blurredPersonIDs.union(sharedMovie.blurredPersonIDs),
                        timeline: timeline)
                    // Subject tags: the union of BOTH halves' distributable person ids (video tracks + faces).
                    var tags: [UUID] = []
                    var seen = Set<UUID>()
                    for track in timeline.tracks {
                        if let id = track.personID, !seen.contains(id) { seen.insert(id); tags.append(id) }
                    }
                    for face in reviewedFaces {
                        if let id = face.personID, !seen.contains(id) { seen.insert(id); tags.append(id) }
                    }
                    let context = try StreamEnvelopeCrypto.PublicationContext(
                        worldID: streamWorld,
                        clickID: click,
                        clientPublicationID: UUID(),
                        publisherAccountID: publisherAccountID,
                        publisherDeviceID: publisherDeviceID,
                        rootExpiresAt: rootExpiresAt,
                        consentEpoch: 0,
                        subjectTags: tags)
                    let env = try StreamEnvelopeCrypto.sealLive(
                        context: context,
                        stillComponentCBOR: stillComponent,
                        movieComponentCBOR: movieComponent,
                        observationSidecarCBOR: liveSidecar,
                        contentIdentifier: contentIdentifier,
                        stillImageTimescale: stillImageTimescale,
                        stillImageTimeValue: stillImageTimeValue,
                        groupKey: groupKey,
                        groupKeyVersionID: groupKeyVersionID,
                        provenanceToken: provenanceToken)
                    return StreamCrypto.SealedBlob(
                        wrappedBlobKeyB64: env.transportWrap.base64EncodedString(),
                        faceRegionsCiphertextB64: env.sidecarEnvelope.base64EncodedString(),
                        ciphertext: env.payloadEnvelope,
                        groupKeyVersionID: env.groupKeyVersionID)
                } catch is StreamStillWire.WireError {
                    // A Live pair is NEVER downgraded to fit — a half over cap / malformed fails closed as an
                    // aggregate over-budget block (honest, Live-specific copy), never the video block.
                    throw StoreError.streamLiveAggregateOverBudget(pocketID)
                } catch is StreamVideoWire.WireError {
                    throw StoreError.streamLiveAggregateOverBudget(pocketID)
                } catch is StreamLiveWire.WireError {
                    throw StoreError.streamLiveAggregateIncomplete(pocketID)
                } catch is StreamEnvelopeCrypto.Error {
                    throw StoreError.streamLiveAggregateOverBudget(pocketID)
                }
            }
        }.value

        // (d) Signed upload slot from the edge fn, then upload the ciphertext to the bucket. The upload reports
        //     REAL bytes-on-the-wire to `onProgress` (a URLSession upload task's didSendBodyData) so the Light
        //     Table's flowing glyph + ring track genuine progress, never a cosmetic timer.
        let slot = try await requestUploadSlot(clickID: click)
        try await uploadCiphertext(slot: slot, ciphertext: sealed.ciphertext, onProgress: onProgress)
        return (storagePath: slot.storagePath,
                wrappedBlobKeyB64: sealed.wrappedBlobKeyB64,
                faceRegionsCiphertextB64: sealed.faceRegionsCiphertextB64,
                groupKeyVersionID: sealed.groupKeyVersionID,
                sizeBytes: sealed.ciphertext.count)
    }

    // MARK: Retract / admin-retract / republish

    public func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        try await rpcVoid("retract_stream_blob",
                          RetractStreamBlobParams(blobID: blobID, expectedVersion: expectedVersion),
                          mapping: casErrorMap(expectedVersion))
    }

    public func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        try await rpcVoid("admin_retract_stream_blob",
                          RetractStreamBlobParams(blobID: blobID, expectedVersion: expectedVersion),
                          mapping: casErrorMap(expectedVersion))
    }

    public func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob {
        // The corrected (tightened) successor's bytes: a REAL seal+upload when crypto deps + a pocket id
        // are present (the guardian re-blurs the withdrawn child against the capture's reviewed copy), else
        // the metadata-only stub. `republish` targets ONE Click — the predecessor's; on the publish UI's
        // model that is the capture's single contributing Click.
        let targetClick = capture.contributingClickIDs.first ?? UUID()
        let storagePath: String
        let wrappedBlobKeyB64: String
        let faceRegionsCiphertextB64: String

        if let ready = realCryptoReady(for: capture.id) {
            let bytes = try await sealAndUpload(pocketID: ready.pocketID, into: targetClick,
                                                crypto: ready.crypto, pocket: ready.pocket)
            storagePath = bytes.storagePath
            wrappedBlobKeyB64 = bytes.wrappedBlobKeyB64
            faceRegionsCiphertextB64 = bytes.faceRegionsCiphertextB64
        } else {
            Self.log.notice("republishStreamBlob: crypto deps absent for capture \(capture.id, privacy: .public) — METADATA-ONLY STUB")
            storagePath = "stub/reblur/\(oldBlobID.uuidString).enc"
            wrappedBlobKeyB64 = Self.kStubWrappedBlobKeyB64
            faceRegionsCiphertextB64 = Self.kStubFaceRegionsB64
        }

        let params = RepublishStreamBlobParams(
            oldBlobID: oldBlobID,
            storagePath: storagePath,
            wrappedBlobKeyB64: wrappedBlobKeyB64,
            faceRegionsCiphertextB64: faceRegionsCiphertextB64,
            // Republish targets the predecessor's single Click (`targetClick`), so its subjects are that Click's
            // kept-clear subjects — the same per-Click set the original publish carried.
            subjectPersonIDs: capture.subjectPersonIDs(in: targetClick),
            expectedVersion: expectedVersion
        )
        let newID: UUID = try await rpcReturning("republish_stream_blob", params, mapping: casErrorMap(expectedVersion))
        // The successor inherits the predecessor's expiry; we don't have it locally, so report now+TTL
        // as a best-effort (the UI uses it only for glyph pacing). The server holds the true expiry.
        let now = Date()
        let click = capture.contributingClickIDs.first ?? UUID()
        return PublishedBlob(id: newID, clickID: click, captureID: capture.id,
                             uploadedAt: now, expiresAt: now.addingTimeInterval(Double(ttlDays(for: click)) * 86400),
                             version: 0)
    }

    // MARK: Receive — list_stream (per Click) + the aggregate

    public func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        let me = try await myAccountID()
        // OUTBOUND — the caller's OWN published live blobs, via the dedicated `list_my_published_stream` RPC.
        // `list_stream` is RECEIVE-only: it returns the receive-deliverable set (`_stream_blob_deliverable_to`),
        // which EXCLUDES your own publishes — so the outbound view (built by filtering `uploaded_by == me`) was
        // always empty. Your own publishes are always yours to see (ungated by receive_scope), so outbound has
        // its own path. Same blob shape, so the row decodes identically.
        if side == .outbound {
            let rows: [MyPublishedStreamRow] = try await rpcReturning(
                "list_my_published_stream", FetchClickParams(clickID: clickID), mapping: memberErrorMap)
            guard let row = rows.first else { throw StreamRelayError.malformedResponse }
            let entries = (row.blobs ?? []).map { $0.toEntry(clickID: clickID, side: .outbound) }
            // Learn each blob's Click so a Download from the outbound view can pick the right group key.
            for b in (row.blobs ?? []) { blobClickID[b.blobID] = clickID }
            let sorted = entries.sorted { $0.uploadedAt > $1.uploadedAt }
            return StreamPage(entries: sorted, waitingCount: sorted.count, nextCursor: nil, entitlementGated: false)
        }
        // `list_stream` is a single-row `RETURNS TABLE` RPC; PostgREST serialises it as a ONE-element
        // JSON array (the app-wide `callTable` convention — see ApiClient.peekInvite/listPendingMembers),
        // never a bare object. Decode the array and take its single row; an empty array means the wire
        // shape changed under us — fail loud (no silent empty feed).
        let rows: [ListStreamRow] = try await rpcReturning(
            "list_stream", FetchClickParams(clickID: clickID), mapping: memberErrorMap)
        guard let row = rows.first else { throw StreamRelayError.malformedResponse }
        // Non-entitled: COUNT only (the honest "would reach you" number), no entries — never a teaser.
        if !row.entitled {
            if side == .inbound {
                return StreamPage(entries: [], waitingCount: row.deliverableCount, nextCursor: nil, entitlementGated: true)
            }
            // Outbound is the caller's own publishes; entitlement gates RECEIVE, not the outbound view.
            // With no entries returned (the RPC withholds them when non-entitled), outbound is empty here.
            return StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
        }
        let all = (row.blobs ?? []).map {
            $0.toEntry(clickID: clickID, side: $0.uploadedBy == me ? .outbound : .inbound)
        }
        // Learn each listed blob's Click so the receive decrypt can pick the right group key (the deliver
        // edge fn doesn't echo the Click; the listing does).
        for b in (row.blobs ?? []) { blobClickID[b.blobID] = clickID }
        let forSide = all.filter { $0.side == side }.sorted { $0.uploadedAt > $1.uploadedAt }
        return StreamPage(entries: forSide, waitingCount: forSide.count, nextCursor: nil, entitlementGated: false)
    }

    public func listAllStreams(side: StreamSide) async throws -> [StreamEntry] {
        // FAIL LOUD on `.both` (no silent fallbacks): `.both` is a CLIENT display state only — the model fans it
        // into two concrete `.inbound` / `.outbound` fetches BEFORE this per-side fetch, and no relay RPC takes
        // `.both`. `.both` reaching here is a fan-out contract break, so log it loudly and throw rather than
        // return a silently-empty (wrong) feed.
        guard side != .both else {
            Self.log.fault("listAllStreams received .both — must be fanned out upstream; no relay RPC takes .both")
            throw StreamRelayError.malformedResponse
        }
        var out: [StreamEntry] = []
        for c in clickWorld {
            // FAIL LOUD (K27 instrumentation): a bare `try?` here used to swallow a whole Click's entries on
            // any throw with no signal anywhere — the suspected root cause of older inbound photos silently
            // never appearing. Log the concrete outcome (success + count, or the thrown error) to
            // `StreamListDiagnostic` and KEEP GOING to the next Click either way — this is instrumentation, not
            // a behaviour change; one Click's failure must not blank the others.
            do {
                let page = try await listStream(clickID: c.id, side: side, cursor: nil)
                StreamListDiagnostic.recordClickFetch(clickID: c.id, side: side, count: page.entries.count,
                                                      entitled: !page.entitlementGated, error: nil)
                out.append(contentsOf: page.entries)
            } catch {
                StreamListDiagnostic.recordClickFetch(clickID: c.id, side: side, count: nil, entitled: nil, error: error)
            }
        }
        return out.sorted { $0.uploadedAt > $1.uploadedAt }
    }

    // MARK: Receive — the BYTE path via the stream-blob-url edge function

    public func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        // R2 — DECOUPLE the Click id from which side was last listed. If the caller (the view-model) already
        // holds the blob's Click id, seed the learned map with it so the decrypt below can pick the group key
        // even when this blob was listed under a Click the current side isn't showing. The list loops still
        // populate the map from BOTH sides; this is the authoritative override.
        if let knownClickID { blobClickID[blobID] = knownClickID }
        let signed = try await invokeStreamBlobURL(blobID: blobID, path: "deliver")
        // REAL decrypt path (PROTOCOL.md §11.3) when crypto is present AND the deliver response carried the
        // group-key version + wrapped key + we know the blob's Click: download the ciphertext from the
        // signed URL and open it to plaintext JPEG, surfaced for the view to render.
        //
        // THREADING (Task B). This client is `@MainActor`, so the download + AES-GCM decrypt used to run
        // INLINE on main — a per-photo main-thread stall the user felt as "slow" (the publish path already
        // hops off-main in `sealAndUpload`; this mirrors it). We keep ONLY the Enclave/keychain-touching
        // GROUP-KEY recovery on the main path (it yields a Sendable `SymmetricKey`), then run the heavy
        // ciphertext download + the pure-symmetric unwrap+open in a DETACHED task off the main actor. The
        // result hops back to main only as this method returns. Byte-identical to the inline path.
        if let crypto,
           let clickID = blobClickID[blobID],
           let gkvID = signed.groupKeyVersionID,
           let wrappedB64 = signed.wrappedBlobKeyB64 {
            // (a) ENCLAVE STEP — on the main path. Recover the group key for the blob's version (mirrors
            //     `StreamCrypto.open`'s selection: exact version, else newest held). Fail-closed if none.
            let groupKey: SymmetricKey
            if let exact = try? await crypto.heldGroupKey(forClick: clickID, versionID: gkvID) {
                groupKey = exact
            } else if let newest = try? await crypto.heldGroupKeyVersion(forClick: clickID)?.key.symmetricKey {
                groupKey = newest
            } else {
                Self.log.error("fetchStreamBlobCiphertext: no held group key for blob \(blobID, privacy: .public)")
                throw StreamRelayError.cannotDecrypt
            }
            // (b) HEAVY — OFF the main actor: download the ciphertext + the pure-symmetric unwrap+open. All
            //     captured values are Sendable (`SymmetricKey`, `Data`, `String`); no `self`, no `CryptoCore`.
            let signedURL = signed.signedURL
            let sidecarB64 = signed.faceRegionsCiphertextB64
            do {
                // AN6 (§2.1 / §11.2.1): this client's resolved deployment world, captured into the off-main
                // open. `openPublication` rejects (`worldMismatch`) any envelope whose bound `world_id` is not
                // this one — the receive-side enforcement that a blob sealed in another world (the restored-dump
                // collision case) can never open here, even if its group key collides. Resolved ON DEMAND on
                // the main path (staging awaits `ensureResolved()`, pinning now if the launch resolve had not
                // landed) so receiving isn't wedged on a fresh install either; a genuinely unobtainable world
                // fails closed as a decrypt failure below. Cross-world rejection is unchanged.
                let expectedWorld = try await streamWorldID()
                // Carry BOTH the plaintext media AND the sealed provenance token out of the off-main decrypt.
                // The token was sealed INSIDE the payload manifest at publish (ADR-0040 §2.4) — it is decrypted
                // here, never handed by the relay in plaintext — and is baked VERBATIM by the view-model.
                let opened: OpenedStreamMedia = try await Task.detached(priority: .userInitiated) {
                    let ciphertext = try await Self.downloadCiphertextDetached(from: signedURL)
                    // Legacy pre-break BlobCrypto open (still or video): the SAME pure-symmetric unwrap+open as
                    // `StreamCrypto.open` (#549) — one home for the wrap-decode + `BlobCrypto` steps so this
                    // off-main path and `open` cannot drift. Pre-envelope publications stay openable until the
                    // destructive §11.2.1 wipe (ADR-0038) and carry no sealed stamp — nil, never the recipient's.
                    func openLegacy() throws -> OpenedStreamMedia {
                        .flat(jpeg: try StreamCrypto.decryptWithGroupKey(
                            ciphertext: ciphertext, wrappedBlobKeyB64: wrappedB64, groupKey: groupKey),
                              provenanceToken: nil)
                    }
                    // §11.2.1/§11.2.3 stream-envelope-v1 path (still + video + Live). `looksLikeEnvelope` is a
                    // 1-byte CBOR-major HINT, not a hard gate (X69 candidate a): a legacy BlobCrypto blob whose
                    // first byte collides with the CBOR map major type used to dead-end in the envelope opener
                    // (CBOR `truncated`/`unsupported` on its 60-byte wrap). So TRY the envelope open, and on ANY
                    // failure FALL BACK to the legacy open. A genuine envelope that ALSO fails legacy surfaces its
                    // original envelope error. AES-GCM is authenticated, so a wrong-path open can only fail.
                    if StreamEnvelopeCrypto.looksLikeEnvelope(ciphertext),
                       let wrap = Data(base64Encoded: wrappedB64, options: .ignoreUnknownCharacters),
                       let sidecarB64,
                       let sidecar = Data(base64Encoded: sidecarB64, options: .ignoreUnknownCharacters) {
                        do {
                            let publication = try StreamEnvelopeCrypto.openPublication(
                                payloadEnvelope: ciphertext,
                                sidecarEnvelope: sidecar,
                                transportWrap: wrap,
                                groupKey: groupKey,
                                expectedWorldID: expectedWorld)
                            // The photographer's sealed stamp rides out with the pixels (nil on a pre-field payload).
                            switch publication.mediaKind {
                            case 0:
                                return .flat(jpeg: try StreamStillWire.decodeStillComponentJPEG(publication.mediaComponentCBOR),
                                             provenanceToken: publication.provenanceToken)
                            case 1:
                                return .flat(jpeg: publication.mediaComponentCBOR,
                                             provenanceToken: publication.provenanceToken)
                            case 2:
                                // §11.2.3 Live aggregate: `openPublication` already digest-checked BOTH halves
                                // both-or-nothing, so the components + pairing are present. Decode each half to its
                                // media bytes and carry the pairing out — never a still-only / movie-only render.
                                guard let stillCBOR = publication.liveStillComponentCBOR,
                                      let movieCBOR = publication.liveMovieComponentCBOR,
                                      let pairing = publication.livePairing else {
                                    throw StreamEnvelopeCrypto.Error.liveOnlyRequired
                                }
                                return .live(
                                    stillJPEG: try StreamStillWire.decodeStillComponentJPEG(stillCBOR),
                                    movie: try StreamVideoWire.decodeVideoComponentMovie(movieCBOR),
                                    contentIdentifier: pairing.contentIdentifier,
                                    stillImageTimescale: pairing.stillImageTimescale,
                                    stillImageTimeValue: pairing.stillImageTimeValue,
                                    provenanceToken: publication.provenanceToken)
                            default:
                                throw StreamEnvelopeCrypto.Error.unsupportedMediaKind
                            }
                        } catch {
                            // Mis-identified legacy blob (1-byte collision) or a broken envelope: try legacy; if
                            // that ALSO fails, the blob really is an undecryptable envelope — surface THAT error.
                            if let legacy = try? openLegacy() { return legacy }
                            throw error
                        }
                    }
                    return try openLegacy()
                }.value
                switch opened {
                case let .flat(jpeg, token):
                    return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL,
                                                   decryptedJPEG: jpeg, provenanceToken: token)
                case let .live(stillJPEG, movie, contentIdentifier, stillImageTimescale, stillImageTimeValue, token):
                    let live = StreamBlobCiphertextRef.LivePayload(
                        stillJPEG: stillJPEG, movie: movie, contentIdentifier: contentIdentifier,
                        stillImageTimescale: stillImageTimescale, stillImageTimeValue: stillImageTimeValue)
                    return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL,
                                                   provenanceToken: token, live: live)
                }
            } catch {
                // Fail-CLOSED + LOUD: an undecryptable blob surfaces as an explicit error, never a blank.
                // Classify the SAME fail-closed refusal honestly (no crypto/enforcement change): a blob sealed
                // under a RETIRED world (a pre-reset dump whose group key still collides) came back as
                // `StreamEnvelopeCrypto.Error.worldMismatch` — that is NOT a wrong/missing key, so it maps to
                // `.retiredWorld` and the tile can say "from before a reset — no longer viewable" instead of
                // accusing the user of a key problem. Every other decrypt failure stays `.cannotDecrypt`.
                let classified = StreamRelayError.classifyDecryptFailure(error)
                if classified == .retiredWorld {
                    Self.log.error("fetchStreamBlobCiphertext: retired-world blob \(blobID, privacy: .public) — sealed before a world reset, not viewable here")
                } else {
                    Self.log.error("fetchStreamBlobCiphertext: decrypt failed for blob \(blobID, privacy: .public): \(String(describing: error), privacy: .public)")
                }
                throw classified
            }
        }
        // Stub / no-crypto path: return the REAL signed URL but no plaintext — the view keeps the honest
        // "Encrypted — decryption pending" placeholder. (Also the path when the bucket has no object yet.)
        // R2 — LOG WHY we fell here so a blank cell isn't a mystery: distinguish "no crypto core" (a rig
        // fallback) from "Click id unknown for this blob" (the decouple bug this fix targets) from "the deliver
        // response omitted the wrapped key / version" (a metadata-only stub row). Never logs a URL or bytes.
        if crypto != nil {
            let reason: String
            if blobClickID[blobID] == nil { reason = "click-id-unknown" }
            else if signed.groupKeyVersionID == nil { reason = "no-group-key-version-in-deliver" }
            else if signed.wrappedBlobKeyB64 == nil { reason = "no-wrapped-key-in-deliver" }
            else { reason = "stub-row" }
            Self.log.error("fetchStreamBlobCiphertext: no plaintext for blob \(blobID, privacy: .public) — reason=\(reason, privacy: .public) clickKnown=\(self.blobClickID[blobID] != nil, privacy: .public)")
        }
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL)
    }

    public func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        let signed = try await invokeStreamBlobURL(blobID: blobID, path: "reblur")
        // The reblur response does NOT carry group_key_version_id (the edge fn omits it for reblur); the
        // open() path falls back to the MAX held version, which is correct for the live (un-rotated) MVP.
        if let crypto,
           let clickID = blobClickID[blobID],
           let wrappedB64 = signed.wrappedBlobKeyB64 {
            let ciphertext = try await downloadCiphertext(from: signed.signedURL)
            // A reblur with no version id: fall back to MAX (the open() seam already does this when the
            // exact version isn't separately held). Use the newest held version's id as the selector.
            let gkvID = (try? await crypto.heldGroupKeyVersion(forClick: clickID))??.versionID ?? UUID()
            if let jpeg = try? await streamCrypto.open(
                ciphertext: ciphertext, wrappedBlobKeyB64: wrappedB64,
                clickID: clickID, groupKeyVersionID: gkvID, crypto: crypto) {
                return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL, decryptedJPEG: jpeg)
            }
        }
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL)
    }

    // MARK: Consent / withdrawal

    public func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws {
        try await rpcVoid("set_distribution",
                          SetDistributionParams(personID: personID, clickID: clickID, distribute: distribute),
                          mapping: guardianErrorMap)
    }

    public func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws {
        // Returns the new epoch (int); we discard it — the UI only needs that it succeeded.
        let _: Int = try await rpcReturning("withdraw_distribution",
                                            WithdrawDistributionParams(personID: personID, clickID: clickID),
                                            mapping: guardianErrorMap)
    }

    // MARK: Subscription / scope

    public func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws {
        try await rpcVoid("set_receive_scope",
                          SetReceiveScopeParams(clickID: clickID, scope: scope),
                          mapping: scopeErrorMap)
    }

    public func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                       renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        try await rpcVoid("sync_stream_subscription",
                          SyncStreamSubscriptionParams(provider: provider, externalRef: externalRef,
                                                       tier: tier, renewsAt: renewsAt, trialEndsAt: trialEndsAt),
                          mapping: { _ in nil })
        // The RPC returns void; the live entitlement is read back on the next list_stream. Report active
        // optimistically (StoreKit reconcile landed); the real status is server-authoritative.
        return .active
    }

    // MARK: - Edge-function invoke (stream-blob-url)

    private struct StreamBlobURLResponse: Decodable {
        let signedURL: String
        let wrappedBlobKeyB64: String?
        let groupKeyVersionID: UUID?
        let expiresAt: String?
        let faceRegionsCiphertextB64: String?
        enum CodingKeys: String, CodingKey {
            case signedURL = "signed_url"
            case wrappedBlobKeyB64 = "wrapped_blob_key_b64"
            case groupKeyVersionID = "group_key_version_id"
            case expiresAt = "expires_at"
            case faceRegionsCiphertextB64 = "face_regions_ciphertext_b64"
        }
    }

    private struct StreamBlobURLRequest: Encodable {
        let blob_id: String
        let path: String
    }

    /// The `path:"upload"` request — gate the caller for this Click + mint a signed upload slot.
    private struct StreamUploadRequest: Encodable {
        let path: String
        let click_id: String
    }

    /// The `path:"upload"` response (v8, R2) — the opaque object key + a short-lived pre-signed R2 PUT URL.
    private struct StreamUploadResponse: Decodable {
        let storagePath: String
        let uploadURL: String
        enum CodingKeys: String, CodingKey {
            case storagePath = "storage_path"
            case uploadURL = "upload_url"
        }
    }

    private struct UploadSlot { let storagePath: String; let uploadURL: String }

    /// Request a pre-signed R2 upload slot from the edge fn (`path:"upload"`, gated by `authorize_stream_upload`).
    /// The device PUTs the ciphertext DIRECTLY to R2 via the pre-signed URL (ADR-0041 — bytes never transit
    /// Supabase). The gate answers ELIGIBILITY with a single boolean that does NOT distinguish
    /// `can_capture=false` from `streaming_enabled=false` (both → false → 403), so those throw a generic
    /// `.forbidden` and the publish model (`LightTablePublishModel.failurePresentation`) resolves the honest
    /// cause from `ClickNameCache`'s per-Click `streamingEnabled` / `canCapture`. A 401 is an auth failure (no
    /// valid session) → `.notAMember` keeps the existing fail-loud surface.
    ///
    /// THE ONE EXCEPTION IS A LAPSED LICENCE (ADR-0012 §3 / ADR-0042), and reading it here is the whole point
    /// of this method's error arm. `authorize_stream_upload` RAISES 42501 for that case rather than returning
    /// false, the edge fn maps a raised 42501 to a 403 carrying the raised message, and the stable
    /// `licence_lapsed` token travels inside that message — so we look for it in the response BODY, which is
    /// the `Data` in `FunctionsError.httpError(code:data:)`. That body used to be discarded here (`_`), which
    /// is exactly why the honest sentence never reached a user: this gate runs inside `sealAndUpload`, i.e.
    /// BEFORE the `publish_stream_blob` RPC, so on the real byte path it is this branch — not
    /// `publishErrorMap`'s classification of the publish RPC — that decides what the failure sheet says, and a
    /// lapsed photographer was shown the generic "not allowed to publish" instead of "your free trial ended".
    ///
    /// Matched on the TOKEN, never the sentence, for the same reason `classifyPublishError` does: the sentence
    /// is copy and will be rewritten; `licence_lapsed` is the contract. Matched in the raw body rather than a
    /// decoded field because the edge fn's 403 shape is `{ error, detail }` and the token is inside `detail`'s
    /// text — a substring test over the whole body needs no second wire contract to keep in sync. Every other
    /// status code keeps its existing behaviour exactly.
    private func requestUploadSlot(clickID: ClickID) async throws -> UploadSlot {
        do {
            let resp: StreamUploadResponse = try await client.functions.invoke(
                "stream-blob-url",
                options: FunctionInvokeOptions(
                    method: .post,
                    body: StreamUploadRequest(path: "upload", click_id: clickID.uuidString)))
            return UploadSlot(storagePath: resp.storagePath, uploadURL: resp.uploadURL)
        } catch let FunctionsError.httpError(code, data) {
            switch code {
            case 401: throw StreamRelayError.notAMember
            case 403:
                throw Self.uploadSlotForbiddenError(body: data)
            default: throw StreamRelayError.staleGroupKeyVersion
            }
        }
    }

    /// Classify the edge fn's 403 on the upload arm from its response body. `.licenceLapsed` when the body
    /// carries the gate's stable `licence_lapsed` token, `.forbidden` otherwise (including an unreadable or
    /// empty body — fail to the generic case, never to a claim about the user's wallet we cannot support).
    ///
    /// Pure and `static` so the token match is unit-testable without standing up a live client, matching
    /// `classifyPublishError`. Decoded as UTF-8 rather than JSON: the 403 body is `{ error, detail }` and the
    /// token lives in `detail`'s prose, so a substring test over the raw bytes needs no second wire contract.
    static func uploadSlotForbiddenError(body: Data) -> StreamRelayError {
        guard let text = String(data: body, encoding: .utf8) else { return .forbidden }
        return text.contains("licence_lapsed") ? .licenceLapsed : .forbidden
    }

    /// PUT the AES-256-GCM ciphertext DIRECTLY to R2 via the pre-signed URL (ADR-0041 — bytes never transit
    /// Supabase), reporting REAL bytes-on-the-wire to `onProgress` (0...1, monotone) as the body uploads.
    ///
    /// The pre-signed R2 URL (SigV4, SignedHeaders=host, UNSIGNED-PAYLOAD) authorises the write in its query
    /// string, so this is a plain `URLSession` PUT of the RAW ciphertext body — no multipart, no apikey, no
    /// Authorization header. A `URLSession` upload task is used so its delegate's
    /// `urlSession(_:task:didSendBodyData:…)` yields genuine `totalBytesSent / totalBytesExpectedToSend` —
    /// that value, NOT a timer, paces the Light Table glyph + ring (INV-4). Cooperative cancellation:
    /// cancelling the awaiting task (a grabbed-back glyph) cancels the URLSession task, aborting the
    /// in-flight upload so a caught glyph never reaches R2.
    private func uploadCiphertext(slot: UploadSlot, ciphertext: Data,
                                  onProgress: (@Sendable (Double) -> Void)?) async throws {
        guard let url = URL(string: slot.uploadURL) else { throw StreamRelayError.notLive }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        // Octet-stream is honest for opaque ciphertext and is NOT a signed header, so it does not affect the
        // pre-signed signature. The RAW ciphertext IS the body (no multipart wrapper).
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let delegate = StreamUploadProgressDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.upload(for: request, from: ciphertext, delegate: delegate)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                Self.log.error("uploadCiphertext: R2 PUT returned HTTP \(http.statusCode, privacy: .public)")
                throw StreamRelayError.notLive
            }
            // All bytes are on the server (the response came back). The last didSendBodyData may have stopped
            // a hair short of 1.0; settle it so the ring reads full at the server-ack beat.
            onProgress?(1)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            // The URLSession task was cancelled (the grabbed-back glyph) — surface as cancellation so the
            // caller treats it as a caught-not-failed glyph, never a delivered one.
            throw CancellationError()
        }
    }

    /// Download the ciphertext bytes from a signed download URL (a plain authenticated GET — the URL already
    /// carries the short-lived signing token). Fail loud on a non-200 / transport error.
    private func downloadCiphertext(from signedURL: String) async throws -> Data {
        try await Self.downloadCiphertextDetached(from: signedURL)
    }

    /// `nonisolated static` twin of `downloadCiphertext` (Task B): callable from the off-main `Task.detached`
    /// in `fetchStreamBlobCiphertext` without hopping back to the `@MainActor`. Captures nothing isolated —
    /// only the Sendable `signedURL` String. Same fail-loud behaviour.
    nonisolated static func downloadCiphertextDetached(from signedURL: String) async throws -> Data {
        guard let url = URL(string: signedURL) else { throw StreamRelayError.notLive }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            log.error("downloadCiphertext: signed URL returned HTTP \(http.statusCode, privacy: .public)")
            throw StreamRelayError.notLive
        }
        return data
    }

    /// POST { blob_id, path } to the `stream-blob-url` edge function. The Supabase client attaches the
    /// caller's JWT automatically (the function has verify_jwt = true and forwards it to the gating RPC).
    private func invokeStreamBlobURL(blobID: BlobID, path: String) async throws -> StreamBlobURLResponse {
        do {
            let resp: StreamBlobURLResponse = try await client.functions.invoke(
                "stream-blob-url",
                options: FunctionInvokeOptions(
                    method: .post,
                    body: StreamBlobURLRequest(blob_id: blobID.uuidString, path: path))
            )
            return resp
        } catch let FunctionsError.httpError(code, _) {
            // 403 = the gate denied (entitlement / scope / liveness / withdrawal / not-guardian-for-reblur).
            // 404 = the blob row is gone. Map onto the loud relay errors the UI already handles.
            switch code {
            case 401, 403: throw path == "reblur" ? StreamRelayError.notAMember : StreamRelayError.noEntitlement
            case 404: throw StreamRelayError.notLive
            default: throw StreamRelayError.notLive
            }
        }
    }

    // MARK: - RPC plumbing (mirrors ApiClient: one method per RPC, fail-loud)

    /// Run an RPC returning a decoded value; map a thrown Postgres error onto a `StreamRelayError` via
    /// `mapping` (which inspects the error text for the RPC's `errcode`/message), else rethrow.
    private func rpcReturning<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ name: String, _ params: P, mapping: (Error) -> StreamRelayError?
    ) async throws -> R {
        do {
            return try await client.rpc(name, params: params).execute().value
        } catch {
            if let mapped = mapping(error) { throw mapped }
            throw error
        }
    }

    private func rpcVoid<P: Encodable & Sendable>(
        _ name: String, _ params: P, mapping: (Error) -> StreamRelayError?
    ) async throws {
        do {
            try await client.rpc(name, params: params).execute()
        } catch {
            if let mapped = mapping(error) { throw mapped }
            throw error
        }
    }

    // MARK: Error maps — translate a deployed RPC's raised exception into a loud relay error.
    //
    // The RPCs raise with SQLSTATE codes: 42501 (authz: membership/can_capture/guardian),
    // 40001 (serialization-failure class — stale group key on publish), and a CAS conflict on
    // retract/republish. PostgREST surfaces these as a typed `PostgrestError` whose `code` field carries
    // the SQLSTATE directly — we read it STRUCTURALLY (`sqlState(e) == .insufficientPrivilege`), never by
    // substring-sniffing the stringified error (#526: a coincidental "42501" in a URL / row count / message
    // must not classify, and an SDK message-format change must not silently break the map). The RPCs' custom
    // `RAISE` MESSAGE text (e.g. "not a member", "guardian", "scope not permitted") has no structured field,
    // so those semantic hints stay as message-substring checks — matching text the RPC authored on purpose,
    // not a wire-format code. We keep this conservative: an UNRECOGNISED error rethrows verbatim (fail loud,
    // never a silent wrong map).

    /// SQLSTATE codes the stream RPCs raise. Read structurally off `PostgrestError.code` (the SDK's typed
    /// SQLSTATE field) so classification never depends on the error's stringified description (#526).
    ///
    /// Internal (not private) so `classifyPublishError(sqlState:text:)` — the pure, unit-tested half of
    /// `publishErrorMap` — can name it in its signature.
    enum SQLState: String {
        case insufficientPrivilege = "42501"   // authz: membership / can_capture / guardian
        case serializationFailure = "40001"    // stale group-key version on publish; CAS conflict class
    }

    /// The SQLSTATE the RPC raised with, if this is a typed PostgREST error carrying a recognised code.
    /// `nil` for a transport error, a decode error, or a code we don't classify — the caller then falls
    /// through to the RPC's message text or rethrows verbatim.
    private func sqlState(_ error: Error) -> SQLState? {
        guard let code = (error as? PostgrestError)?.code else { return nil }
        return SQLState(rawValue: code)
    }

    /// Lower-cased error text, for matching the RPCs' custom `RAISE` MESSAGE strings ONLY (never a SQLSTATE
    /// code — those go through `sqlState(_:)`).
    private func text(_ error: Error) -> String { String(describing: error).lowercased() }

    private var memberErrorMap: (Error) -> StreamRelayError? {
        { e in self.sqlState(e) == .insufficientPrivilege || self.text(e).contains("not a member") ? .notAMember : nil }
    }
    private var guardianErrorMap: (Error) -> StreamRelayError? {
        { e in self.sqlState(e) == .insufficientPrivilege || self.text(e).contains("guardian") ? .notAMember : nil }
    }
    private var scopeErrorMap: (Error) -> StreamRelayError? {
        { e in
            let denied = self.sqlState(e) == .insufficientPrivilege
            let t = self.text(e)
            if t.contains("scope") && (t.contains("not permitted") || denied || t.contains("asymmetric") || t.contains("school")) {
                return .scopeNotPermitted
            }
            return denied ? .notAMember : nil
        }
    }
    private var publishErrorMap: (Error) -> StreamRelayError? {
        { e in Self.classifyPublishError(sqlState: self.sqlState(e), text: self.text(e)) }
    }

    /// Classify a `publish_stream_blob` rejection from the only two signals the RPC gives us — the SQLSTATE
    /// and the lower-cased `RAISE` MESSAGE text. Pure and `static` so the ORDER, which is load-bearing, is
    /// unit-tested without standing up a live client.
    ///
    /// The order, most specific first:
    ///   1. **lapsed licence** — FIRST, and it must beat every arm below. The generic insufficient-privilege
    ///      arm would otherwise classify a lapsed licence as `.notAMember` and tell a paying-ready photographer
    ///      they are "no longer a photographer for X". They still are; only sending stopped. NOTE that on the
    ///      real byte path this arm is the BACKSTOP, not the usual route: `authorize_stream_upload` raises the
    ///      same token one step earlier and `requestUploadSlot` reads it off the edge fn's 403 body. This arm
    ///      covers the metadata-only stub path and the race where the trial ends between slot and publish.
    ///
    ///      WHY A MESSAGE TOKEN AND NOT THE DETAIL FIELD. The RPC raises `detail = 'licence_lapsed'`, which is
    ///      the structurally correct place for a machine key — but it is not readable from here. PostgREST
    ///      serialises Postgres DETAIL under the JSON key "details" (verified against staging), while
    ///      supabase-swift's `PostgrestError` declares `detail` with no CodingKeys and is decoded by a plain
    ///      JSONDecoder, so `.detail` silently stays nil for every error this app sees. The RPC therefore also
    ///      puts the token in the message text and we match that. Deliberately NOT a match on the human
    ///      sentence: the sentence is copy and will be rewritten, whereas `licence_lapsed` is the contract. If
    ///      supabase-swift ever fixes the key, prefer the DETAIL field.
    ///   2. **stale group key** — the serialization-failure class, or the "not current" / "re-sync" wording:
    ///      a retryable key race, and it must win over the authz checks below.
    ///   3. **`can_capture`** → `.forbidden`, NOT `.notAMember`. The gate raises
    ///      `'publish_stream_blob: caller lacks can_capture in click %'` for a caller who IS a current active
    ///      member and has only lost the PHOTOGRAPHER right. Classifying that as `.notAMember` produced copy
    ///      that contradicted itself — "Not a member" over a body about photographer rights — and told the
    ///      user they had been removed from a Click they are still in. `.forbidden` is the case whose copy
    ///      resolves the honest cause per Click from `ClickNameCache` ("Not authorized to capture"), which is
    ///      exactly the same surface the sibling upload gate already lands on: `authorize_stream_upload`
    ///      answers this refusal with a bare boolean, the edge fn maps false to a 403, and
    ///      `requestUploadSlot` throws `.forbidden`. Since the upload slot is requested BEFORE this RPC on the real byte path, that is
    ///      the branch a revoked photographer normally hits; this one covers the metadata-only stub path and
    ///      the narrow race where the right is revoked between the slot grant and the publish.
    ///   4. **`streaming is not enabled`** → `.forbidden`, for the same reason and by the same symmetry: the
    ///      sibling upload gate folds streaming-off into its single boolean and already surfaces it as a 403 /
    ///      `.forbidden`, so classifying the publish RPC's explicit streaming-off raise as `.notAMember` would
    ///      have the two gates describe one condition two contradictory ways. `.forbidden`'s copy checks
    ///      `streamingEnabled` BEFORE `canCapture`, so it lands on "Streaming is off".
    ///   5. **anything else insufficient-privilege**, incl. the explicit "not an active member" wording →
    ///      `.notAMember`, which now means only what it says.
    /// An unrecognised error returns nil and is rethrown verbatim by the caller (fail loud, never a wrong map).
    static func classifyPublishError(sqlState: SQLState?, text: String) -> StreamRelayError? {
        if text.contains("licence_lapsed") { return .licenceLapsed }
        if sqlState == .serializationFailure || text.contains("not current") || text.contains("re-sync") {
            return .staleGroupKeyVersion
        }
        if text.contains("can_capture") { return .forbidden }
        if text.contains("streaming is not enabled") { return .forbidden }
        if sqlState == .insufficientPrivilege || text.contains("not an active member") { return .notAMember }
        return nil
    }
    private func casErrorMap(_ expected: Int) -> (Error) -> StreamRelayError? {
        { e in
            let t = self.text(e)
            if self.sqlState(e) == .serializationFailure || t.contains("conflict") || t.contains("version") {
                return .versionConflict(currentVersion: expected)
            }
            if t.contains("not live") || t.contains("shredded") || t.contains("superseded") || t.contains("no_data") {
                return .notLive
            }
            return nil
        }
    }
}

// MARK: - StreamUploadProgressDelegate — real bytes-on-the-wire for the publish glyph (INV-4)
//
// A `URLSessionTaskDelegate` whose `didSendBodyData` reports genuine upload progress (the only honest
// source — `totalBytesSent / totalBytesExpectedToSend`). The Light Table maps the reported 0...1 onto the
// flowing glyph's drift position + the progress ring, so the photo-square only travels as the device
// actually pushes bytes. Never a timer. `@unchecked Sendable`: the only mutable touch is forwarding the
// closure on the session's delegate queue; the closure itself is `@Sendable`.
private final class StreamUploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: (@Sendable (Double) -> Void)?
    init(onProgress: (@Sendable (Double) -> Void)?) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let p = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        onProgress?(min(max(p, 0), 1))
    }
}

// MARK: - Param structs (snake_case = the deployed RPC arg names; bytea as base64 TEXT)

private struct PublishStreamBlobParams: Encodable, Sendable {
    let clickID: UUID
    let expectedGroupKeyVersionID: UUID
    let storagePath: String
    let wrappedBlobKeyB64: String
    let faceRegionsCiphertextB64: String
    let subjectPersonIDs: [UUID]
    let publishBatchID: UUID
    let sizeBytes: Int
    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case expectedGroupKeyVersionID = "p_expected_group_key_version_id"
        case storagePath = "p_storage_path"
        case wrappedBlobKeyB64 = "p_wrapped_blob_key_b64"
        case faceRegionsCiphertextB64 = "p_face_regions_ciphertext_b64"
        case subjectPersonIDs = "p_subject_person_ids"
        case publishBatchID = "p_publish_batch_id"
        case sizeBytes = "p_size_bytes"
    }
}

private struct RepublishStreamBlobParams: Encodable, Sendable {
    let oldBlobID: UUID
    let storagePath: String
    let wrappedBlobKeyB64: String
    let faceRegionsCiphertextB64: String
    let subjectPersonIDs: [UUID]
    let expectedVersion: Int
    enum CodingKeys: String, CodingKey {
        case oldBlobID = "p_old_blob_id"
        case storagePath = "p_storage_path"
        case wrappedBlobKeyB64 = "p_wrapped_blob_key_b64"
        case faceRegionsCiphertextB64 = "p_face_regions_ciphertext_b64"
        case subjectPersonIDs = "p_subject_person_ids"
        case expectedVersion = "p_expected_version"
    }
}

private struct RetractStreamBlobParams: Encodable, Sendable {
    let blobID: UUID
    let expectedVersion: Int
    enum CodingKeys: String, CodingKey {
        case blobID = "p_blob_id"
        case expectedVersion = "p_expected_version"
    }
}

// `SetDistributionParams` (p_person_id, p_click_id, p_distribute) is the shared RPC param struct, defined
// once in `ApiTypes.swift` (the home for RPC params) and reused here so the relay's `set_distribution` call
// and `ApiClient.setDistribution` send the exact same wire shape. (The withdraw params stay local — no other
// caller needs them yet.)

private struct WithdrawDistributionParams: Encodable, Sendable {
    let personID: UUID
    let clickID: UUID
    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
    }
}

private struct SetReceiveScopeParams: Encodable, Sendable {
    let clickID: UUID
    let scope: ReceiveScope
    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case scope = "p_scope"
    }
}

private struct SyncStreamSubscriptionParams: Encodable, Sendable {
    let provider: String
    let externalRef: String
    let tier: String
    let renewsAt: Date?
    let trialEndsAt: Date?
    enum CodingKeys: String, CodingKey {
        case provider = "p_provider"
        case externalRef = "p_external_ref"
        case tier = "p_tier"
        case renewsAt = "p_renews_at"
        case trialEndsAt = "p_trial_ends_at"
    }
}

// MARK: - Row / JSONB decode types for list_stream

/// The single row `list_stream(p_click_id)` returns: `(entitled, deliverable_count, blobs jsonb)`.
private struct ListStreamRow: Decodable, Sendable {
    let entitled: Bool
    let deliverableCount: Int
    /// `null` for a non-entitled caller (count-only, no teaser); an array of blob objects when entitled.
    let blobs: [ListStreamBlob]?
    enum CodingKeys: String, CodingKey {
        case entitled
        case deliverableCount = "deliverable_count"
        case blobs
    }
}

/// The single row `list_my_published_stream(p_click_id)` returns: `(blobs jsonb)` — the caller's OWN published
/// live blobs (the outbound view), ungated by receive_scope. Same `blobs` element shape as `list_stream`.
private struct MyPublishedStreamRow: Decodable, Sendable {
    let blobs: [ListStreamBlob]?
    enum CodingKeys: String, CodingKey { case blobs }
}

/// One element of the `blobs` JSONB array (object fields, NOT prefixed RPC params).
///
/// The timestamps come from `jsonb_build_object(... now() ...)`, which Postgres serialises as
/// `2026-06-25T09:43:30.852477+00:00` — an ISO8601 string with a numeric `+00:00` offset and 6
/// fractional digits. PostgREST's built-in date decoder (patterns WITHOUT a timezone) would FAIL on the
/// offset, so we decode the timestamps as `String` and parse them with a tolerant ISO8601 parser. This
/// is the JSONB analogue of the "Postgres base64 newlines" decode gotcha — the wire shape isn't what the
/// default decoder expects, so we parse it explicitly.
private struct ListStreamBlob: Decodable, Sendable {
    let blobID: UUID
    let groupKeyVersionID: UUID?
    let uploadedBy: UUID
    let uploadedAtRaw: String
    let expiresAtRaw: String
    let version: Int
    enum CodingKeys: String, CodingKey {
        case blobID = "blob_id"
        case groupKeyVersionID = "group_key_version_id"
        case uploadedBy = "uploaded_by"
        case uploadedAtRaw = "uploaded_at"
        case expiresAtRaw = "expires_at"
        case version
    }

    /// A tolerant parser for the `…+00:00`, fractional-seconds ISO8601 the JSONB carries.
    private static func parseISO(_ s: String) -> Date {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s) ?? Date()
    }

    /// Map a relay blob row onto the UI's `StreamEntry`. `faceCount`/`renderSeed` are UI affordances the
    /// relay does NOT carry (it is blind to pixels), so they are 0 on the live path — the view shows the
    /// "encrypted — decryption pending" placeholder rather than a synthetic scene. `seen`/`downloaded`
    /// are local-only (the `ReadStateStore` reconciles them after the fetch).
    func toEntry(clickID: ClickID, side: StreamSide) -> StreamEntry {
        StreamEntry(id: blobID, clickID: clickID, side: side,
                    uploadedAt: Self.parseISO(uploadedAtRaw), expiresAt: Self.parseISO(expiresAtRaw),
                    faceCount: 0, renderSeed: 0, version: version, seen: false, downloaded: false)
    }
}
