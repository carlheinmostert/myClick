// MyClick/Review/LightTable/StillOnlyEditAvailability.swift
//
// SOME LIGHT TABLE EDITS ARE STILLS-ONLY — the ONE pure answer to "may this still-only tool act on THIS frame?".
// Every gated surface reads this; the rule cannot drift between them, and it cannot drift between the two tools
// that share it (PERSON REMOVAL and MANUAL BLUR).
//
// THE ROOT SHAPE, so no reader mistakes either leak for a per-tool bug. `LightTableSession.renderPipeline` is
// CGImage-to-CGImage: an edit re-obscures the STILL and persists through `applyFaceFix`, which writes
// `renderBlob` + the thumbnail and never names `renderVideoBlob`. `renderVideoBlob` has exactly one writer
// (`PocketStore.setVideoRender`), one production caller (`VideoRenderWorker.renderOne`), and that worker's
// `enqueue` has exactly two callers — the capture seal and the launch drain, both in `ViewfinderModel`. NO EDIT
// OF ANY KIND EVER ENQUEUES THE VIDEO RENDER WORKER. So on a Live Photo every edit rewrites the still half while
// develop pairs it with the movie the edit never touched.
//
// WHY PERSON REMOVAL IS HERE (founder decision, 2026-07-26: "gate it off Live Photos and video for now").
// The removal research (docs/research/2026-07-05-person-removal-ondevice-inpainting.md) scoped v1 to
// "Mode A Light Table only - single photos, per-person action. No video, no Mode B batches yet." NOTHING
// enforced that scope, and on motion media the gap was not a missing feature — it was a LEAK:
//
//   LIVE PHOTO. An erase rewrites the still (`renderBlob`) only, and `developLivePhoto` pairs the erased still
//   with that untreated movie, which `sealableReviewedCopy` then publishes as `.live(still:movie:)`. The
//   recipient sees the person GONE at rest and PRESENT on play. The provenance stamp compounds the lie:
//   `ProvenanceStamp.from(record:)` counts `faces.filter { $0.isRemoved == true }` over that pair, so the stamp
//   asserts a removal the delivered motion does not carry. Worse with a scrubbed key photo —
//   `keyPhotoTimeSeconds != nil` makes develop extract the still FROM the render movie, so the erase is absent
//   from BOTH halves.
//
//   PLAIN VIDEO. The loupe already failed closed (a movie decrypts no still `original`, so `editable` is
//   false), but the FILMSTRIP did not: its centre-plate brush mount hardcoded `editable: true`, so the erase
//   brush and its two-tap confirm were fully reachable and only died deep inside
//   `LightTableSession.confirmStripRemoval` with a generic "Couldn't open that photo to remove someone".
//
// WHY MANUAL BLUR JOINED IT (founder decision, 2026-07-27). Manual blur has the SAME still-only hole, and it is
// WORSE, because of what manual blur IS: the fallback for a person the DETECTOR MISSED. Missed on the still
// means missed by Pass 1, means no track on the movie, means that person carries NO obscuring in the render
// movie either. So a hand-placed mask on a Live Photo leaves them UNOBSCURED AND FULLY VISIBLE in the developed
// and published movie, while the provenance stamp's obscured count includes the mask the user just drew. The
// safety net for failed recognition was itself leaking. On a plain video the tool refused only BY ACCIDENT —
// `store.decryptOriginal` throws on a phantom `originalBlob` — a storage accident wearing the costume of a
// policy, whose message ("Couldn't open that photo to add a blur") blamed the photo instead of naming the rule.
// The gate now refuses video explicitly, BEFORE the decrypt, and says why.
//
// The late failures (`confirmStripRemoval`'s refusal, the manual-blur decrypt throw) deliberately STAY as the
// belt-and-braces backstops — they are the last things standing if a future surface forgets to consult this file.
//
// DELIBERATELY NOT GATED: Focus / depth-of-field and Style. They diverge across the still/movie pair the same
// way, but they do NOT leak — both only ever ADD obscuring, so the movie ends up MORE covered than the still,
// never less. That leaves a provenance-stamp mismatch, which is a separate, lower-priority decision the founder
// has not made. Do not widen this gate to them without that decision.
//
// PURE by design: no SwiftUI, no session, no store. Every media kind is proven off-device
// (`StillOnlyEditAvailabilityTests`), because the Light Table is not simulator-renderable.

import Foundation

enum StillOnlyEditAvailability {

    /// WHICH still-only tool is asking. The media VERDICT is identical for both — that is the whole point of one
    /// predicate — so this selects nothing but the sentence a refusal shows. "We can't remove someone from a
    /// video" is simply not true of a blur, and a sentence shared by both would have to be vague enough to be
    /// true of both, which is how honest copy turns into marketing-speak.
    enum Tool: Equatable {
        /// Edit > Remove — erase a person out of the photo (the loupe's removal overlay, the filmstrip's erase
        /// brush, `LightTableSession.removeStranger` / `confirmStripRemoval`).
        case personRemoval
        /// Faces > Face blur — hand-place or hand-edit an obscuring mask (`LightTableSession.placeManualMask`,
        /// `setDetectedFaceHidden`, and the loupe's marker place / select / move / resize / delete path).
        case manualBlur

        /// THE MOTION REFUSAL (founder voice: plain, warm, honest about the limit). Each names BOTH refused
        /// media kinds on purpose — a user holding a Live Photo has no way to know the motion half is the
        /// problem unless we say so. One string per tool, defined once, so the toolbar copy, the session's
        /// error banner and the accessibility hint can never disagree with each other or with the gate.
        var motionRefusalHint: String {
            switch self {
            case .personRemoval:
                return "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
            case .manualBlur:
                return "Photos only for now — a blur you add here wouldn't reach a video, or a Live Photo's motion."
            }
        }

        /// The transient, self-clearing case: nothing is reviewable yet, so there is nothing to act against.
        /// Honest that it really does open later — which is exactly why a still-rendering LIVE PHOTO must never
        /// reach this string (see the ordering note on `verdict(isVideo:isLivePhoto:isRendering:)`).
        var renderingRefusalHint: String {
            switch self {
            case .personRemoval: return "This one's still finishing. Removal opens once it's ready."
            case .manualBlur:    return "This one's still finishing. Blur opens once it's ready."
            }
        }
    }

    /// What this frame's MEDIA KIND says about running a still-only edit on it. `available` is the only yes.
    enum Verdict: Equatable {
        /// A plain still with a finished render — the one shape these tools are built for.
        case available
        /// A Live Photo. The still half could be edited, but the paired render movie cannot be, and develop ships
        /// the pair — so an edit here would publish a still and a movie that disagree.
        case livePhoto
        /// A plain video. There is no still editing source and no still-edit path in the video render pipeline.
        case video
        /// The obscured render is still being produced in the background (`PocketState.rendering`): there is
        /// nothing reviewable to edit against yet. Fail-closed; a still should never land here.
        case rendering
        /// There is no photo under the tool at all (an empty table, or a target id that no longer resolves).
        /// Refused because fail-closed is the house rule, but it carries NO copy — the limit is "there is
        /// nothing here", not a media-kind rule, and inventing an explanation would be noise.
        case noPhoto

        var isAvailable: Bool { self == .available }

        /// The plain-English reason a refused frame carries into the UI for `tool`, or nil when the tool IS
        /// available (an enabled tool has nothing to excuse).
        func refusalHint(for tool: Tool) -> String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto, .video:    return tool.motionRefusalHint
            case .rendering:            return tool.renderingRefusalHint
            }
        }

        /// The compact one-line status the pill's L2 tile shows under the tool's name (that line is
        /// `lineLimit(1)` inside a grid cell, so the full sentence rides the transient hint capsule instead).
        /// TOOL-INDEPENDENT on purpose: "Photos only" is the same true statement about removal and about blur,
        /// and a one-line cell has no room to be more specific than that.
        var statusWord: String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto, .video:    return "Photos only"
            case .rendering:            return "Still finishing"
            }
        }
    }

    /// THE PREDICATE. Media kind in, verdict out — no session, no I/O, no ordering surprises.
    ///
    /// A Live Photo is checked BEFORE the plain-video and rendering arms so the reason is the DURABLE one: a
    /// still-rendering Live Photo must not be told "still finishing" (which promises the tool will open later),
    /// because it will never open for it. `isLivePhoto` is trusted on its own even if a caller passes
    /// `isVideo: false` — the pocket always sets both, but the gate must not depend on that.
    static func verdict(isVideo: Bool, isLivePhoto: Bool, isRendering: Bool) -> Verdict {
        if isLivePhoto { return .livePhoto }
        if isVideo { return .video }
        if isRendering { return .rendering }
        return .available
    }

    /// Convenience boolean over `verdict(isVideo:isLivePhoto:isRendering:)`.
    static func allows(isVideo: Bool, isLivePhoto: Bool, isRendering: Bool) -> Bool {
        verdict(isVideo: isVideo, isLivePhoto: isLivePhoto, isRendering: isRendering).isAvailable
    }

    /// The Light Table adapter — reads the frame's own media flags and nothing else. Optional-tolerant because
    /// several call sites hold a target that may not resolve (an empty table, a stale id): NO frame means NO
    /// edit, never a fall-through to "available".
    static func verdict(for frame: LightTableFrame?) -> Verdict {
        guard let frame else { return .noPhoto }
        return verdict(isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto, isRendering: frame.isRendering)
    }

    /// Convenience boolean over `verdict(for:)` for the gates that only need yes/no.
    static func allows(_ frame: LightTableFrame?) -> Bool { verdict(for: frame).isAvailable }
}
