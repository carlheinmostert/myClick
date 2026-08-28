import Foundation
import CoreGraphics

/// A frame as the Light Table surface consumes it: a SMALL thumbnail for the strip/table (always held) plus,
/// for frames inside the inspect hydration window, the FULL-RES obscured render hydrated on demand from the
/// encrypted pocket (wave-lazy-render). The original is fetched on demand separately.
///
/// MEMORY MODEL (wave-lazy-render — the rapid-fire-burst crash fix). The old design held a FULL 12-megapixel
/// decoded render (~48 MB) for EVERY frame on the table; a burst accumulated ~28 of them (~3.1 GB) and Jetsam
/// killed the process. Now each frame holds ONLY a `thumbnail` (~400-512 px longest side) at all times; the
/// expensive full render lives in `render` ONLY while the frame is inside the session's hydration window
/// (currentIndex ± `hydrationWindowRadius`), loaded lazily from the pocket and dropped (set to nil — the disk
/// pocket still holds it) as the window moves on. A capture burst is NOT scrolling the table, so newly-captured
/// frames land thumbnail-only and the full renders are never decoded — that is what flattens the burst memory.
struct LightTableFrame: Identifiable {
    let id: UUID
    /// The ALWAYS-HELD small thumbnail (bounded longest side) the strip/table renders. Never the full-res
    /// render — that would re-introduce the burst accumulation. Patched only when the persisted render changes
    /// (a face-fix), where a fresh thumbnail is regenerated from the new render.
    var thumbnail: CGImage
    /// The HYDRATED full-res obscured render, present ONLY while this frame is inside the hydration window.
    /// nil when dehydrated (the pocket on disk still holds the render; dehydrate writes nothing). The loupe's
    /// coordinate math and the animation snapshots read this when present; `displayRender` falls back to the
    /// thumbnail as a brief placeholder while a hydrate is in flight.
    var render: CGImage?
    var state: PocketState
    let createdAt: Date
    var faces: [FaceRecord]
    /// The persistent STRIP ORDER (issue #153 item 2). The session sorts the strip by this and a take-back
    /// splice rewrites it (in memory here + on disk via the store) so the curated order survives a reopen.
    var displayOrder: Double
    /// The opaque Click ids that gave this capture its recognition context (ADR-0014 provenance set), surfaced
    /// from the pocket sidecar. The Publish band rack offers the photographer's streaming Clicks (plus My Photos),
    /// not limited to this provenance set — blur handles missing keys at delivery.
    /// Empty for a legacy or a zero-Click (solo / Normal-Mode) capture.
    var contributingClickIDs: [UUID]
    /// The persisted capture/import mode. Optional because legacy pocket records did not carry it; the
    /// provenance presentation omits an unknown mode instead of making one up.
    var mode: String?
    /// The obscure-style token the persisted render is in (nil = pre-styles legacy). Surfaced from
    /// the sidecar so the session's per-photo style map survives a relaunch.
    var styleToken: String?
    /// Whether the persisted render carries the DEPTH-OF-FIELD option (spec section 4.1).
    /// Surfaced from the sidecar so the session's per-photo DoF set survives a relaunch;
    /// patched by `applyFaceFix` when the option flips.
    var dofApplied: Bool
    /// The durable pre-develop edit op-list (ADR-0035), seeded from the sidecar on load so undo
    /// depth survives relaunch. Runtime checkpoints are NOT held on the frame.
    var editOps: [EditOp]
    /// Whether this frame is a VIDEO (video/Live-Photo spine). Drives the in-loupe playback affordance and, with
    /// `isRendering`, the `.rendering` placeholder tile. `false` for stills.
    var isVideo: Bool
    /// Whether this video frame is a Live Photo (#669) — key-photo loupe control + Live develop path.
    var isLivePhoto: Bool
    /// Loupe key-photo time on the obscured render movie (nil = default full-res shutter / t=0).
    var keyPhotoTimeSeconds: Double?
    /// Whether the current key photo is the full-res shutter still (vs a movie-res scrub pick).
    var keyPhotoIsFullResShutter: Bool
    /// Pass-1 track timeline for video corrections / Show-anyway (#669). Nil for stills.
    var videoTracks: VideoTrackTimeline?
    /// A69/A13 — the render failure this clip last ended on, seeded from the sidecar so the failure survives a
    /// relaunch instead of being forgotten and re-run. Nil = never failed / a later attempt succeeded.
    var renderFailure: String?
    /// How many times in a row this clip failed the SAME way. Two or more is terminal: the app stops retrying it
    /// and says so, and the swipe-up cut is the way out.
    var renderFailureRepeats: Int
    /// A91 — whether a RE-development of this developed clip is still owed, seeded from the pocket journal
    /// (`PocketRecord.reRenderOwed`) so a "Render again" the process died on re-seeds the session's
    /// `reDevelopingIDs` — its developing chrome remounts and the launch drain re-enqueues it.
    var reRenderOwed: Bool

    /// A video whose obscured render movie is still being produced in the background: NOT reviewable, NOT
    /// developable, NOT playable — it shows a content-free placeholder tile until the worker flips it to
    /// `.undecided` (the poster + render movie now exist).
    var isRendering: Bool { state == .rendering }

    init(_ item: PocketItem) {
        id = item.id; thumbnail = item.thumbnail; render = nil; state = item.state
        createdAt = item.createdAt; faces = item.faces; displayOrder = item.displayOrder
        contributingClickIDs = item.clickRefs ?? []
        mode = item.mode
        styleToken = item.styleToken
        dofApplied = item.dof
        editOps = item.editOps
        isVideo = item.isVideo
        isLivePhoto = item.isLivePhoto
        keyPhotoTimeSeconds = item.keyPhotoTimeSeconds
        keyPhotoIsFullResShutter = item.keyPhotoIsFullResShutter
        videoTracks = item.videoTracks
        renderFailure = item.renderFailure
        renderFailureRepeats = item.renderFailureRepeats
        reRenderOwed = item.reRenderOwed
    }

    #if DEBUG
    /// DEV-ONLY memberwise init for the camera-less sim rigs (e.g. `-TeleportSimDemo`), which need a frame with
    /// a known thumbnail + contributing Clicks WITHOUT a backing `PocketItem`. Never used by production.
    ///
    /// `isVideo` is settable (defaulted false — a rig frame is a still unless it says so) because the
    /// publish-time sound line is gated on it (A80): a photo carries no sound and must say nothing, which is
    /// the only thing separating "there is nothing to check" from "we could not check".
    init(id: UUID, thumbnail: CGImage, contributingClickIDs: [UUID], mode: String? = nil,
         styleToken: String? = nil, faces: [FaceRecord] = [], createdAt: Date = Date(),
         isVideo: Bool = false) {
        self.id = id; self.thumbnail = thumbnail; self.render = nil; self.state = .undecided
        self.createdAt = createdAt; self.faces = faces; self.displayOrder = 0
        self.contributingClickIDs = contributingClickIDs
        self.mode = mode
        self.styleToken = styleToken
        self.dofApplied = false
        self.editOps = []
        self.isVideo = isVideo
        self.isLivePhoto = false
        self.keyPhotoTimeSeconds = nil
        self.keyPhotoIsFullResShutter = true
        self.videoTracks = nil
        self.renderFailure = nil
        self.renderFailureRepeats = 0
        self.reRenderOwed = false
    }
    #endif

    /// The image to DISPLAY for this frame: the hydrated full render if it is in-window, else the always-held
    /// thumbnail as a placeholder. Never the raw original (privacy / fail-closed). Coordinate math must NOT use
    /// this — it must measure against the FULL-RES extent (see the loupe's `displayedImage`); this is for the
    /// strip plate's plain `Image` only.
    var displayRender: CGImage { render ?? thumbnail }

    var isKept: Bool { state == .stamped }
}

/// Bridges the store's string-typed FaceRecord and the UI's enum-typed ReviewFace. The recognised person's
/// NAME (AH27) crosses both ways here so it survives persist + reopen: without it the loupe caption never drew
/// for a face seeded from the pocket (the name was silently dropped at persist time).
enum FaceBridge {
    static func record(from f: ReviewFace) -> FaceRecord {
        FaceRecord(// Persist the face's stable id so a reopened frame seeds the SAME ReviewFace.id (AH25) — this is
                   // what lets a just-placed strip mask stay SELECTED on auto-open (its returned id matches the
                   // reopened face), so the loupe's move/resize/delete handles draw.
                   id: f.id,
                   rect: f.rect, isMatch: f.isMatch, isHidden: f.isHidden,
                   source: f.source == .manual ? "manual" : "detected",
                   shape: f.shape == .ellipse ? "ellipse" : "rect",
                   // Persist the captured name only for a recognised match; nil keeps a stranger/manual blur
                   // nameless (and a legacy sidecar decodes to nil all the same). AH27.
                   name: (f.isMatch && !f.name.isEmpty) ? f.name : nil,
                   // Persist the REAL server person id only for a recognised match — the key the publish/
                   // distribute path resolves each child's per-Click sharing consent under. nil for a stranger/
                   // manual blur (so the shared-copy masker leaves it obscured, fail-closed); a re-blurred face
                   // already had its id cleared by `setHidden`, so `isMatch` is false here too.
                   personID: f.isMatch ? f.personID : nil,
                   // Persist the removal flag (true ONLY when erased — nil otherwise, like name/personID) so an
                   // erased stranger stays erased across a relaunch and the develop-time provenance stamp counts
                   // them (Obscure Styles spec section 4.2).
                   isRemoved: f.isRemoved ? true : nil,
                   editorialReveal: f.editorialReveal ? true : nil,
                   // AI4 dev diagnostic: persist the cosine match score only for a match (nil for a stranger /
                   // manual blur / head fallback), the same match-gated idiom as name/personID, so the reopened
                   // marker can show it after the name in a developer build. Privacy-inert; never in the photo.
                   similarity: f.isMatch ? f.similarity : nil,
                   // G10 — persist the identification-floor refusal (true only, nil otherwise — the isRemoved
                   // idiom) so a reopened frame's menus withhold names and word the "Too far away" line
                   // exactly as the live capture did. Sealed, never re-derived from the rect (ruling R6).
                   belowSizeFloor: f.belowSizeFloor ? true : nil,
                   // G12 — persist the backfilled-frame flag (true only, same idiom) so a reopened video
                   // marker's dev caption still reads `bf` rather than resurrecting a noise cosine.
                   backfilled: f.backfilled ? true : nil)
    }
    static func face(from r: FaceRecord) -> ReviewFace {
        ReviewFace(rect: r.rect, isMatch: r.isMatch, isHidden: r.isHidden,
                   source: r.source == "manual" ? .manual : .detected,
                   shape: r.shape == "ellipse" ? .ellipse : .rect,
                   // Restore the recognised name (legacy nil -> empty), so `caption(for:)` draws it under the
                   // marker on the loupe and the strip for a face reopened from the pocket. AH27.
                   name: r.name ?? "",
                   // Restore the persisted stable id; a legacy record with no id (nil) gets a fresh one HERE, so
                   // every face has a non-nil id from its first reopen and the placed-mask selection works (AH25).
                   id: r.id ?? UUID(),
                   // Restore the REAL server person id (legacy nil stays nil → an unidentified face the masker
                   // leaves obscured, fail-closed). Separate from the review `id` restored just above.
                   personID: r.personID,
                   // Restore the removal flag (legacy nil -> false) so a reopened frame keeps its erased strangers.
                   isRemoved: r.isRemoved ?? false,
                   editorialReveal: r.editorialReveal == true,
                   // AI4 dev diagnostic: restore the cosine match score (legacy nil stays nil → the name alone)
                   // so the loupe caption can show it after the name in a developer build.
                   similarity: r.similarity,
                   // G10 — restore the sealed identification-floor flag (legacy nil -> false: a record sealed
                   // before the floor existed was scored under the old rule and words its menus as before).
                   belowSizeFloor: r.belowSizeFloor == true,
                   // G12 — restore the backfilled-frame flag (legacy nil -> false) so the dev caption's `bf`
                   // survives persist + reopen exactly as the score it stands in for would have.
                   backfilled: r.backfilled == true)
    }
}

/// AI4 — the plain-English STRENGTH WORD that follows the cosine match score in a face marker's caption (the
/// word in "mary anne (0.66) · very strong"). A single source of truth for the score -> word banding, so the
/// strip and the loupe (and any future surface) can never disagree on where a band edge sits.
///
/// These thresholds are a PRESENTATION aid only — they do NOT gate recognition. The recognise/blur decision
/// stays `Matcher.defaultThreshold` inside RecognitionKit; this just translates a raw cosine into a word a
/// parent can read at a glance. The bands (cosine similarity; higher = more certain):
///   - score < 0.50           -> "likely"
///   - 0.50 <= score < 0.62   -> "strong"
///   - score >= 0.62          -> "very strong"
enum RecognitionStrength {
    static func word(forCosine score: Double) -> String {
        if score < 0.50 { return "likely" }
        if score < 0.62 { return "strong" }
        return "very strong"
    }
}

/// AI4 — composes a face marker's caption from the recognised name plus, when a cosine match score is present,
/// the score in brackets to 2 decimal places AND its plain-English strength word (e.g. "mary anne (0.46) ·
/// likely"). Shared by both photo surfaces — the strip (`StripMarkerLayer`) and the loupe (`caption(for:)`) — so
/// the format lives in exactly one place and the two can never drift. The score is a PRODUCTION readout now
/// (un-gated from the old developer-only build flag); it remains purely a SwiftUI overlay and is NEVER written
/// into the saved photo. A face with no stored score (a stranger, a manual blur, a video / legacy face) draws
/// the name alone — graceful absence, never a "(nil)".
enum RecognitionMarkerCaption {
    /// `backfilled` (G12): true for a video marker whose frame the continuity backfill cleared — such a
    /// frame carries NO score (`FaceRecord.similarity` is nil there by construction), and in a developer
    /// build the caption says `bf` where the score would sit, so the surface states WHY the face is clear
    /// instead of printing the frame's own noise cosine beside it (the misleading `Carl (0.16)` reading
    /// that opened the G-series investigation). MYCLICK_DEVELOPER surface only: a release build draws the
    /// name alone on a backfilled frame — graceful absence, exactly as for any other score-less face.
    static func compose(name: String, score: Double?, backfilled: Bool = false) -> String {
        guard !name.isEmpty else { return name }
        #if MYCLICK_DEVELOPER
        if backfilled { return "\(name) (bf)" }
        #endif
        guard let score else { return name }
        return "\(name) (\(String(format: "%.2f", score))) · \(RecognitionStrength.word(forCosine: score))"
    }
}

/// AI4 — the founder-approved copy for the tap-to-explain popup that a face marker's match score presents. Held
/// in one place so the strip and the loupe show identical wording. `{name}` is filled with the recognised
/// person's name, or "this person" when a name isn't known (graceful fallback, never an empty subject).
enum RecognitionScoreExplanation {
    static let title = "What the number means"
    static func message(forName name: String?) -> String {
        let subject = (name?.isEmpty == false) ? name! : "this person"
        return "How sure myClick is this is \(subject), from 0 to 1. Higher = more certain. "
            + "Recognised faces clear a set bar; below it, a face is blurred."
    }
}

struct ProvenanceOverlaySummary: Equatable {
    /// Exactly one disposition can win for a face. Removal wins first because an erased person is no longer
    /// visible or obscured; then a still-present hidden face is obscured; then a visible match is kept.
    private enum FaceDisposition { case kept, obscured, removed, uncounted }

    let mode: String?
    let style: String
    let kept: Int
    let obscured: Int
    let removed: Int
    let clickNames: [String]
    let timestamp: Date
    /// X57 — the "Taken by <account email>" accountability line for the IN-APP Light Table provenance popups
    /// (band + loupe). The signed-in photographer email is what develop stamps into the file (ADR-0040), but the
    /// review record the LT popup is built from never carried it — so it is resolved LIVE and threaded in here.
    /// `nil` when signed-out / offline (graceful absence, never a placeholder). The stamp-based init (Stream 1-up
    /// pill) leaves this nil because that surface renders its own verbatim-email "Taken by" headline.
    let takenBy: String?

    init(frame: LightTableFrame, clickName: (UUID) -> String?, photographerEmail: String? = nil) {
        switch frame.mode {
        case ProvenanceStamp.Mode.capture.rawValue: mode = "Capture"
        case ProvenanceStamp.Mode.import.rawValue: mode = "Import"
        default: mode = nil
        }
        style = ObscureStyle.displayName(forToken: frame.styleToken ?? ProvenanceStamp.legacyStyleToken)
        var keptCount = 0
        var obscuredCount = 0
        var removedCount = 0
        for face in frame.faces {
            switch Self.disposition(of: face) {
            case .kept: keptCount += 1
            case .obscured: obscuredCount += 1
            case .removed: removedCount += 1
            case .uncounted: break
            }
        }
        kept = keptCount
        obscured = obscuredCount
        removed = removedCount
        var seen = Set<UUID>()
        clickNames = frame.contributingClickIDs.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return clickName(id)
        }
        timestamp = frame.createdAt
        // X57 — the accountability headline, verbatim email, matching the Stream `ProvenanceInfoPill` treatment
        // (`ProvenanceInfoContent.takenByPrefix`), so the two surfaces read identically. Absent when no email.
        takenBy = photographerEmail.map { "\(ProvenanceInfoContent.takenByPrefix) \($0)" }
    }

    private static func disposition(of face: FaceRecord) -> FaceDisposition {
        if face.isRemoved == true { return .removed }
        if face.isHidden { return .obscured }
        if face.isMatch { return .kept }
        return .uncounted
    }

    var accessibilityLabel: String {
        var parts = [String]()
        if let mode { parts.append(mode) }
        parts += [style, "\(kept) kept", "\(obscured) obscured", "\(removed) removed"]
        if !clickNames.isEmpty { parts.append(clickNames.joined(separator: ", ")) }
        parts.append(timestamp.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: ", ")
    }
}

/// The shared presentation gate used by both photo surfaces. Keeping the OFF decision and current-frame
/// binding in a pure seam makes it impossible for strip and loupe to drift while remaining straightforward
/// to test without inspecting SwiftUI implementation text.
enum ProvenanceOverlayPresentation {
    static func strip(isVisible: Bool, frame: LightTableFrame,
                      clickName: (UUID) -> String?,
                      photographerEmail: String? = nil) -> ProvenanceOverlaySummary? {
        summary(isVisible: isVisible, frame: frame, clickName: clickName, photographerEmail: photographerEmail)
    }

    static func loupe(isVisible: Bool, currentFrame: LightTableFrame,
                      clickName: (UUID) -> String?,
                      photographerEmail: String? = nil) -> ProvenanceOverlaySummary? {
        summary(isVisible: isVisible, frame: currentFrame, clickName: clickName,
                photographerEmail: photographerEmail)
    }

    private static func summary(isVisible: Bool, frame: LightTableFrame,
                                clickName: (UUID) -> String?,
                                photographerEmail: String? = nil) -> ProvenanceOverlaySummary? {
        guard isVisible else { return nil }
        return ProvenanceOverlaySummary(frame: frame, clickName: clickName, photographerEmail: photographerEmail)
    }
}
