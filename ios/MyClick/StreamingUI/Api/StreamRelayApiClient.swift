import Foundation

// MARK: - StreamRelayApiClient — the swappable relay seam
//
// This protocol is the single boundary between the Streaming UI (views + view-models) and the
// streaming relay. Its methods mirror the planned RPC surface in docs/data-model.md §7.10 (Family 9)
// one-for-one, so the day the backend lands those `SECURITY DEFINER` RPCs we write ONE conforming
// client (a `SupabaseStreamRelayApiClient` wrapping `supabase.rpc(...)`, the same way ApiClient.swift
// wraps the v1 RPCs) and swap it in — with NO view changes.
//
// What the protocol does NOT expose, deliberately:
//   - No keys, no group-key versions, no wrapped blob keys, no face-region ciphertext. Those are the
//     protocol-port `[P]` layer's concern (PROTOCOL.md §11); the relay is blind and the view layer
//     never holds a key. Where the real RPC takes `wrapped_blob_key` / `face_regions_ciphertext` /
//     `storage_path`, the conforming client seals/builds those internally before the call.
//   - No `seen` RPC. Per-photo read state is local-only (`StreamBlobRead`, data-model §9.2) and lives
//     on the device; it is read/written through `ReadStateStore`, never through this relay seam.
//
// Every method is `async throws`. The mock fulfils them from in-memory data; failures are surfaced as
// `StreamRelayError` so the UI can fail loud (CLAUDE.md "no silent fallbacks").
//
// `@MainActor` because the mock mutates `@Published` state the views observe; a real networked client
// would hop off-main internally and is free to be an actor — conformance only requires the method
// shapes, not the isolation.

@MainActor
public protocol StreamRelayApiClient: AnyObject {

    // MARK: Publish side (the Light Table)

    /// `publish_stream_blob` — publish one shared-copy blob into ONE Click. Mirrors the RPC args
    /// `(click_id, expected_group_key_version_id, storage_path, wrapped_blob_key,
    /// face_regions_ciphertext, subject_person_ids[], consent_epoch, publish_batch_id)`; the conforming
    /// client seals the ciphertext + builds the wraps internally, so the UI passes only the capture and
    /// the target. `publishBatchID` is the per-flick idempotency key (one id for a multi-Click flick),
    /// so a retry of a multi-Click dispatch re-drives the same batch with no duplicates (PROTOCOL.md
    /// §11.14). Returns the minted blob (id + expiry + version) ONLY after the server confirms receipt —
    /// the return is the true two-ticks, so the band may drop its glyph off the channel only once this
    /// resolves (a flowing glyph that is still drifting is mid-upload, not yet on the server).
    /// `is_member` + `can_capture`-gated. Throws `.staleGroupKeyVersion` if wrapped under a superseded key.
    ///
    /// `onProgress` reports REAL bytes-on-the-wire as the ciphertext uploads (0...1, monotone). On the
    /// live Supabase client it is driven by a `URLSession` upload task's `didSendBodyData`
    /// (`bytesSent / totalBytesExpected`); on the Mock it is a SIMULATED smooth curve (feel-only, clearly
    /// the mock). It NEVER reaches 1.0 until the bytes are actually all sent — the Light Table maps it
    /// onto the flowing glyph's drift position + progress ring, and the glyph only departs (server ack)
    /// when this method RETURNS. A thrown error means the upload did NOT complete: the caller freezes the
    /// glyph where the bytes stopped and fails loud (CLAUDE.md no-silent-fallbacks, fail-closed).
    ///
    /// CANCELLATION: the call honours Swift task cancellation cooperatively — cancelling the awaiting task
    /// (the Light Table's per-glyph publish task, cancelled when the user grabs a still-drifting glyph
    /// back) aborts the in-flight `URLSession` upload so a caught glyph never lands on the server.
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob

    /// `retract_stream_blob` — stop serving a published blob and crypto-shred it, anywhere in the
    /// retention window. The CAS handle is `(version, state)`: pass the version you last saw; on a
    /// `.versionConflict` re-read and retry (PROTOCOL.md §11.9). This is the ONLY operation that recalls
    /// a published copy (Shred is a separate local-only act). `uploaded_by`-gated.
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws

    /// `admin_retract_stream_blob` — the administrative shred-only retract for moderation. Same CAS
    /// effect as `retractStreamBlob`, but `is_admin`-gated and shred-only — never a supersede/re-publish
    /// (an admin may remove an orphaned/abusive blob but never rewrite its pixels). Covers the
    /// orphaned-publisher case (publisher has left the Click).
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws

    /// `republish_stream_blob` — the CORRECT (restoration) half of a withdrawal. A guardian's device,
    /// having fetched the denied blob via `fetchForReblur` and re-blurred the withdrawn child against the
    /// known group-key-sealed region, uploads a corrected SUCCESSOR stamped with the current
    /// `consent_epoch`, in one CAS that also supersedes the predecessor. The successor inherits the
    /// predecessor's `expires_at` (never a fresh TTL). `is_guardian`-of-a-subject-gated (not
    /// `uploaded_by`). `oldBlobID` is a transient arg that drives the predecessor's shred — no
    /// server-visible lineage column.
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob

    // MARK: Receive side (the Stream)

    /// `list_stream` — the recipient's paged read for one Click, gated by the five-clause delivery gate
    /// (membership, entitlement, receive-scope, `state = live`, standing distribution-revoked). For a
    /// non-entitled (lapsed) member it returns a `waitingCount` only (no entries) — the honest
    /// post-scope "photos that would reach you" number, never a teaser. `is_member`-gated.
    ///
    /// NOTE the deployed RPC is per-Click and direction-agnostic: it returns the caller's deliverable
    /// blobs for ONE Click, with `uploaded_by` on each blob. `side` is resolved client-side (Outbound =
    /// `uploaded_by == me`); the conforming client maps `side` onto that filter. `cursor` is reserved —
    /// the v1 RPC returns the whole live window in one page (`nextCursor == nil`).
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage

    /// Aggregate convenience: every subscribed Click's `list_stream` page for one side, merged
    /// newest-first. Promoted onto the protocol (it was a Mock-only helper) so the Stream surface reads
    /// the same way against the Mock and the real relay — the real client fans `list_stream` across the
    /// caller's Clicks and concatenates. NOT a single RPC; the relay has no cross-Click read by design
    /// (each Click is its own key domain).
    func listAllStreams(side: StreamSide) async throws -> [StreamEntry]

    /// `fetch_stream_blob_ciphertext` — the gated ciphertext download. Returns an opaque ciphertext
    /// handle (a CDN URL the protocol-port layer decrypts) iff the caller passes all five gate
    /// clauses. It is READ-ONLY on entitlement: it asks the gate and never writes it. Its one write is
    /// the ADR-0042 once-per-recipient Flow delivery meter. It used to also stamp a 30-day streaming
    /// trial open on the first delivery that reached it; that second clock was removed — the trial is
    /// the free photographer licence issued at signup, measured from `licence.created_at`, and
    /// receiving a photo neither starts nor extends it. The UI calls this on a Download tap; it never
    /// decrypts here. `[P]`.
    ///
    /// `knownClickID` (R2): the blob's Click id if the CALLER already holds it (the view-model always does —
    /// it lists the blob's entry with its `clickID`). The live client needs the Click to pick the group key
    /// for the receive decrypt; historically it learned this ONLY from the last-shown `list_stream` side, so a
    /// blob whose Click wasn't learned on the current side fell through to a blank placeholder. Passing the
    /// known id decouples the decrypt from which side was last listed. `nil` ⇒ fall back to the learned map.
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID?) async throws -> StreamBlobCiphertextRef

    /// `fetch_for_reblur` — the ENTITLEMENT-EXEMPT re-blur fetch. Returns a denied blob's ciphertext so
    /// a withdrawing guardian's device can tighten it, bypassing the entitlement and standing-withdrawal
    /// clauses. Gated on member ∧ guardian-of-a-subject ∧ the withdrawal's Click. Does NOT meter
    /// (a privacy op debits nobody's Flow). `[P]`.
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef

    // MARK: Consent / withdrawal

    /// `set_distribution` — a guardian sets the per-child distribution consent on `OptIn.distribute`.
    /// Affects which recognised children are blurred when a capturing device builds a shared copy.
    /// `is_guardian`-gated.
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws

    /// `withdraw_distribution` — the STOP half of withdrawal: server-side, immediate, unconditional.
    /// Flips the per-(person, click) distribution-revoked marker (advances the Click epoch), so the
    /// standing delivery-gate clause denies every in-flight blob of that child whose `consent_epoch`
    /// predates the flip. Monotone — re-enabling never lowers it. `is_guardian`-gated.
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws

    // MARK: Subscription / scope

    /// `set_receive_scope` — a member sets their per-Click `Membership.receive_scope` (off/mine/all).
    /// `all` is rejected (`.scopeNotPermitted`) for an ordinary member of an asymmetric school Click
    /// (the Click-shape gate). Server-visible — the relay routes by it. `is_member`-gated.
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws

    /// `sync_stream_subscription` — StoreKit reconcile for the parent receive subscription. Reuses the
    /// `Subscription` table with a streaming tier and writes the account's `StreamEntitlement`
    /// (`source = own_subscription`). It writes no trial window and there is no second clock for it to
    /// write: the trial is the free photographer licence issued at signup, measured from
    /// `licence.created_at`, and this reconcile leaves the legacy `trial_*` columns untouched.
    /// NOTE: the RPC's EXECUTE grant to `authenticated` was revoked — it verifies no receipt, so it is
    /// unreachable from the app until an Apple-verified billing path exists.
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus

    // MARK: Read-side scaffolding the UI needs (resolved on-device; not relay RPCs)

    /// The Clicks the viewer subscribes to / can publish into, resolved on-device from membership +
    /// group-key-sealed roster state (the relay never sees a name). Drives the publish bands and the
    /// stream filter pills. Not a relay RPC — bundled here so the Mock can vend a coherent world; the
    /// real implementation reads it from the v1 Clicks/roster layer, not from Family 9.
    func subscribedClicks() async throws -> [StreamClick]

    /// The captures currently on the Light Table awaiting review (the encrypted pocket journal,
    /// ADR-0006). Not a relay RPC — local pocket state; bundled here for the Mock.
    func lightTableCaptures() async throws -> [StreamCapture]
}

// MARK: - StreamArrivalSimulating — a Mock-ONLY dev capability, deliberately off the relay seam

/// The synthetic "new arrival" affordance the dev rig's `+` button drives. It is NOT part of the relay
/// contract — a real relay has no "make a photo appear" call; arrivals come from other members publishing.
/// Kept as a separate, narrow protocol so the `StreamViewModel` can offer the dev button ONLY when its
/// client happens to support it (the Mock), and the live `SupabaseStreamRelayApiClient` simply does not
/// conform — the button then never appears against the live relay. This is the clean way to keep a
/// dev-only convenience without polluting the production seam.
@MainActor
public protocol StreamArrivalSimulating: AnyObject {
    /// Inject a brand-new inbound arrival at the top of the feed (the anchor-preserving insertion demo).
    func injectArrival() -> StreamEntry
}

// MARK: - StreamBytesEncrypting — opt-in marker for "this client returns real (encrypted) bytes"
//
// `StreamViewModel.bytesEncrypted` drives the encrypted-display path (cache-first decrypt + the "Encrypted"
// placeholder). The PRODUCTION signal is `api is SupabaseStreamRelayApiClient`; this marker lets a test
// fake opt into the SAME path without being the concrete Supabase client, so the display-cache + bounded-
// decrypt behaviour is unit-testable. The Mock and the live client are unaffected (the live client matches
// on its concrete type; the Mock conforms to neither and keeps its synthetic-scene path).
@MainActor
public protocol StreamBytesEncrypting: AnyObject {}

/// An opaque handle to a blob's ciphertext — a CDN URL in the real client, decrypted by the
/// protocol-port layer. The UI never inspects its contents; it exists only so the seam's return type
/// is honest about what `fetch*` yields (a fetch handle, not plaintext pixels).
public struct StreamBlobCiphertextRef: Hashable, Sendable {
    /// PROTOCOL §11.2.3 Live-aggregate payload — BOTH decrypted obscured halves + the pairing facts, carried
    /// together (NEVER stuffed into the single `decryptedJPEG` slot). Present only when the opened publication
    /// was a `live` (mediaKind == 2); `nil` for a still / video / stub. The view-model reconstitutes a genuine
    /// Apple Live Photo from this (still + paired movie sharing `contentIdentifier`, with the `still_image_time`
    /// marker) — both-or-nothing, never a flattened still or a plain video.
    public struct LivePayload: Hashable, Sendable {
        /// The obscured KEY STILL JPEG (the poster / Live still resource).
        public let stillJPEG: Data
        /// The obscured PAIRED MOVIE bytes (the ~1.5 s Live motion, MOV).
        public let movie: Data
        /// `output_content_identifier` — the shared id that pairs the still + movie into one Live asset.
        public let contentIdentifier: UUID
        /// `still_image_time` marker `P_output_still` (a CMTime = `value` ticks over `timescale`).
        public let stillImageTimescale: UInt32
        public let stillImageTimeValue: UInt64
        public init(stillJPEG: Data, movie: Data, contentIdentifier: UUID,
                    stillImageTimescale: UInt32, stillImageTimeValue: UInt64) {
            self.stillJPEG = stillJPEG
            self.movie = movie
            self.contentIdentifier = contentIdentifier
            self.stillImageTimescale = stillImageTimescale
            self.stillImageTimeValue = stillImageTimeValue
        }
    }

    public let blobID: BlobID
    /// A CDN URL string in the real client; a synthetic marker in the mock.
    public let ciphertextURL: String
    /// The DECRYPTED plaintext JPEG bytes, when the real client downloaded + decrypted the ciphertext on
    /// the device (PROTOCOL.md §11.3). `nil` on the mock / stubbed path, where no real bytes exist — the
    /// view then keeps the honest "Encrypted — decryption pending" placeholder. Also `nil` for a `live`
    /// aggregate, whose two halves ride in `live` instead (never stuffed here). When present, the view
    /// renders the real photo. The decrypt happens INSIDE the client (it holds the crypto seam); this just
    /// carries the already-opened plaintext out so the view-model can cache + render it. Memory-only; never
    /// written to Photos here.
    public let decryptedJPEG: Data?
    /// PROTOCOL §11.2.3 Live-aggregate halves + pairing, when the opened publication was a `live`. `nil` for
    /// still / video / stub.
    public let live: LivePayload?
    /// The accountable PHOTOGRAPHER's provenance stamp token, sealed INSIDE the E2EE stream payload at publish
    /// and decrypted here with the Click group key (ADR-0040 §2.4) — a `ProvenanceStamp.encode()` JSON string.
    /// The view-model bakes it VERBATIM into the recipient's developed copy; it NEVER re-derives the stamp from
    /// the recipient's own account (which would name the wrong party). `nil` on the mock/stub path, on a legacy
    /// pre-field payload, or when no envelope was opened — the develop then carries NO stamp (never the
    /// recipient's identity). The relay only ever handled ciphertext, so it never saw this token in plaintext.
    public let provenanceToken: String?
    public init(blobID: BlobID, ciphertextURL: String, decryptedJPEG: Data? = nil,
                provenanceToken: String? = nil, live: LivePayload? = nil) {
        self.blobID = blobID
        self.ciphertextURL = ciphertextURL
        self.decryptedJPEG = decryptedJPEG
        self.provenanceToken = provenanceToken
        self.live = live
    }
}
