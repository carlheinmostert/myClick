// MyClick/Review/LightTable/PersonRemovalAvailability.swift
//
// PERSON REMOVAL IS STILLS-ONLY — the ONE pure answer to "may we erase a person out of THIS frame?".
// Every removal surface reads this; the rule cannot drift between them.
//
// WHY THIS EXISTS (founder decision, 2026-07-26: "gate it off Live Photos and video for now").
// The removal research (docs/research/2026-07-05-person-removal-ondevice-inpainting.md) scoped v1 to
// "Mode A Light Table only - single photos, per-person action. No video, no Mode B batches yet." NOTHING
// enforced that scope, and on motion media the gap was not a missing feature — it was a LEAK:
//
//   LIVE PHOTO. An erase rewrites the still (`renderBlob`) only. The paired render MOVIE (`renderVideoBlob`)
//   is never re-rendered — `VideoRenderWorker` has no removal path at all — and `developLivePhoto` pairs the
//   erased still with that untreated movie, which `sealableReviewedCopy` then publishes as
//   `.live(still:movie:)`. The recipient sees the person GONE at rest and PRESENT on play. The provenance
//   stamp compounds the lie: `ProvenanceStamp.from(record:)` counts `faces.filter { $0.isRemoved == true }`
//   over that pair, so the stamp asserts a removal the delivered motion does not carry. Worse with a scrubbed
//   key photo — `keyPhotoTimeSeconds != nil` makes develop extract the still FROM the render movie, so the
//   erase is absent from BOTH halves.
//
//   PLAIN VIDEO. The loupe already failed closed (a movie decrypts no still `original`, so `editable` is
//   false), but the FILMSTRIP did not: its centre-plate brush mount hardcoded `editable: true`, so the erase
//   brush and its two-tap confirm were fully reachable and only died deep inside
//   `LightTableSession.confirmStripRemoval` with a generic "Couldn't open that photo to remove someone".
//
// The late failure inside `confirmStripRemoval` deliberately STAYS as the belt-and-braces backstop — it is the
// last thing standing if a future surface forgets to consult this file.
//
// PURE by design: no SwiftUI, no session, no store. Every media kind is proven off-device
// (`PersonRemovalAvailabilityTests`), because the Light Table is not simulator-renderable.

import Foundation

enum PersonRemovalAvailability {

    /// What this frame's MEDIA KIND says about erasing a person from it. `available` is the only yes.
    enum Verdict: Equatable {
        /// A plain still with a finished render — the one shape removal is built for.
        case available
        /// A Live Photo. The still half could be erased, but the paired render movie cannot, and develop ships
        /// the pair — so erasing here would publish a person who is gone at rest and present on play.
        case livePhoto
        /// A plain video. There is no still editing source and no removal path in the video render pipeline.
        case video
        /// The obscured render is still being produced in the background (`PocketState.rendering`): there is
        /// nothing reviewable to erase against yet. Fail-closed; a still should never land here.
        case rendering
        /// There is no photo under the tool at all (an empty table, or a target id that no longer resolves).
        /// Refused because fail-closed is the house rule, but it carries NO copy — the limit is "there is
        /// nothing here", not a media-kind rule, and inventing an explanation would be noise.
        case noPhoto

        var isAvailable: Bool { self == .available }

        /// The plain-English reason a refused frame carries into the UI, or nil when removal IS available.
        /// One string per reason, defined once below, so the toolbar copy and the accessibility hint can
        /// never disagree with each other or with the gate that produced them.
        var refusalHint: String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto, .video:    return PersonRemovalAvailability.motionRefusalHint
            case .rendering:            return PersonRemovalAvailability.renderingRefusalHint
            }
        }

        /// The compact one-line status the pill's L2 tile shows under the tool's name (that line is
        /// `lineLimit(1)` inside a grid cell, so the full sentence rides the transient hint capsule instead).
        var statusWord: String? {
            switch self {
            case .available, .noPhoto:  return nil
            case .livePhoto, .video:    return "Photos only"
            case .rendering:            return "Still finishing"
            }
        }
    }

    /// THE DISABLED-REMOVE COPY (founder voice: plain, warm, honest about the limit). It names BOTH refused
    /// media kinds on purpose — a user holding a Live Photo has no way to know the motion half is the problem
    /// unless we say so. One string for both cases so the wording cannot drift apart.
    static let motionRefusalHint =
        "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."

    /// The transient, self-clearing case: nothing is reviewable yet, so there is nothing to erase against.
    static let renderingRefusalHint = "This one's still finishing. Removal opens once it's ready."

    /// THE PREDICATE. Media kind in, verdict out — no session, no I/O, no ordering surprises.
    ///
    /// A Live Photo is checked BEFORE the plain-video and rendering arms so the reason is the DURABLE one: a
    /// still-rendering Live Photo must not be told "still finishing" (which promises removal will open later),
    /// because removal will never open for it. `isLivePhoto` is trusted on its own even if a caller passes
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
    /// removal, never a fall-through to "available".
    static func verdict(for frame: LightTableFrame?) -> Verdict {
        guard let frame else { return .noPhoto }
        return verdict(isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto, isRendering: frame.isRendering)
    }

    /// Convenience boolean over `verdict(for:)` for the gates that only need yes/no.
    static func allows(_ frame: LightTableFrame?) -> Bool { verdict(for: frame).isAvailable }
}
