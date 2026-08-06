// MyClick/Review/LightTable/StillOnlyEditAvailability.swift
//
// SOME LIGHT TABLE EDITS ARE STILLS-ONLY — the ONE pure answer to "may this still-only tool act on THIS frame?".
// Every gated surface reads this; the rule cannot drift between them, and it cannot drift between the two tools
// that share it (PERSON REMOVAL and MANUAL BLUR).
//
// THE ROOT SHAPE, so no reader mistakes either leak for a per-tool bug. `LightTableSession.renderPipeline` is
// CGImage-to-CGImage: a STILL-PIXEL edit re-obscures the still and persists through `applyFaceFix`, which writes
// `renderBlob` + the thumbnail and never names `renderVideoBlob`. `renderVideoBlob` has exactly one writer
// (`PocketStore.setVideoRender`) and one production caller (`VideoRenderWorker.renderOne`). NO STILL-PIXEL EDIT
// EVER ENQUEUES THAT WORKER. So on a Live Photo every such edit rewrites the still half while develop pairs it
// with the movie the edit never touched.
//
// THE ONE EDIT THAT DOES REACH THE MOVIE, and why it is not gated here. `LightTableSession.showAnywayTrack` /
// `obscureTrack` (the strip menu's whole-clip reveal / re-blur, via `setDetectedFaceHidden` ->
// `setVideoTrackHidden`) do not touch still pixels at all: they rewrite the clip's own `videoTracks` timeline —
// the thing that decides who is obscured in the render movie — and then call `requestReRender`, which IS a third
// caller of `VideoRenderWorker.enqueue` (`ViewfinderModel` wires it). There is no still/movie pair left to
// disagree, so that path is deliberately routed AROUND this gate rather than refused by it.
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
// FOCUS JOINED, BUT ON A NARROWER RULE (founder decision, 2026-07-28: "video only — keep Live Photos working").
// Focus is here for a DIFFERENT reason than the two above. It does not leak: like Style it only ever ADDS
// obscuring, so the movie ends up MORE covered than the still, never less. Focus is refused on PLAIN VIDEO
// because it CANNOT RUN there at all — `LightTableSession.setDepthOfField` opens with `store.decryptOriginal`,
// and `originalBlob` is a phantom name never written for a video (`EncryptedPocketStore` :501), so the tool died
// at the last step behind "Couldn't re-render that photo. Nothing was changed." — a storage accident wearing the
// costume of a policy, blaming the photo instead of naming the rule.
//
// A LIVE PHOTO IS DIFFERENT AND MUST STAY AVAILABLE. Live Photos DO get a real `originalBlob`
// (`setLivePhotoShutterStill`), so Focus decrypts and renders the still half exactly as it always has. Refusing
// them would remove a capability that works today, which is why Focus asks `isAvailable(for:)` rather than the
// bare stills-only answer the two leak tools use. This is the whole reason the availability question is
// per-TOOL and not just per-VERDICT.
//
// STILL NOT GATED: Style. It has the identical still/movie divergence and the identical no-leak argument, and
// unlike Focus it RUNS on every media kind — so there is no reachability reason to refuse it either. That leaves
// a provenance-stamp mismatch, a separate, lower-priority decision the founder has not made. Do not widen this
// gate to Style without that decision.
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
        /// brush, `LightTableSession.confirmStripRemoval`).
        case personRemoval
        /// Faces > Face blur — hand-place or hand-edit an obscuring mask (`LightTableSession.placeManualMask`,
        /// `setDetectedFaceHidden`'s STILL path, and the loupe's marker place / select / move / resize / delete
        /// path). A CLIP no longer reaches this gate from the strip's blur toggle: `setDetectedFaceHidden`
        /// branches every video to `setVideoTrackHidden` first, which edits the render movie's own track
        /// timeline and re-enqueues the render — so there is no still/movie pair left to disagree.
        case manualBlur
        /// Focus > Apply Focus — depth-of-field (`LightTableSession.setDepthOfField`). Refused on PLAIN VIDEO
        /// only, because a video has no still `original` to render against; a Live Photo has one and stays
        /// available. See the header note.
        case focus

        /// DOES THIS TOOL STILL WORK ON A LIVE PHOTO? The two LEAK tools say no — their edit rewrites the still
        /// half while develop ships the untreated movie, which publishes a lie. Focus says YES: it renders the
        /// still half exactly as it always has, and adding obscuring to one half of the pair is not a leak.
        /// This is the ONLY axis on which the tools disagree about media; everything else is shared.
        var acceptsLivePhoto: Bool {
            switch self {
            case .personRemoval, .manualBlur: return false
            case .focus:                      return true
            }
        }

        /// THE MOTION REFUSAL (founder voice: plain, warm, honest about the limit). The two leak tools name BOTH
        /// refused media kinds on purpose — a user holding a Live Photo has no way to know the motion half is the
        /// problem unless we say so. Focus must NOT name Live Photos: it still works on them, and a sentence that
        /// refused them would be a lie the gate itself contradicts. One string per tool, defined once, so the
        /// toolbar copy, the session's error banner and the accessibility hint can never disagree with each other
        /// or with the gate.
        var motionRefusalHint: String {
            switch self {
            case .personRemoval:
                return "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
            case .manualBlur:
                return "Photos only for now — a blur you add here wouldn't reach a video, or a Live Photo's motion."
            case .focus:
                return "Photos only for now — Focus needs a still picture to work on, and a video hasn't got one."
            }
        }

        /// The transient, self-clearing case: nothing is reviewable yet, so there is nothing to act against.
        /// Honest that it really does open later — which is exactly why a still-rendering LIVE PHOTO must never
        /// reach this string (see the ordering note on `verdict(isVideo:isLivePhoto:isRendering:)`).
        var renderingRefusalHint: String {
            switch self {
            case .personRemoval: return "This one's still finishing. Removal opens once it's ready."
            case .manualBlur:    return "This one's still finishing. Blur opens once it's ready."
            case .focus:         return "This one's still finishing. Focus opens once it's ready."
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

        /// STRICTLY A STILL — the answer for the two LEAK tools (person removal, manual blur), which refuse a
        /// Live Photo as well as a video. NOT the general answer: Focus accepts a Live Photo, so anything asking
        /// on behalf of a named tool must use `isAvailable(for:)` below. Kept as the bare form because the leak
        /// tools' guards read it dozens of times and "is this a plain, finished still?" is exactly their rule.
        var isAvailable: Bool { self == .available }

        /// IS `tool` ALLOWED ON THIS FRAME? The per-tool answer, and the one any NEW gate should ask. It differs
        /// from `isAvailable` on exactly one verdict — `.livePhoto` — because that is the only media kind the
        /// tools disagree about (see `Tool.acceptsLivePhoto`).
        func isAvailable(for tool: Tool) -> Bool {
            switch self {
            case .available:                     return true
            case .livePhoto:                     return tool.acceptsLivePhoto
            case .video, .rendering, .noPhoto:   return false
            }
        }

        /// The plain-English reason a refused frame carries into the UI for `tool`, or nil when the tool IS
        /// available (an enabled tool has nothing to excuse). A Live Photo returns nil for a tool that accepts
        /// them — it is not refused, so it has nothing to explain.
        func refusalHint(for tool: Tool) -> String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto:            return tool.acceptsLivePhoto ? nil : tool.motionRefusalHint
            case .video:                return tool.motionRefusalHint
            case .rendering:            return tool.renderingRefusalHint
            }
        }

        /// The compact one-line status the pill's L2 tile shows under the tool's name (that line is
        /// `lineLimit(1)` inside a grid cell, so the full sentence rides the transient hint capsule instead).
        /// TOOL-AWARE only because the tools disagree about Live Photos — the WORDS never differ ("Photos only"
        /// is the same true statement about removal, blur and Focus, and a one-line cell has no room to be more
        /// specific). What differs is whether there is a status to show at all: a Live Photo under Focus is not
        /// refused, so it must show the plain On/Off line like any available frame.
        func statusWord(for tool: Tool) -> String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto:            return tool.acceptsLivePhoto ? nil : "Photos only"
            case .video:                return "Photos only"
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

    /// Convenience boolean over `verdict(for:)` for the gates that only need yes/no. STRICTLY-A-STILL — the two
    /// leak tools' rule. A gate acting for a NAMED tool must use `allows(_:for:)` below.
    static func allows(_ frame: LightTableFrame?) -> Bool { verdict(for: frame).isAvailable }

    /// The per-tool yes/no — the form a new gate should reach for. Focus reads this so a Live Photo keeps
    /// working while a plain video is refused before `setDepthOfField` ever tries to decrypt a still that
    /// was never written.
    static func allows(_ frame: LightTableFrame?, for tool: Tool) -> Bool {
        verdict(for: frame).isAvailable(for: tool)
    }
}
