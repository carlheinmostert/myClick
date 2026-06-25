import Foundation
import Supabase

// MARK: - SupabaseStreamRelayApiClient — the LIVE relay client (control plane wired; byte plane stubbed)
//
// Conforms to `StreamRelayApiClient` by calling the DEPLOYED Family-9 streaming RPCs and the
// `stream-blob-url` edge function on the Supabase STAGING branch (gjwsgizrruxhviuffhqj), reusing the
// app's existing Supabase client / auth session / RPC plumbing (`Backend.client`, `Backend.auth`).
// It is selected at the rig's composition root by the `-StreamingLive` launch arg; the default stays
// the in-memory Mock, so nothing else changes.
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

@MainActor
final class SupabaseStreamRelayApiClient: StreamRelayApiClient {

    private let client: SupabaseClient
    private let auth: AuthService
    /// On-device roster of the Clicks this account streams to/from. Injected so the live client can
    /// resolve Click facets (name, TTL, asymmetric, staff) WITHOUT the relay ever seeing a name — the
    /// relay is blind. The rig passes the same world the Mock vends, scoped to the live test account.
    private let clickWorld: [StreamClick]
    /// The capture pocket the Light Table publishes from (local, ADR-0006). Injected for the same reason.
    private let captureWorld: [StreamCapture]
    /// Resolver for a Click's CURRENT group-key-version id (the publish gate's `expected_*` arg). The
    /// real app reads this from the family-6 key layer; the rig injects a resolver so this file stays
    /// crypto-free. Returns `nil` when unknown (publish then fails loud, never silently wrong-keyed).
    private let currentGroupKeyVersionID: (ClickID) async -> UUID?

    /// A clearly-fake placeholder wrapped blob key (base64). It is NOT a real key — the byte/crypto
    /// plane is stubbed — but it is well-formed base64 so the RPC's `decode(…,'base64')` succeeds and the
    /// metadata row lands, exercising the gate. 32 zero bytes.
    nonisolated static let kStubWrappedBlobKeyB64 = Data(repeating: 0, count: 32).base64EncodedString()
    /// A clearly-fake placeholder face-regions ciphertext (base64). Same rationale.
    nonisolated static let kStubFaceRegionsB64 = Data(repeating: 0, count: 16).base64EncodedString()

    init(client: SupabaseClient = Backend.client,
         auth: AuthService = Backend.auth,
         clickWorld: [StreamClick],
         captureWorld: [StreamCapture],
         currentGroupKeyVersionID: @escaping (ClickID) async -> UUID?) {
        self.client = client
        self.auth = auth
        self.clickWorld = clickWorld
        self.captureWorld = captureWorld
        self.currentGroupKeyVersionID = currentGroupKeyVersionID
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

    public func subscribedClicks() async throws -> [StreamClick] { clickWorld }
    public func lightTableCaptures() async throws -> [StreamCapture] { captureWorld }

    // MARK: Publish — publish_stream_blob

    public func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID) async throws -> PublishedBlob {
        guard capture.contributingClickIDs.contains(click) else { throw StreamRelayError.nothingToPublish }
        guard let gkv = await currentGroupKeyVersionID(click) else {
            // No current group key known on-device → can't wrap → fail loud (never publish wrong-keyed).
            throw StreamRelayError.staleGroupKeyVersion
        }
        // BYTE/CRYPTO PLANE STUBBED: metadata only. No photo is sealed or uploaded; the wrapped key and
        // face regions are well-formed placeholders. The subject ids ARE real (drive the gate/consent).
        let storagePath = "stub/\(click.uuidString)/\(capture.id.uuidString).enc"
        let subjects = capture.subjectPersonIDs
        let params = PublishStreamBlobParams(
            clickID: click,
            expectedGroupKeyVersionID: gkv,
            storagePath: storagePath,
            wrappedBlobKeyB64: Self.kStubWrappedBlobKeyB64,
            faceRegionsCiphertextB64: Self.kStubFaceRegionsB64,
            subjectPersonIDs: subjects,
            publishBatchID: publishBatchID
        )
        let newID: UUID = try await rpcReturning("publish_stream_blob", params, mapping: publishErrorMap)
        let now = Date()
        let expires = now.addingTimeInterval(Double(ttlDays(for: click)) * 86400)
        return PublishedBlob(id: newID, clickID: click, captureID: capture.id,
                             uploadedAt: now, expiresAt: expires, version: 0)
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
        // BYTE/CRYPTO PLANE STUBBED: same metadata-only posture as publish.
        let storagePath = "stub/reblur/\(oldBlobID.uuidString).enc"
        let params = RepublishStreamBlobParams(
            oldBlobID: oldBlobID,
            storagePath: storagePath,
            wrappedBlobKeyB64: Self.kStubWrappedBlobKeyB64,
            faceRegionsCiphertextB64: Self.kStubFaceRegionsB64,
            subjectPersonIDs: capture.subjectPersonIDs,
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
        // `list_stream` is a single-row `RETURNS TABLE` RPC; PostgREST serialises it as a ONE-element
        // JSON array (the app-wide `callTable` convention — see ApiClient.peekInvite/listPendingMembers),
        // never a bare object. Decode the array and take its single row; an empty array means the wire
        // shape changed under us — fail loud (no silent empty feed).
        let rows: [ListStreamRow] = try await rpcReturning(
            "list_stream", FetchClickParams(clickID: clickID), mapping: memberErrorMap)
        guard let row = rows.first else { throw StreamRelayError.notLive }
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
        let forSide = all.filter { $0.side == side }.sorted { $0.uploadedAt > $1.uploadedAt }
        return StreamPage(entries: forSide, waitingCount: forSide.count, nextCursor: nil, entitlementGated: false)
    }

    public func listAllStreams(side: StreamSide) async throws -> [StreamEntry] {
        var out: [StreamEntry] = []
        for c in clickWorld {
            if let page = try? await listStream(clickID: c.id, side: side, cursor: nil) {
                out.append(contentsOf: page.entries)
            }
        }
        return out.sorted { $0.uploadedAt > $1.uploadedAt }
    }

    // MARK: Receive — the BYTE path via the stream-blob-url edge function

    public func fetchStreamBlobCiphertext(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        let signed = try await invokeStreamBlobURL(blobID: blobID, path: "deliver")
        // The crypto plane is stubbed: we return the REAL signed CDN URL but never decrypt. The view
        // renders a clearly-labelled "encrypted — decryption pending" placeholder.
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: signed.signedURL)
    }

    public func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        let signed = try await invokeStreamBlobURL(blobID: blobID, path: "reblur")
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
        let expiresAt: String?
        let faceRegionsCiphertextB64: String?
        enum CodingKeys: String, CodingKey {
            case signedURL = "signed_url"
            case wrappedBlobKeyB64 = "wrapped_blob_key_b64"
            case expiresAt = "expires_at"
            case faceRegionsCiphertextB64 = "face_regions_ciphertext_b64"
        }
    }

    private struct StreamBlobURLRequest: Encodable {
        let blob_id: String
        let path: String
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
    // retract/republish. PostgREST surfaces these as an error whose message/code we sniff. We keep
    // this conservative: an UNRECOGNISED error rethrows verbatim (fail loud, never a silent wrong map).

    private func text(_ error: Error) -> String { String(describing: error).lowercased() }

    private var memberErrorMap: (Error) -> StreamRelayError? {
        { e in self.text(e).contains("42501") || self.text(e).contains("not a member") ? .notAMember : nil }
    }
    private var guardianErrorMap: (Error) -> StreamRelayError? {
        { e in self.text(e).contains("42501") || self.text(e).contains("guardian") ? .notAMember : nil }
    }
    private var scopeErrorMap: (Error) -> StreamRelayError? {
        { e in
            let t = self.text(e)
            if t.contains("scope") && (t.contains("not permitted") || t.contains("42501") || t.contains("asymmetric") || t.contains("school")) {
                return .scopeNotPermitted
            }
            return t.contains("42501") ? .notAMember : nil
        }
    }
    private var publishErrorMap: (Error) -> StreamRelayError? {
        { e in
            let t = self.text(e)
            if t.contains("40001") || t.contains("not current") || t.contains("re-sync") { return .staleGroupKeyVersion }
            if t.contains("can_capture") { return .notAMember }
            if t.contains("42501") || t.contains("not an active member") { return .notAMember }
            return nil
        }
    }
    private func casErrorMap(_ expected: Int) -> (Error) -> StreamRelayError? {
        { e in
            let t = self.text(e)
            if t.contains("conflict") || t.contains("version") || t.contains("40001") {
                return .versionConflict(currentVersion: expected)
            }
            if t.contains("not live") || t.contains("shredded") || t.contains("superseded") || t.contains("no_data") {
                return .notLive
            }
            return nil
        }
    }
}

// MARK: - StreamCapture subject ids (drives the gate/consent on publish)

extension StreamCapture {
    /// The recognised-subject person ids this capture carries into a publish. The real Light Table
    /// supplies these from on-device recognition; the rig's `StreamCapture` doesn't model them, so when
    /// absent this is empty (a publish with no subjects: it lands, but `scope='mine'` delivery — which
    /// needs the caller to guard a subject — won't return it). The demo seeds explicit subjects.
    var subjectPersonIDs: [PersonID] { Self.subjectsByCapture[id] ?? [] }

    /// A process-local side table mapping a capture to its subject person ids, so the rig/demo can attach
    /// real subjects without changing the value type's stored shape. Set by the live rig's seed.
    nonisolated(unsafe) static var subjectsByCapture: [CaptureID: [PersonID]] = [:]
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
    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case expectedGroupKeyVersionID = "p_expected_group_key_version_id"
        case storagePath = "p_storage_path"
        case wrappedBlobKeyB64 = "p_wrapped_blob_key_b64"
        case faceRegionsCiphertextB64 = "p_face_regions_ciphertext_b64"
        case subjectPersonIDs = "p_subject_person_ids"
        case publishBatchID = "p_publish_batch_id"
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

private struct SetDistributionParams: Encodable, Sendable {
    let personID: UUID
    let clickID: UUID
    let distribute: Bool
    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
        case distribute = "p_distribute"
    }
}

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
