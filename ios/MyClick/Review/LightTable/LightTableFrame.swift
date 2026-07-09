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
    /// The obscure-style token the persisted render is in (nil = pre-styles legacy). Surfaced from
    /// the sidecar so the session's per-photo style map survives a relaunch.
    var styleToken: String?
    /// Whether this frame is a VIDEO (video/Live-Photo spine). Drives the in-loupe playback affordance and, with
    /// `isRendering`, the `.rendering` placeholder tile. `false` for stills.
    var isVideo: Bool
    /// Live Pass 1/2 progress while `isRendering` (nil once flipped to `.undecided`, or before the worker
    /// reports). Overlay UI only — never persisted, never baked into the saved movie.
    var renderProgress: VideoRenderProgress?
    /// Roster-version stamp the current render was computed against (#668 / PROTOCOL §8.16).
    var rosterVersionStamp: String?
    /// Active attention reasons for the per-item badge (#668 / D10).
    var attentionReasons: [AttentionReason]
    /// When the photographer completed tap→read→OK (#668 / D11). Nil blocks develop.
    var attentionAcknowledgedAt: Date?
    /// Whether this video frame is a Live Photo (#669) — key-photo loupe control + Live develop path.
    var isLivePhoto: Bool
    /// Loupe key-photo time on the obscured render movie (nil = default full-res shutter / t=0).
    var keyPhotoTimeSeconds: Double?
    /// Whether the current key photo is the full-res shutter still (vs a movie-res scrub pick).
    var keyPhotoIsFullResShutter: Bool
    /// Pass-1 track timeline for video corrections / Show-anyway (#669). Nil for stills.
    var videoTracks: VideoTrackTimeline?

    /// A video whose obscured render movie is still being produced in the background: NOT reviewable, NOT
    /// developable, NOT playable — it shows a content-free placeholder tile until the worker flips it to
    /// `.undecided` (the poster + render movie now exist).
    var isRendering: Bool { state == .rendering }

    /// Whether this frame needs the attention badge (pure gate projection).
    var needsAttention: Bool {
        AttentionGate.needsAttention(
            state: state,
            reasons: attentionReasons.isEmpty ? nil : attentionReasons,
            acknowledgedAt: attentionAcknowledgedAt)
    }

    init(_ item: PocketItem) {
        id = item.id; thumbnail = item.thumbnail; render = nil; state = item.state
        createdAt = item.createdAt; faces = item.faces; displayOrder = item.displayOrder
        contributingClickIDs = item.clickRefs ?? []
        styleToken = item.styleToken
        isVideo = item.isVideo
        renderProgress = nil
        rosterVersionStamp = item.rosterVersionStamp
        attentionReasons = item.attentionReasons ?? (item.state == .rendering ? [] : [.awaitingReview])
        attentionAcknowledgedAt = item.attentionAcknowledgedAt
        isLivePhoto = item.isLivePhoto
        keyPhotoTimeSeconds = item.keyPhotoTimeSeconds
        keyPhotoIsFullResShutter = item.keyPhotoIsFullResShutter
        videoTracks = item.videoTracks
    }

    #if DEBUG
    /// DEV-ONLY memberwise init for the camera-less sim rigs (e.g. `-TeleportSimDemo`), which need a frame with
    /// a known thumbnail + contributing Clicks WITHOUT a backing `PocketItem`. Never used by production.
    init(id: UUID, thumbnail: CGImage, contributingClickIDs: [UUID], faces: [FaceRecord] = []) {
        self.id = id; self.thumbnail = thumbnail; self.render = nil; self.state = .undecided
        self.createdAt = Date(); self.faces = faces; self.displayOrder = 0
        self.contributingClickIDs = contributingClickIDs
        self.styleToken = nil
        self.isVideo = false
        self.renderProgress = nil
        self.rosterVersionStamp = nil
        self.attentionReasons = [.awaitingReview]
        self.attentionAcknowledgedAt = nil
        self.isLivePhoto = false
        self.keyPhotoTimeSeconds = nil
        self.keyPhotoIsFullResShutter = true
        self.videoTracks = nil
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
                   editorialReveal: f.editorialReveal ? true : nil)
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
                   editorialReveal: r.editorialReveal == true)
    }
}
