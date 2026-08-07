import Foundation
import NotificationCryptoKit

// MARK: - Streaming relay — typed Swift models
//
// These are the value types the `StreamRelayApiClient` protocol trades in. They mirror the
// streaming-relay storage entities in docs/data-model.md §4.4 and the RPC argument/return shapes
// in §7.10 (Family 9). They are intentionally UI-agnostic and backend-agnostic: the same types
// flow out of the in-memory `MockStreamRelayApiClient` today and out of a real Supabase-backed
// `SupabaseStreamRelayApiClient` later, with no view changes.
//
// What lives here is the *app-domain* shape only. None of the crypto is modelled: where the real
// relay deals in `wrapped_blob_key`, `face_regions_ciphertext`, sealed `storage_path` ciphertext,
// group-key versions, etc., those are opaque `Data` / `String` the protocol-port layer owns. The
// view layer never sees a key. That boundary is the whole point of the seam — see
// PROTOCOL.md §11 and ADR-0016.

// MARK: Identifiers

/// Opaque Click id (the relay's `click_id`; to a member it is their own group-key handle).
public typealias ClickID = UUID
/// Opaque person id (a routing tag — never a face, never a name; data-model §4.4 `StreamBlobSubject`).
public typealias PersonID = UUID
/// Opaque relay blob id (`StreamBlob.id`).
public typealias BlobID = UUID
/// Opaque local capture id (a Light Table pocket item — never leaves the device on its own).
public typealias CaptureID = UUID

// MARK: Direction / scope / state enums

/// Which half of the Stream a photo belongs to, from the viewer's seat.
/// Outbound = photos *you* published; Inbound = photos others published that you receive.
///
/// `both` is a CLIENT DISPLAY/FILTER state only (item 5 — the merged feed). It is NEVER sent to the relay:
/// a per-blob `StreamEntry.side` is always concrete `.inbound` / `.outbound`, and the model fetches the two
/// directions separately and merges them when the view sits on `.both`. No RPC takes `.both`.
public enum StreamSide: String, Codable, Hashable, Sendable {
    case inbound
    case outbound
    case both

    /// The DIRECTION-button tri-state cycle (item 5 — one button replacing the In|Out segment). Each tap
    /// advances `Both -> In -> Out -> Both`. The default at rest is `.both` (the merged feed). Pure so the cycle
    /// order + the default are unit-tested with no view.
    var nextInCycle: StreamSide {
        switch self {
        case .both: return .inbound
        case .inbound: return .outbound
        case .outbound: return .both
        }
    }

    /// The single-glyph SF Symbol the direction button shows for THIS state (bar = icon only):
    /// Both = up+down, In = down (what you receive), Out = up (what you publish).
    var directionGlyph: String {
        switch self {
        case .both: return "arrow.up.arrow.down"
        case .inbound: return "arrow.down"
        case .outbound: return "arrow.up"
        }
    }

    /// The short word the card shows beside the glyph (card = with words).
    var directionWord: String {
        switch self {
        case .both: return "Both"
        case .inbound: return "In"
        case .outbound: return "Out"
        }
    }
}

/// A member's durable per-Click receive preference (`Membership.receive_scope`, data-model §4.4).
/// This decides what *enters* the stream — distinct from the transient browse pills.
public enum ReceiveScope: String, Codable, Hashable, Sendable {
    case off
    case mine
    case all
}

/// The per-blob CAS liveness state (`StreamBlob.state`, data-model §4.4 / PROTOCOL.md §11.9).
/// Monotone: live → superseded, live → shredded, superseded → shredded. Serveable only in `live`.
public enum BlobState: String, Codable, Hashable, Sendable {
    case live
    case superseded
    case shredded
}

/// The account's source-agnostic receive entitlement status (`StreamEntitlement.status`, §4.4).
public enum EntitlementStatus: String, Codable, Hashable, Sendable {
    case active
    case trial
    case lapsed
    case none
}

// MARK: Click (streaming-relevant facets)

/// The streaming-relevant facets of a Click the UI needs to render bands, pills and scope.
/// Mirrors the `Click` columns the feature adds (`streaming_enabled`, `stream_ttl_days`) plus the
/// `category`-derived symmetric/asymmetric distinction that gates the "Everything" receive-scope.
public struct StreamClick: Identifiable, Hashable, Sendable {
    public let id: ClickID
    /// Display name — resolved on-device from group-key-sealed roster state; the relay never sees it.
    public let name: String
    /// `false` for a Click that does not stream at all (`streaming_enabled`).
    public let streamingEnabled: Bool
    /// The retention window governing both relay blob and in-app gallery (`stream_ttl_days`, 7–90).
    public let streamTTLDays: Int
    /// `true` when the Click is asymmetric (a `school`): "Everything" scope is staff/admins only.
    public let isAsymmetric: Bool
    /// `true` if the viewer is staff/admin in this Click (so "Everything" is permitted even when asymmetric).
    public let viewerIsStaff: Bool

    public init(id: ClickID, name: String, streamingEnabled: Bool = true,
                streamTTLDays: Int = 30, isAsymmetric: Bool = false, viewerIsStaff: Bool = false) {
        self.id = id
        self.name = name
        self.streamingEnabled = streamingEnabled
        self.streamTTLDays = streamTTLDays
        self.isAsymmetric = isAsymmetric
        self.viewerIsStaff = viewerIsStaff
    }

    /// Whether this viewer may choose `.all` here (the Click-shape gate, data-model §4.4 clause 3).
    public var allowsEverythingScope: Bool { !isAsymmetric || viewerIsStaff }
}

// MARK: Publish-side: a local capture awaiting Light Table review

/// A capture sitting on the Light Table (the encrypted pocket journal, ADR-0006) awaiting review.
/// Its `contributingClickIDs` record the Clicks that gave it its recognition context at capture time
/// (ADR-0014 provenance stamp). Publish targets are the photographer's streaming Clicks — not limited to
/// this set; missing keys blur at delivery, the relay does not hard-block on provenance.
public struct StreamCapture: Identifiable, Hashable, Sendable {
    public let id: CaptureID
    /// The contributing Click ids (recognition-context Clicks; the provenance stamp's set, ADR-0014).
    /// Empty = a zero-Click / Normal-Mode shot — still publishable to any streaming Click the photographer holds.
    public let contributingClickIDs: [ClickID]
    /// Per-contributing-Click coverage = count of *this* photo's recognised subjects who are sharing-on
    /// in that Click (the faces that stay clear in that copy). Computed on-device; drives band pre-arming.
    /// Data-model §4.4: "Coverage is an on-device computation, not a stored field."
    public let coverageByClick: [ClickID: Int]
    /// Per-contributing-Click subject person ids = the SAME recognised, sharing-on (kept-clear, distributed)
    /// subjects `coverageByClick` counts, but as the id LIST the relay needs (`publish_stream_blob`'s
    /// `p_subject_person_ids`, data-model §4.4 `StreamBlobSubject`). Per-Click because distribution is per-Click
    /// and a blob is published into ONE Click at a time, so the subject set is THAT Click's kept-clear subjects.
    /// INVARIANT: `subjectPersonIDsByClick[c].count == coverageByClick[c]` — the list and the count are the same
    /// face set under the same per-Click sharing-on filter, so the `receive_scope='mine'` gate (deliver iff the
    /// receiver guardians a subject) and the coverage chip never disagree. Empty for a Click with no kept-clear
    /// recognised subjects (and for a zero-Click / Normal-Mode shot).
    public let subjectPersonIDsByClick: [ClickID: [PersonID]]
    /// Total recognised faces in the capture (UI affordance only — the real pixels live on-device).
    public let faceCount: Int
    /// A deterministic seed the mock scene-renderer uses to draw a distinct neutral placeholder.
    public let renderSeed: Int
    /// Trim this capture's VIDEO to the §11.2.1 distribution cap (first N seconds) before sealing. Set only on
    /// the "Publish the first 10 seconds" path after the honest publish gate; the full clip is untouched in the
    /// pocket and in Apple Photos. No effect on stills. Default false — a normal publish is never trimmed.
    public let trimToDistributionCap: Bool

    public init(id: CaptureID = UUID(), contributingClickIDs: [ClickID],
                coverageByClick: [ClickID: Int], subjectPersonIDsByClick: [ClickID: [PersonID]] = [:],
                faceCount: Int, renderSeed: Int, trimToDistributionCap: Bool = false) {
        self.id = id
        self.contributingClickIDs = contributingClickIDs
        self.coverageByClick = coverageByClick
        self.subjectPersonIDsByClick = subjectPersonIDsByClick
        self.faceCount = faceCount
        self.renderSeed = renderSeed
        self.trimToDistributionCap = trimToDistributionCap
    }

    public func coverage(in click: ClickID) -> Int { coverageByClick[click] ?? 0 }

    /// The kept-clear (sharing-on) recognised subjects published into `click` — the relay's `p_subject_person_ids`.
    public func subjectPersonIDs(in click: ClickID) -> [PersonID] { subjectPersonIDsByClick[click] ?? [] }
}

// MARK: Publish-side: the result of a publish/retract

/// The receipt a `publishStreamBlob` returns — the minted blob's id and its computed expiry, so the
/// Light Table's flowing-river band can pace a glyph's drift against its real on-band life.
public struct PublishedBlob: Identifiable, Hashable, Sendable {
    public let id: BlobID
    public let clickID: ClickID
    public let captureID: CaptureID
    public let uploadedAt: Date
    public let expiresAt: Date
    /// The CAS version the next mutation (Retract / republish) must echo (`StreamBlob.version`).
    public let version: Int

    public init(id: BlobID = UUID(), clickID: ClickID, captureID: CaptureID,
                uploadedAt: Date, expiresAt: Date, version: Int = 0) {
        self.id = id
        self.clickID = clickID
        self.captureID = captureID
        self.uploadedAt = uploadedAt
        self.expiresAt = expiresAt
        self.version = version
    }
}

// MARK: Receive-side: a stream entry (a deliverable blob reference)

/// One entry in the receiver's Stream — a deliverable blob reference returned by `listStream`
/// (data-model §7.10). It is metadata only: the ciphertext is fetched separately and on demand by
/// `fetchStreamBlobCiphertext`. The `seen` / `downloaded` flags are *local-only* projections of the
/// device's `StreamBlobRead` rows — never relayed, never a read-receipt (data-model §9.2).
public struct StreamEntry: Identifiable, Hashable, Sendable {
    public let id: BlobID
    public let clickID: ClickID
    public let side: StreamSide
    /// When the publisher sealed/uploaded it (drives feed order + day dividers).
    public let uploadedAt: Date
    /// The relay TTL — on the Outbound spine, brightness = "soonest to expire".
    public let expiresAt: Date
    public let faceCount: Int
    public let renderSeed: Int
    /// CAS version (needed to drive a Retract from the Outbound side).
    public let version: Int

    // Local-only review state (mirrors `StreamBlobRead`; never sent to the relay).
    public var seen: Bool
    public var downloaded: Bool

    public init(id: BlobID, clickID: ClickID, side: StreamSide, uploadedAt: Date, expiresAt: Date,
                faceCount: Int, renderSeed: Int, version: Int = 0,
                seen: Bool = false, downloaded: Bool = false) {
        self.id = id
        self.clickID = clickID
        self.side = side
        self.uploadedAt = uploadedAt
        self.expiresAt = expiresAt
        self.faceCount = faceCount
        self.renderSeed = renderSeed
        self.version = version
        self.seen = seen
        self.downloaded = downloaded
    }
}

/// The paged result of `listStream`. For a non-entitled (lapsed) caller the relay returns only a
/// `waitingCount` and no entries — the honest "photos that would reach you" number, never a teaser
/// (data-model §7.10). For an entitled caller `entries` is populated and `waitingCount` is its size.
public struct StreamPage: Sendable {
    public let entries: [StreamEntry]
    public let waitingCount: Int
    public let nextCursor: String?
    /// `true` when the caller is a member but currently non-entitled — `entries` is then empty.
    public let entitlementGated: Bool

    public init(entries: [StreamEntry], waitingCount: Int, nextCursor: String?, entitlementGated: Bool) {
        self.entries = entries
        self.waitingCount = waitingCount
        self.nextCursor = nextCursor
        self.entitlementGated = entitlementGated
    }
}

// MARK: Errors

/// The fail-loud failures the relay surface can return. They map onto the five-clause delivery gate
/// (data-model §4.4) and the CAS/idempotency rules (PROTOCOL.md §11.9/§11.14). The UI renders these
/// loudly — never a silent degrade (CLAUDE.md "no silent fallbacks").
public enum StreamRelayError: Error, Equatable, Sendable {
    /// Caller is not a current member of the blob's Click (gate clause 1).
    case notAMember
    /// The Click has streaming turned off (`click.streaming_enabled = false`), so the relay refuses to
    /// hand back an upload slot for it. The publish path disambiguates this best-effort from
    /// `ClickNameCache`'s `streamingEnabled` because the server's `authorize_stream_upload` RPC answers
    /// every ELIGIBILITY refusal with a single boolean and does NOT distinguish this from
    /// `can_capture=false` (both → false → edge fn 403). The long-term fix is a server-side error-code
    /// distinction + protocol note. (The gate's one non-boolean refusal — a lapsed licence — IS
    /// distinguished; see `.licenceLapsed`.)
    case streamingDisabled
    /// A 403 from the relay's upload-slot path that the client could not classify further from local
    /// state (the server returns a single boolean). The publish path resolves this to a honest string
    /// using `ClickNameCache`; if neither `streamingEnabled` nor `canCapture` explains it, this is the
    /// generic "not allowed" surface. Distinct from `.notAMember` so the relay client does not lie about
    /// the cause before the publish model disambiguates.
    case forbidden
    /// The caller IS an eligible photographer here, but no licence currently covers SENDING from this
    /// Click: their signup trial has run out and they hold no paid photographer seat (ADR-0012 §3 /
    /// ADR-0042). Kept sharply distinct from `.notAMember`, which would be a lie on this path — the
    /// person's membership and `can_capture` are untouched, their camera still recognises their people
    /// and still blurs strangers, and only distribution stopped. Saying "you're no longer a photographer"
    /// here would be false on the one screen where they'd otherwise pay us.
    ///
    /// RAISED BY BOTH GATES, which matters because only one of them is normally reached. On the real byte
    /// path `authorize_stream_upload` fires FIRST (inside `sealAndUpload`), so its 403 — carrying the
    /// `licence_lapsed` token in the body, read by `uploadSlotForbiddenError` — is what a lapsed
    /// photographer actually hits. `publish_stream_blob`'s raise, classified by `classifyPublishError`,
    /// covers the metadata-only stub path and the race where the trial ends between slot and publish.
    case licenceLapsed
    /// Caller holds no active entitlement (gate clause 2) — the UI shows a count-only state.
    case noEntitlement
    /// The caller's receive-scope does not admit this blob (gate clause 3).
    case scopeMismatch
    /// Blob is superseded or shredded — not serveable (gate clause 4).
    case notLive
    /// A subject carries a distribution-revoked marker post-dating the blob (gate clause 5).
    case distributionRevoked
    /// Optimistic-concurrency clash: the blob mutated under you; re-read and retry (PROTOCOL.md §11.9).
    case versionConflict(currentVersion: Int)
    /// Publish wrapped under a stale group-key version — re-sync the key and re-wrap (PROTOCOL.md §11.9).
    case staleGroupKeyVersion
    /// `.all` rejected for an ordinary member of an asymmetric (school) Click (Click-shape gate).
    case scopeNotPermitted
    /// A guardrail tripped on the client before any call (e.g. nothing armed) — fail-loud locally.
    case nothingToPublish
    /// The bytes arrived but this device could not decrypt them — wrong/missing group key for the
    /// blob's version, or corrupted/tampered ciphertext. Distinct from `.notLive` (blob gone): the
    /// blob is here, the decrypt failed (PROTOCOL.md §11.3, fail-closed).
    case cannotDecrypt
    /// The bytes arrived and are well-formed, but they were sealed under a RETIRED world (a pre-reset
    /// dump whose group key happens to still collide — `StreamEnvelopeCrypto.Error.worldMismatch`, §2.1 /
    /// §11.2.1). This is NOT a wrong/missing key: the content simply predates this deployment's world and
    /// can never be viewed here. Kept DISTINCT from `.cannotDecrypt` so the tile can say so honestly
    /// ("from before a reset — no longer viewable") instead of accusing the user of a key problem. Crypto
    /// enforcement is unchanged — this is a classification of the SAME fail-closed refusal.
    case retiredWorld
    /// The Click's current group key could not be obtained (the account holds none, or the version
    /// resolver returned nothing). A system/membership condition, NOT a stale rotation — re-syncing a
    /// key the account doesn't hold won't help, so this is kept distinct from `.staleGroupKeyVersion`.
    case groupKeyUnavailable
    /// The relay returned an unexpected wire shape (e.g. a single-row RPC came back empty). A protocol
    /// contract break, surfaced loudly rather than as a silent empty result (CLAUDE.md "no silent fallbacks").
    case malformedResponse
    /// The clip is longer than the §11.2.1 distribution cap allows (the ONE gateable over-cap case — length).
    /// NOT a failure: the publish path turns this into the honest first-N-seconds gate rather than a red error.
    /// The full clip is safe in the pocket / Apple Photos; only the distributed copy is length-limited.
    case videoOverDistributionCap
}

extension StreamRelayError {
    /// Classify a thrown DECRYPT failure into the honest relay-facing error, WITHOUT changing any crypto or
    /// enforcement behaviour — the blob was already refused fail-closed; this only names the refusal.
    ///
    /// A blob refused because it was sealed under a retired world (`StreamEnvelopeCrypto.Error.worldMismatch`
    /// — the pre-reset dump whose group key still collides, §2.1 / §11.2.1) is NOT a wrong/missing key, so it
    /// maps to `.retiredWorld` and the tile can say "from before a reset — no longer viewable". EVERY other
    /// decrypt failure (wrong/missing key, corrupted/tampered ciphertext, malformed envelope) stays the
    /// existing `.cannotDecrypt` surface.
    static func classifyDecryptFailure(_ error: Error) -> StreamRelayError {
        if case StreamEnvelopeCrypto.Error.worldMismatch = error { return .retiredWorld }
        return .cannotDecrypt
    }
}
