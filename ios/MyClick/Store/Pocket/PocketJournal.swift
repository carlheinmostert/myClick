import Foundation
import CryptoKit
import CoreGraphics

/// A persisted face decision, mirroring ReviewFace so a stored frame re-reviews
/// identically to the live path. CGRect is Codable via Foundation.
struct FaceRecord: Codable, Equatable {
    /// The face's STABLE identity, persisted so a reopened frame seeds the SAME `ReviewFace.id` it had before
    /// (AH25). Without it a fresh UUID was minted on every reopen, so a just-placed strip mask's returned id
    /// never matched any reopened face — `selectedFaceId` stayed nil and the loupe's move/resize/delete handles
    /// never drew on auto-open.
    ///
    /// OPTIONAL (defaulted nil) so legacy sidecars written before this field decode cleanly: the explicit
    /// `init(from:)` below `decodeIfPresent`s it, mapping a missing key to nil, and the bridge mints a fresh id
    /// for a nil — every legacy face gets a stable id from its first reopen onward. Privacy-inert review-UX
    /// metadata riding inside the already-encrypted per-item sidecar; it crosses no device boundary.
    var id: UUID? = nil
    var rect: CGRect
    var isMatch: Bool
    var isHidden: Bool
    var source: String      // "detected" | "manual"
    var shape: String       // "rect" | ...
    /// The matched person's NAME for a recognised (detected + matched) face — the only faces the loupe / review
    /// captions (AH27). Empty for strangers, fail-closed obscures, manual blurs, and any face we don't have
    /// consent to remember. WITHOUT this field the name was dropped at persist time, so a frame reopened from the
    /// pocket seeded every recognised face with `name == ""` and `caption(for:)` drew nothing — the recognised
    /// person's name never appeared under the marker. Carried here so the capture-time match survives reopen.
    ///
    /// OPTIONAL (defaulted nil) so legacy sidecars written before this field decode cleanly: a nil `name` is a
    /// legacy record with no captured name, treated as empty (no caption) — the same as a stranger. Privacy-inert
    /// review-UX metadata, riding inside the already-encrypted per-item sidecar; it crosses no device boundary
    /// (the SwiftUI caption overlay is never written into the saved photo).
    var name: String? = nil

    /// The matched roster person's REAL server id (`EnrolledPerson.id` == `person_id`) for a recognised face —
    /// the identity the publish/distribute path keys each recognised child's per-Click sharing consent on (the
    /// shared-copy masker and the face-region sidecar both read THIS, not the per-face review `id`). `nil` for a
    /// stranger / manual blur / head fallback, which the masker leaves obscured (fail-closed). OPTIONAL
    /// (defaulted nil) so legacy sidecars written before this field decode cleanly via the synthesized
    /// `decodeIfPresent` (the same pattern `id`/`name`/`mode`/`clickRefs` use): a missing key maps to nil — an
    /// unidentified face that stays blurred in any shared copy. Privacy-inert opaque id riding inside the
    /// already-encrypted per-item sidecar; no name, no biometric, no server boundary crossed.
    var personID: UUID? = nil
    /// Whether this stranger was ERASED from the photo by the removal option (Obscure Styles design spec
    /// section 4.2). Persisted so a removal survives a relaunch and the develop-time provenance stamp can count
    /// it. OPTIONAL/defaulted false so legacy sidecars decode cleanly via synthesized `decodeIfPresent`: a
    /// missing key is a pre-removal record (nobody removed). A removed face is `isRemoved == true` and
    /// `isHidden == false` — gone, not obscured. Privacy-inert (no name, no biometric); rides inside the
    /// already-encrypted per-item sidecar and crosses no device boundary.
    ///
    /// OPTIONAL (defaulted nil) — the SAME shape `id`/`name`/`personID` use: Swift's synthesized Decodable does
    /// NOT apply a non-optional property's default for a missing key (it throws keyNotFound), so an additive
    /// field MUST be an Optional to let legacy sidecars decode. `nil` reads as "not removed"; the bridge persists
    /// `true` only, keeping a non-removed face's sidecar unchanged.
    var isRemoved: Bool? = nil

    /// Show-anyway = A (#669): photographer editorial reveal for develop-to-Photos (stills parity). When true,
    /// the face is clear in the reviewed / developed render WITHOUT an identified roster person. Stream
    /// publish MUST re-obscure these (Layer-2 distribution consent is hard — no person id to clear). OPTIONAL
    /// (`nil` = false) so legacy sidecars decode cleanly via `decodeIfPresent`.
    var editorialReveal: Bool? = nil

    /// DEV DIAGNOSTIC (AI4): the cosine match score this recognised face matched at, so a developer build can
    /// show it after the name on the Light Table marker (e.g. "mary anne (0.46)") and it survives reopen. The
    /// bridge persists it only for a match (nil for a stranger / manual blur / head fallback), the same
    /// idiom as `name`/`personID`. OPTIONAL/defaulted nil — the SAME shape those fields use — so legacy
    /// sidecars written before this field decode cleanly via synthesized `decodeIfPresent` (a missing key is
    /// a pre-AI4 record with no stored score, drawn as the name alone). Privacy-inert review-UX telemetry: a
    /// single cosine float, no name, no biometric vector; it rides inside the already-encrypted per-item
    /// sidecar, crosses no device boundary, and is never written into the saved photo (the caption reading it
    /// is a dev-only SwiftUI overlay).
    var similarity: Double? = nil
}

/// One pocket item's metadata. Holds the wrapped content key — removing the record
/// is the crypto-shred (the key is gone, the blobs become unrecoverable).
///
/// `displayOrder` is the persistent STRIP ORDER (issue #153 item 2 — Carl: "users curate by splicing; order
/// must survive reopen"). It is privacy-inert review-UX metadata that rides INSIDE this already-encrypted
/// journal — no biometric, no key, no lane, no state; it crosses no device boundary and changes nothing the
/// server can see (the protocol-first step confirmed it is out of scope for PROTOCOL.md and belongs in the
/// app-domain data model). It is OPTIONAL so legacy journals written before this key decode cleanly: a nil
/// `displayOrder` is a legacy item, sorted by `createdAt` and assigned a key lazily on its first order write.
/// The order space IS the `createdAt` timestamp space — appends land just after the latest, splices at the
/// midpoint between neighbours — so keyed (new) and unkeyed (legacy) records compare in one total order.
struct PocketRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var state: PocketState
    let createdAt: Date
    var decidedAt: Date?
    var savedToPhotos: Bool
    let wrappedContentKey: Data
    let originalBlob: String
    let renderBlob: String
    /// The encrypted SMALL-THUMBNAIL blob (wave-lazy-render). Generated cheaply at persist time so `loadAll`
    /// brings in thumbnails only — never the full 12-megapixel render for every frame (the burst-crash leak).
    /// OPTIONAL so legacy journals written before thumbnails existed decode cleanly: a nil `thumbnailBlob` is a
    /// legacy record whose thumbnail `loadAll` derives on the fly by downscaling the full render blob (a
    /// one-time cost per legacy item, paid on load, not held).
    var thumbnailBlob: String? = nil
    var faces: [FaceRecord]
    var displayOrder: Double? = nil

    /// The capture MODE this photo was sealed under — "c" (Mode A capture) or "i" (Mode B import) —
    /// the source of the provenance stamp's `mode`. OPTIONAL (defaulted nil) so legacy sidecars written
    /// before unified provenance decode cleanly: a nil `mode` is a pre-provenance record (its develop
    /// still stamps, falling back to capture). Privacy-inert review-UX metadata riding inside the
    /// already-encrypted per-item sidecar; it crosses no device boundary.
    var mode: String? = nil

    /// The FULL set of opaque Click ids that contributed to recognition for this photo (no names) — the
    /// source of the stamp's `clicks`. OPTIONAL (defaulted nil) so legacy sidecars decode cleanly: a nil
    /// `clickRefs` stamps with an empty Click set. The ids are opaque UUIDs already known on-device at
    /// recognition time; no name, roster, or biometric is stored here, and nothing crosses a server
    /// boundary (the stamp materialises only inside the JPEG the user chooses to develop).
    var clickRefs: [UUID]? = nil

    /// The obscure-style vocabulary token the CURRENT render blob was rendered in (Obscure Styles
    /// v2) — the source of the provenance stamp's `style`. OPTIONAL so legacy sidecars decode
    /// cleanly: nil is a pre-styles record whose develop stamps the legacy Gaussian token.
    /// Privacy-inert (a look, not a person), riding inside the already-encrypted sidecar.
    var styleToken: String? = nil

    /// Whether the CURRENT render blob was rendered with the fake DEPTH-OF-FIELD option (Obscure
    /// Styles spec section 4.1) — a per-photo OPTION, never a default, never cascaded. The source
    /// of the provenance stamp's `dof` and of the session's per-photo DoF set across relaunches.
    /// OPTIONAL so legacy sidecars decode cleanly: nil is a pre-DoF record (option off).
    /// Privacy-inert (a look, not a person), riding inside the already-encrypted sidecar.
    var dof: Bool? = nil

    /// Optional Mode A capture-depth blob name (`<id>.depth.enc`) sealed under the same content key
    /// as the original (PROTOCOL §8.8 / Mode A depth-guided DoF design). nil on legacy records and
    /// every Mode B import. Not load-bearing for pocket presence — missing/bad depth fails closed
    /// to segmentation DoF. Sensitive capture residue, not a stranger biometric.
    var depthBlob: String? = nil

    /// Which DoF quality tier the CURRENT render used when `dof == true`: `"depth"` (Mode A
    /// depth-guided) or `"seg"` (segmentation / flat Gaussian). OPTIONAL additive provenance field
    /// (`dofTier`); nil = pre-tier or DoF off. Identity-free.
    var dofTier: String? = nil

    /// The durable pre-develop edit op-list (ADR-0035 / PROTOCOL §8.9). Ordered Applied edits re-derived
    /// over the encrypted original at display time. OPTIONAL so legacy sidecars decode cleanly: nil /
    /// missing key = empty history (pre-undo-stack record). Checkpoints are NEVER stored here — runtime
    /// only. Cleared at develop (burn) and on discard shred. Privacy-inert (ops + mask refs, no biometric);
    /// rides inside the already-encrypted per-item sidecar; no new key material.
    var editOps: [EditOp]? = nil

    /// The encrypted UNOBSCURED ORIGINAL MOVIE blob (`<id>.origvid.enc`) for a VIDEO pocket item — the
    /// exact video analogue of `originalBlob` for a still (video/Live-Photo spine, Stage A). Present ONLY
    /// on video items; `nil` on every still (and on legacy sidecars written before video existed, which
    /// decode cleanly via the synthesized `decodeIfPresent` — the same pattern `thumbnailBlob`/`mode`/
    /// `clickRefs` use). It is the load-bearing blob for a video item — the unobscured source is the MOVIE,
    /// not a still — so a `.rendering` item (render not yet produced) is kept by `reconcile` as long as THIS
    /// blob is on disk. Sealed under the item's per-item content key exactly like every other blob; crypto-
    /// shred (dropping the sidecar + deleting the blobs) destroys it with the rest. NEVER developed to Apple
    /// Photos — only the obscured `renderVideoBlob` is (privacy invariant: the original movie stays sealed
    /// ciphertext, in memory only when re-review needs it via `decryptOriginalVideo`).
    var originalVideoBlob: String? = nil

    /// The encrypted OBSCURED RENDER MOVIE blob (`<id>.rendervid.enc`) for a VIDEO pocket item — the video
    /// analogue of `renderBlob` (which, on a video item, holds the obscured POSTER still). Produced by
    /// `setVideoRender` once the render movie exists; `nil` while the item is still `.rendering` and `nil`
    /// on every still. This is the ONLY movie blob ever developed to Apple Photos (via `VideoSaving`), and
    /// its presence is what marks a record as a developable video. OPTIONAL/defaulted so legacy + still
    /// sidecars decode unchanged.
    var renderVideoBlob: String? = nil

    /// The Pass-1 per-track decision map for a VIDEO pocket item (#665 / PROTOCOL §8.15) — compact
    /// observations + whole-clip keep/obscure verdicts, persisted so loupe corrections can target a whole
    /// track and the attention badge can surface unresolved-hidden tracks. OPTIONAL (defaulted nil) so
    /// legacy / still / pre-#665 video sidecars decode cleanly via `decodeIfPresent`. Privacy-inert review
    /// metadata (opaque person ids + geometry, no embeddings) inside the already-encrypted sidecar.
    var videoTracks: VideoTrackTimeline? = nil

    /// Whether this video item is a LIVE PHOTO (#669 / PROTOCOL §8.18) — develop writes a re-paired
    /// obscured still + obscured paired movie, not a plain `.video` asset. OPTIONAL (`nil` = false) so
    /// legacy / still / plain-video sidecars decode cleanly via `decodeIfPresent`.
    var isLivePhoto: Bool? = nil

    /// Shared Live Photo content identifier (UUID string) stamped onto the still MakerApple note and the
    /// QuickTime `com.apple.quicktime.content.identifier` at develop (#669). Nil until first develop pairing
    /// (or minted at seal for Live items). OPTIONAL so non-Live sidecars decode unchanged.
    var livePhotoContentIdentifier: String? = nil

    /// Key-photo presentation time on the OBSCURED render movie timeline, in seconds (#669 / D12/D15).
    /// Nil = default key photo (full-res shutter still when present, else movie frame at t=0). A loupe
    /// re-pick stores a movie-timeline time; that frame is movie-resolution (Apple parity). OPTIONAL.
    var keyPhotoTimeSeconds: Double? = nil

    /// Whether the current key photo is the full-resolution obscured shutter still (true) or a
    /// movie-resolution frame extracted from the render clip (false). `nil` = true (default shutter).
    /// OPTIONAL so legacy sidecars decode cleanly.
    var keyPhotoIsFullResShutter: Bool? = nil

    /// The GEOMETRY the render owes this item's sealed original movie — upright orientation, capture aspect and
    /// the quality ceiling (`CaptureGeometry`). Capture stopped baking those into the pixels in real time (it cost
    /// roughly a quarter of every clip's frames to `FrameWasLate`); the render applies them instead, and this is
    /// how they get there. Present on VIDEO items only; nil on every still.
    ///
    /// A NIL ON A VIDEO ITEM IS AN ASSERTION FAILURE, NOT A DEFAULT. `EncryptedPocketStore.reconcile` stamps every
    /// pre-existing video record `.legacyPreBaked` on first launch after the change, so after migration a video
    /// item with no geometry is a record that was written wrong — and `VideoRenderWorker.renderOne` refuses it
    /// (before it stages any cleartext) rather than guessing a framing for somebody's footage. OPTIONAL purely so
    /// legacy sidecars DECODE (the same `decodeIfPresent` shape `styleToken` / `dofTier` /
    /// `keyPhotoIsFullResShutter` use), never so a nil can be read as a value.
    ///
    /// Privacy-inert: an orientation, an aspect and two edge caps. No name, no biometric, no key; it rides inside
    /// the already-encrypted per-item sidecar and crosses no device boundary.
    var captureGeometry: CaptureGeometry? = nil

    /// A69/A13 — THE RENDER FAILURE THIS VIDEO ITEM LAST ENDED ON, written down so it survives the process.
    ///
    /// WHY IT HAS TO BE DURABLE. The failure state was in-memory only (`LightTableSession.renderFailures`), and
    /// nothing about a failure changed the item's `.rendering` state on disk — so the launch drain re-enqueued
    /// the identical clip on EVERY cold start and burned a full Pass-1 recognition sweep before failing the same
    /// way again. A69 made a Pass-2 obscure failure THROW rather than write the frame in the clear (correct, and
    /// Carl's call), which turned a rare fail-open into a reliably reproducible failure — so that loop stopped
    /// being theoretical and became a clip that re-renders itself to death in the background forever.
    ///
    /// `renderFailureRepeats` counts how many times IN A ROW this item failed with THIS SAME reason. Two is the
    /// honest cut-off for calling it terminal: once is bad luck (a writer stall, a busy device), twice the same
    /// way is a statement about the clip rather than about the moment. A DIFFERENT reason resets the count to
    /// one, because it is a different failure and has earned its own attempt.
    ///
    /// Privacy-inert: a `VideoRenderError` description — an error case, a frame index, a box count. No name, no
    /// biometric, no image data. It rides inside the already-encrypted per-item sidecar and crosses no device
    /// boundary. OPTIONAL so legacy sidecars decode cleanly (the same `decodeIfPresent` shape as every field
    /// above it); nil means "never failed, or a later attempt succeeded".
    var renderFailure: String? = nil
    /// The STABLE KIND of that failure (`VideoRenderWorker.failureSignature(of:)`) — an error case name, or a
    /// bridged `NSError`'s domain and code. It is what "the same way" is measured against, and it is a separate
    /// field from the reason above because the reason cannot do the job: it carries payload that differs
    /// between two identical attempts, including the pointer addresses a bridged `NSError` prints for its
    /// userInfo. Comparing reasons counted no repeats at all and left every broken clip retryable forever.
    var renderFailureSignature: String? = nil
    /// How many times IN A ROW this item failed with that same signature. Absent or nil alongside a recorded
    /// failure reads as one.
    var renderFailureRepeats: Int? = nil

    /// A91 — TRUE while a RE-development of this DEVELOPED video item is OWED: a "Render again" ask has been
    /// accepted and its render has neither landed nor failed yet.
    ///
    /// WHY IT HAS TO BE DURABLE. The ask used to live only in the session's memory, so a process death while
    /// the re-render was queued, in flight, or parked for background silently forgot it — the clip simply kept
    /// the render it had, and nothing said the photographer had ever asked. A FIRST render survives a kill
    /// because its `.rendering` state is on disk and the launch drain re-enqueues it; this flag gives the
    /// re-development ask the same durability. Written by `setReRenderOwed` when the ask is accepted; cleared
    /// by `setVideoRender` (the ask landed) and by `recordRenderFailure` (the ask ended in a recorded failure —
    /// the way back is the photographer's Retry, never an automatic re-run, per A69/A13). The launch drain
    /// re-enqueues journaled asks through `LightTableSession.reRendersOwedOnLaunch`.
    ///
    /// Privacy-inert: one bit about work owed. OPTIONAL so legacy sidecars decode cleanly (the same
    /// `decodeIfPresent` shape as every field above it); nil means no ask is owed.
    var reRenderOwed: Bool? = nil

    /// A89 — THE VERDICT-RULE EPOCH THIS RENDER IS RECORDED AGAINST
    /// (`VideoVerdictRuleEpoch.current` at the time it was stamped).
    ///
    /// TWO WRITERS, AND THEY DO NOT ESTABLISH THE SAME THING. `setVideoRender` stamps a render that was
    /// genuinely MADE under that rule, and that stamp is exact. `EncryptedPocketStore.reconcileRuleEpoch` also
    /// stamps clips it did NOT re-render, and that stamp is a far narrower claim than "consistent with" reads
    /// as. What the reconciler's stamp actually establishes, and the whole of it:
    ///
    ///   TODAY'S FLOOR AND BRIDGE TAKE NOTHING BACK FROM ANY OBSERVATION ON ANY KEPT TRACK of this clip's
    ///   sealed timeline — `VideoTrackTimeline.clearanceStats` returned zero demotions and zero bridge holds.
    ///
    /// IT DOES NOT ESTABLISH THAT THE PIXELS MATCH WHAT TODAY'S RULE WOULD PRODUCE. Two independent gaps, and
    /// both are live:
    ///
    ///   * THE SELECTOR READS KEPT TRACKS ONLY, and only their observed frames. It never walks an obscure
    ///     track, never walks a gap frame, and never calls `obscuringBox` — so the A67 trailing hold on a
    ///     stranger's track, which `VideoTrack.maxHeldMisses` governs just as much as the bridge does, is
    ///     invisible to it. Move only that and every clip is stamped current on a selector that never looked.
    ///   * IT ASKS TODAY'S DIALS, NEVER THE ONES THE PIXELS WERE MADE UNDER. It measures what today's rule
    ///     TAKES BACK, so it can only ever see a TIGHTENING. Loosen the floor and today's rule demotes
    ///     nothing, both counts come back zero, and the clip is stamped current while its render still carries
    ///     obscures the new rule would not ask for.
    ///
    /// Kept in this shape with the gaps named, because the alternative is re-examining — and at four to five
    /// minutes a clip, re-rendering — every untouched clip on every open forever.
    ///
    /// Written by `setVideoRender` (in the same upsert as the render it describes, so the two cannot tear
    /// across a crash) and by the reconciler. Nil means a render sealed before this field existed: unknown
    /// rather than current, so the reconciler examines it exactly as it would a stale stamp.
    ///
    /// Privacy-inert: a digest of two published tuning constants, carrying nothing about the subject.
    /// OPTIONAL so legacy sidecars decode cleanly — the same `decodeIfPresent` shape as every field above it.
    var renderRuleEpoch: String? = nil

    /// A9x — the verdict-rule epoch whose catch-up the photographer DECLINED on this clip, via
    /// "Keep this version" on a failed re-development.
    ///
    /// DELIBERATELY NOT `renderRuleEpoch`. These pixels were not made under that rule, and stamping
    /// them as consistent with it would be a lie the reconciler would then act on. This records only
    /// that the offer was made and refused, which is enough for the reconciler to stop re-offering it.
    /// A later rule mints a different epoch, so the offer is made again — a waiver settles one rule,
    /// not the clip.
    var ruleEpochWaived: String? = nil

    /// The record's effective position in the strip's total order: its persisted `displayOrder` if keyed, else
    /// its `createdAt` timestamp (the legacy fallback). Because new keys are minted in the SAME timestamp space
    /// (`PocketOrder`), keyed and unkeyed records sort in one consistent order with no misordering at the seam.
    var effectiveOrder: Double { displayOrder ?? createdAt.timeIntervalSince1970 }
}

/// A pocket item's lifecycle state.
/// - `.undecided` — sealed, obscured render present, awaiting a keep/take-back decision (reviewable).
/// - `.stamped` — kept; `commit` develops it to Apple Photos and shreds it.
/// - `.rendering` — a VIDEO item whose original movie is sealed but whose obscured render movie is NOT yet
///   produced. It is NOT reviewable and NOT developable — `commit` (which only touches `.stamped`) skips it,
///   and the reviewable/kept sets (which key off `.undecided`/`.stamped`) exclude it. `setVideoRender` flips
///   it to `.undecided` once the render exists. Added for the video/Live-Photo spine (Stage A).
///
/// String-raw + `Codable`: adding `.rendering` is backward-compatible for DECODE — existing sidecars only ever
/// hold "undecided"/"stamped", which decode unchanged; a new `.rendering` encodes to "rendering".
enum PocketState: String, Codable { case undecided, stamped, rendering }

/// The encrypted metadata index — one sealed SIDECAR per item (`<id>.meta.enc`), not one shared journal file
/// (ADR-0008). Each sidecar is whole-file AES-256-GCM under the SAME device store key and the SAME `BlobCrypto`
/// sealing the monolithic `journal.enc` used: no new key material, no key-hierarchy change. The sidecar content
/// is exactly one `PocketRecord` — schema-identical to a journal record — so the wrapped per-item content key,
/// blob refs, face-set, and strip-order key all ride inside it, and crypto-shred stays "delete the sidecar +
/// the blobs."
///
/// WHY per-item (ADR-0008): the single `journal.enc` was a read-modify-write of one shared file on every
/// mutation — O(N) per write, O(N²) across a burst — and a single corruption point for the whole table. The
/// blobs were already per-item sealed files (`<id>.orig.enc`, `.render.enc`, `.thumb.enc`); only the metadata
/// index was monolithic. Splitting it to one sidecar per item makes every single-item write O(1), removes the
/// shared file (so writes for different items never contend), and isolates a torn write to one item.
///
/// ATOMICITY (ADR-0008 §Atomicity): the sidecar is the COMMIT MARKER. The store writes the three blobs first
/// and the sidecar LAST, via `upsert`, which temp-writes then atomically renames. A torn write (blobs, no
/// sidecar) leaves orphan blobs that `reconcile` deletes; a sidecar referencing a missing blob is dropped on
/// `reconcile`. Per-item crash atomicity, no global lock.
struct PocketJournal {
    /// The store directory the sidecars live in (alongside the per-item blobs). The sidecar journal works off
    /// the directory, not a single hardcoded file URL — the `<id>.meta.enc` naming is the only coupling.
    let directory: URL
    let storeKey: SymmetricKey

    /// The sidecar suffix. A `*.meta.enc` file is a metadata sidecar; every other `*.enc` is a blob.
    static let sidecarSuffix = ".meta.enc"

    private func sidecarURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id)\(Self.sidecarSuffix)")
    }

    /// Every record: enumerate `*.meta.enc`, decrypt + decode each. Order is NOT defined here — the store sorts
    /// by `effectiveOrder`. A sidecar that fails to decode throws loud (`journalCorrupt`) — no silent skip.
    func load() throws -> [PocketRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var records: [PocketRecord] = []
        for name in names where name.hasSuffix(Self.sidecarSuffix) {
            let ciphertext = try Data(contentsOf: directory.appendingPathComponent(name))
            let plaintext = try BlobCrypto.open(ciphertext, with: storeKey)
            do { records.append(try JSONDecoder().decode(PocketRecord.self, from: plaintext)) }
            catch { throw StoreError.journalCorrupt }
        }
        return records
    }

    /// One item by id — decrypt JUST `<id>.meta.enc` (O(1)). Returns nil if the sidecar is absent (the item was
    /// shredded, or never committed). The single-item store methods use this instead of `load().first(where:)`,
    /// so a keep / reorder / face-fix touches one small file, not the whole table.
    func loadOne(_ id: UUID) throws -> PocketRecord? {
        let url = sidecarURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let plaintext = try BlobCrypto.open(try Data(contentsOf: url), with: storeKey)
        do { return try JSONDecoder().decode(PocketRecord.self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    /// Write ONLY `<record.id>.meta.enc` (O(1)). Atomic: seal to a temp file, then atomic rename — so a reader
    /// never sees a half-written sidecar, and a crash mid-write leaves either the old sidecar or the new one,
    /// never a torn one. Sets `NSFileProtectionComplete` + `isExcludedFromBackup`, exactly as the old whole-file
    /// `save` did on `journal.enc` — the security posture is identical, only the physical form changed.
    func upsert(_ record: PocketRecord) throws {
        let plaintext = try JSONEncoder().encode(record)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        // Shared at-rest primitive (issue #449): `NSFileProtectionComplete` + backup exclusion, atomically.
        // The helper's `.atomic` write (temp file then rename) is the atomicity the commit marker relies on.
        try FileProtection.writeProtected(ciphertext, to: sidecarURL(record.id))
    }

    /// Crypto-shred the item's metadata: delete `<id>.meta.enc`. The wrapped content key lived inside it, so it
    /// is gone with the file — the blobs are now unrecoverable (the store deletes them too). Idempotent: a
    /// missing sidecar is a no-op (the item was already shredded).
    func remove(_ id: UUID) throws {
        let url = sidecarURL(id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Migration off the monolithic journal (ADR-0008 §Migration)

    /// The legacy whole-file journal name. Retained only so migration can find and retire it.
    static let legacyJournalName = "journal.enc"

    /// One-time, crash-safe migration from the monolithic `journal.enc` to per-item sidecars (ADR-0008). If a
    /// legacy journal exists, decode it whole, write one `<id>.meta.enc` per record (idempotent — an id whose
    /// sidecar already exists is skipped, so a re-run after a mid-migration crash continues where it left off),
    /// then delete `journal.enc`. The journal is removed ONLY after every sidecar is written, so a crash before
    /// that point re-runs the migration; a crash after it is a clean no-op (no legacy file to find). A no-op if
    /// no legacy journal is present.
    func migrateLegacyJournalIfPresent() throws {
        let legacyURL = directory.appendingPathComponent(Self.legacyJournalName)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return }
        let plaintext = try BlobCrypto.open(try Data(contentsOf: legacyURL), with: storeKey)
        let records: [PocketRecord]
        do { records = try JSONDecoder().decode([PocketRecord].self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
        for record in records where !FileManager.default.fileExists(atPath: sidecarURL(record.id).path) {
            try upsert(record)
        }
        // All sidecars are on disk; retiring the journal is now safe (a crash here just re-runs the no-op).
        try FileManager.default.removeItem(at: legacyURL)
    }
}

/// The strip-order arithmetic (issue #153 item 2). The order space is the `createdAt` TIMESTAMP space, so legacy
/// unkeyed records (sorted by `createdAt`) and new keyed records compare in one total order with no seam. Pure
/// math — no I/O — so the store delegates to it and the layout tests pin it.
enum PocketOrder {
    /// The gap left after the latest existing order when APPENDING a fresh capture, in the timestamp space.
    /// One second is wide relative to any midpoint-splice resolution we need within a single review session.
    static let appendStride: Double = 1.0

    /// The order for a new END-OF-STRIP append: just past the largest effective order present (or, on an empty
    /// pocket, the supplied `now` so a first capture sits at "now" in the shared timestamp space). `existing`
    /// is every current record's effective order.
    static func appendOrder(after existing: [Double], now: Double) -> Double {
        (existing.max() ?? now) + appendStride
    }

    /// The order that SPLICES strictly between `lower` and `upper` (the midpoint). Used when a take-back inserts
    /// a returning print between two neighbours in the strip. When there is no neighbour on a side the caller
    /// passes `nil`, and we step a full stride off the present one so the splice lands just outside it:
    ///   - both nil (empty strip)  -> `fallback` (the centre's own order, or `now`)
    ///   - only `lower`            -> `lower + appendStride`  (splice after the last item)
    ///   - only `upper`            -> `upper - appendStride`  (splice before the first item)
    ///   - both present            -> `(lower + upper) / 2`   (dead between the neighbours)
    static func spliceOrder(between lower: Double?, and upper: Double?, fallback: Double) -> Double {
        switch (lower, upper) {
        case let (l?, u?): return (l + u) / 2
        case let (l?, nil): return l + appendStride
        case let (nil, u?): return u - appendStride
        case (nil, nil): return fallback
        }
    }
}
