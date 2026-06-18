import Foundation

/// A single labelled enrolment capture: the pose it was taken for, the embedding we keep,
/// and the quality signals measured at capture time. Carries NO pixels — the frame that
/// produced these numbers is held in memory only during enrolment and zeroed on confirm
/// (see the capture-quality instrumentation design, Refs #42).
///
/// `score` is Apple's `faceCaptureQuality` (`VNDetectFaceCaptureQualityRequest`), a `0...1`
/// "is this face crop usable" value. It is `-1` when the score is unknown — a legacy
/// capture migrated from the old unlabelled `templates` bag, or a frame Vision could not
/// score. `yaw`/`pitch` are the Vision head-pose estimate (radians) at capture time.
///
/// `variant` is the OPTIONAL eyewear context the capture was taken under (glasses-aware
/// enrolment, Refs #92). `nil` means the mandatory no-glasses BASE set — the canonical recall
/// path, always recorded first. A non-nil value is the user-given name of an additive eyewear
/// pass ("reading glasses", "sunglasses", ...) — extra templates that buy recall for a
/// sometimes-glasses wearer for free, because the `Matcher` already takes the MAX cosine over a
/// person's whole capture set, so an eyewear-variant template simply joins the pool to match
/// against. There is no glasses detector; the variant is the user's explicit, named choice, never
/// auto-inferred. The field is decoded leniently (absent -> `nil`) so pre-#92 rosters load as
/// base captures with no migration.
public struct QualityCapture: Codable, Equatable, Sendable {
    /// Stable per-capture identity (ADR-0007 / PROTOCOL §4.8). The key the encrypted face-crop
    /// sidecar is stored and crypto-shredded under, so the 1:1 capture<->sidecar lifecycle has a
    /// durable handle. Minted at capture time; a pre-feature roster (no `id` key on disk) mints a
    /// fresh id on decode — unique, and stable from the first re-save onward. Pre-feature captures
    /// have no sidecars, so a decode-minted id can never orphan one.
    public let id: UUID
    public let pose: String          // EnrolmentPose name, e.g. "straight"
    public let embedding: Embedding
    public let score: Double         // faceCaptureQuality 0...1; -1 when unknown/legacy
    public let yaw: Double
    public let pitch: Double
    /// When this capture was committed — metadata, not biometric — so template staleness is visible
    /// per capture (ADR-0007: children's faces change; a two-year-old capture must not read like
    /// yesterday's). Decodes leniently: a pre-feature roster (no `capturedAt` key) loads with the
    /// documented `unknownCapturedAt` sentinel, never a fabricated "now".
    public let capturedAt: Date
    /// The eyewear variant this capture belongs to: `nil` for the mandatory no-glasses base set, or a
    /// user-named additive pass (e.g. "reading glasses", "sunglasses"). Never auto-detected.
    public let variant: String?

    /// Whether the eyewear in this capture's pass OCCLUDES THE EYES (sunglasses, ski goggles, anything
    /// opaque over the eye region) — the single most discriminative facial region (Refs #92 / spec §13,
    /// the sunglasses trust tier). `false` for the base no-glasses set and for clear/reading glasses
    /// (the eyes are still visible); `true` only when the user marked the pass as eye-covering. This is
    /// NOT inferred from a typed variant name or detected from pixels — there is no glasses detector and
    /// the free-text variant name is open-ended ("NASA sunglasses", "ski goggles") — it is the user's
    /// explicit one-bit declaration, set when the pass starts. The `Matcher` reads it to hold an
    /// eyes-occluded capture to a STRICTER bar than a bare/reading match, so a sunglasses template can
    /// never wave a stranger through (eyes-occluded captures are less discriminative and so carry more
    /// false-accept risk). Independent of `variant`: the base set is always `false`.
    public let occludesEyes: Bool

    /// Provenance: whether this capture came from a DELIBERATE CORRECTION (a person, in Mode A post-shutter
    /// review or the Mode B lightroom, explicitly re-labelling a wrongly-obscured face as one of their own
    /// roster members) rather than the guided enrolment sweep (PROTOCOL §4.7). The spec's one-bit `source`
    /// provenance: the only two values are enrolled-in-session (`false`) and corrected-from-review (`true`).
    /// `false` for every sweep capture (and every pre-#164 roster, by lenient decode).
    ///
    /// A correction targets a HARDER angle — exactly where false-accepts concentrate (§4.4) — so the
    /// `Matcher` holds a corrected capture to a STRICTER contribution bar (`correctedThreshold`) than a
    /// sweep capture, the same tier mechanism as `occludesEyes`. Independent of `variant` and `occludesEyes`:
    /// a correction can itself be bare or eyes-occluding, and the strictest applicable bar wins.
    public let isCorrection: Bool

    /// INSTRUMENTATION (Signal B, #282): which crop path produced this capture's embedding — `true` for the
    /// ArcFace eye-landmark alignment path, `false` for the square-margin fallback, `nil` when the path was
    /// not recorded (every pre-#282 roster, by lenient decode; the recognition path does not write it here).
    /// It does NOT steer matching today — it is a quality readout: a capture banked on the weaker fallback
    /// crop is a recall risk worth surfacing. Decodes leniently (absent -> `nil`) and is only encoded when
    /// non-nil, so existing rosters stay byte-compatible, exactly like `variant`/`occludesEyes`/`isCorrection`.
    public let eyesAligned: Bool?

    /// The documented "capture date unknown" sentinel: the Unix epoch. Carried by every capture whose
    /// roster pre-dates the `capturedAt` field (lenient decode) and by legacy-bag migrations — the date
    /// genuinely is not known, and the epoch can never be mistaken for a real myClick capture time.
    /// UI renders it as "date not recorded", never as 1 January 1970.
    public static let unknownCapturedAt = Date(timeIntervalSince1970: 0)

    /// Whether `capturedAt` is a real measured time (false for the pre-feature/legacy sentinel).
    public var hasKnownCaptureDate: Bool { capturedAt != Self.unknownCapturedAt }

    public init(id: UUID = UUID(), pose: String, embedding: Embedding, score: Double, yaw: Double,
                pitch: Double, variant: String? = nil, occludesEyes: Bool = false,
                isCorrection: Bool = false, eyesAligned: Bool? = nil, capturedAt: Date = Date()) {
        self.id = id
        self.pose = pose
        self.embedding = embedding
        self.score = score
        self.yaw = yaw
        self.pitch = pitch
        self.variant = variant
        self.occludesEyes = occludesEyes
        self.isCorrection = isCorrection
        self.eyesAligned = eyesAligned
        self.capturedAt = capturedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, pose, embedding, score, yaw, pitch, variant, occludesEyes, isCorrection, eyesAligned, capturedAt
    }

    /// Custom decode so a pre-#92 roster (no `variant` key) loads as a base capture (`nil`) with no
    /// migration, and an empty-string variant normalises to `nil` (defensive — the UI mints non-empty
    /// names, but an empty tag must read as "base", never as an unnamed variant). The `occludesEyes` bit
    /// (spec §13, the sunglasses trust tier) decodes leniently the same way: absent -> `false`, so a
    /// pre-tier roster loads with every capture on the normal (non-stricter) bar with no migration.
    /// The 2026-06-11 sidecar wave's `id` and `capturedAt` decode leniently the same way: a pre-feature
    /// roster (neither key on disk) loads with a freshly-minted id (unique; stable once re-saved) and the
    /// `unknownCapturedAt` sentinel, with no migration.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        capturedAt = try c.decodeIfPresent(Date.self, forKey: .capturedAt) ?? Self.unknownCapturedAt
        pose = try c.decode(String.self, forKey: .pose)
        embedding = try c.decode(Embedding.self, forKey: .embedding)
        score = try c.decode(Double.self, forKey: .score)
        yaw = try c.decode(Double.self, forKey: .yaw)
        pitch = try c.decode(Double.self, forKey: .pitch)
        let rawVariant = try c.decodeIfPresent(String.self, forKey: .variant)
        variant = (rawVariant?.isEmpty == true) ? nil : rawVariant
        occludesEyes = try c.decodeIfPresent(Bool.self, forKey: .occludesEyes) ?? false
        // `isCorrection` decodes leniently the same way (PROTOCOL §4.7): absent -> `false`, so a pre-#164
        // roster loads with every capture as a sweep capture (the non-stricter base/occluded bar) with no
        // migration, exactly like `variant` and `occludesEyes`.
        isCorrection = try c.decodeIfPresent(Bool.self, forKey: .isCorrection) ?? false
        // `eyesAligned` (Signal B, #282) decodes leniently the same way: absent -> `nil`, so a pre-#282 roster
        // loads with the alignment path unrecorded (the honest "we don't know" value), with no migration.
        eyesAligned = try c.decodeIfPresent(Bool.self, forKey: .eyesAligned)
    }

    /// Custom encode that OMITS `variant` for base captures, keeping the on-disk shape byte-identical
    /// to pre-#92 base rosters (no spurious `"variant": null` keys). Only named variants write the key.
    /// Likewise `occludesEyes` and `isCorrection` are only written when `true`, so a base / non-occluding /
    /// sweep capture stays byte-identical to a pre-tier / pre-#164 roster (an absent key decodes back to
    /// `false`).
    /// `id` and `capturedAt` are real per-capture data (not optional flags), so they are always written.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(capturedAt, forKey: .capturedAt)
        try c.encode(pose, forKey: .pose)
        try c.encode(embedding, forKey: .embedding)
        try c.encode(score, forKey: .score)
        try c.encode(yaw, forKey: .yaw)
        try c.encode(pitch, forKey: .pitch)
        try c.encodeIfPresent(variant, forKey: .variant)
        if occludesEyes { try c.encode(occludesEyes, forKey: .occludesEyes) }
        if isCorrection { try c.encode(isCorrection, forKey: .isCorrection) }
        // `eyesAligned` is OPTIONAL telemetry: only written when recorded (non-nil), so a capture that never
        // measured it (a pre-#282 roster, or the recognition path) stays byte-identical to the old shape.
        try c.encodeIfPresent(eyesAligned, forKey: .eyesAligned)
    }

    /// Whether this capture belongs to the mandatory no-glasses base set (the canonical recall path).
    public var isBase: Bool { variant == nil }
}
