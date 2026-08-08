import CoreGraphics
import Foundation

/// One keep-or-obscure verdict for a person-track across a clip (PROTOCOL §8.15).
/// A track is kept clear ONLY when confidently recognised; anything short of that is obscured.
enum VideoTrackVerdict: String, Codable, Equatable, Sendable {
    case keep
    case obscure
}

/// One detection of a track in a single frame — the compact Pass-1 observation (no pixels).
/// `associationAmbiguous` marks a crossing / identity-ambiguity span that was provisionally obscured
/// until identity re-established (backtrack-corrected in the final decision map before Pass 2 writes).
struct VideoTrackObservation: Codable, Equatable, Sendable {
    let frameIndex: Int
    let rect: CGRect
    let isMatch: Bool
    let similarity: Double
    let personID: UUID?
    let personName: String?
    /// True when Pass-1 association could not be sure which track this detection continued (crossing /
    /// near-tie IoU). Those frames stay provisionally obscured until the track's identity re-establishes;
    /// once it does, Pass-1 backtrack-corrects them to the track's final verdict before Pass 2 runs.
    let associationAmbiguous: Bool
}

/// One person-track across the whole clip: observations + the final whole-clip verdict.
struct VideoTrack: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var observations: [VideoTrackObservation]
    /// Set when `verdict == .keep` — the roster person the track matched. Nil when obscured.
    var personID: UUID?
    var personName: String?
    var verdict: VideoTrackVerdict
    /// Show-anyway = A (#669): editorial whole-clip reveal for develop-to-Photos (stills parity). Clears
    /// the track in the re-render WITHOUT minting / asserting a roster identity. Stream publish re-obscures
    /// editorial reveals (Layer-2 consent hard). OPTIONAL (`nil` = false) so pre-#669 timelines decode cleanly.
    var editorialReveal: Bool? = nil

    /// Frame indices where this track was present.
    var frameIndices: Set<Int> { Set(observations.map(\.frameIndex)) }

    /// The verdict for a frame this track was OBSERVED on. Fail-closed whole-clip rule (PROTOCOL §8.15):
    /// an obscure track blurs every frame; a keep / editorial-reveal track stays clear EXCEPT on frames
    /// that remain association-ambiguous after backtrack (unresolved crossing spans).
    ///
    /// NOT THE BLUR SEAM, AND DELIBERATELY SO (A67). `false` here means EITHER "observed and cleared" OR
    /// "this track has no observation on that frame", and those two are not the same fact — the second is
    /// the detector failing to decide, which must fail CLOSED. This method cannot express that difference
    /// because it has no box to hand back. `obscuringBox(onFrame:)` is the authority on what Pass 2 blurs;
    /// everything that renders pixels goes through it. This stays a per-observation predicate because that
    /// is all its callers (`faces(onFrame:)`, the poster's field rules) ever ask it about — they have
    /// already established there IS an observation before they call.
    func shouldObscure(onFrame frameIndex: Int) -> Bool {
        guard let obs = observations.first(where: { $0.frameIndex == frameIndex }) else { return false }
        if editorialReveal == true { return obs.associationAmbiguous }
        if verdict == .obscure { return true }
        return obs.associationAmbiguous
    }

    /// How many un-observed frames this track's last known box is held across AFTER its last sighting (A67).
    ///
    /// The same flicker tolerance `FaceStabilizer.maxMisses` uses on the live preview, and the same value
    /// (2), arrived at independently for the same reason: a one- or two-frame detector drop is the common
    /// failure, and at 30 fps two frames is ~67 ms, over which a face does not travel far enough to leave
    /// its own box. The stabiliser itself is NOT reused — that file is live-preview-only and stateful; the
    /// render lane needs a pure function of a sealed timeline. Only the idea is shared.
    ///
    /// IT NOW GOVERNS THE TRAILING EDGE ONLY, and that is deliberate. A gap INSIDE a track's span is held
    /// however long it is (see `obscuringBox`); this bounds only the frames past the last sighting, where
    /// there is no evidence the person is still in shot at all. Leaving it at 2 there is what keeps the
    /// fail-closed synthetic whole-frame track — one observation, no span — from covering the whole picture
    /// for a second and a half over a single detector hiccup, and what keeps the trailing edge exactly as it
    /// has always behaved.
    static let maxHeldMisses = 2

    /// The box this track contributes to the obscure set on `frameIndex`, or nil when it contributes none.
    /// THE ONE AUTHORITY ON WHAT GETS BLURRED — both `blurBoxes` overloads are defined in terms of it, so
    /// the render movie and the Live Photo poster can never disagree about which boxes exist.
    ///
    /// A67 — FAIL-CLOSED ON A MISSED FRAME. On a frame this track WAS observed on, the verdict decides, as
    /// before. On a frame it was NOT, the pipeline did not decide anything: the detector simply did not
    /// find this face this time. That used to yield no box and therefore no blur, so a frame the detector
    /// missed shipped the face in the clear — the exact inversion of "if it cannot decide, it obscures".
    ///
    /// TWO KINDS OF MISSED FRAME, AND THEY ARE NOT THE SAME FACT.
    ///
    ///   * INSIDE THE SPAN — a frame with observations both before AND after it. The person is demonstrably
    ///     in shot: the detector found them earlier and finds them again later, so the only thing that
    ///     happened here is that it lost them for a moment. The box is held for the WHOLE gap, however long,
    ///     which is what PROTOCOL §8.15 asks for — "stays obscured for the entire span it is present".
    ///     Carl's own footage had a 19-frame gap against a bound of 2, so about a fifth of a clip shipped a
    ///     person the system HAD found, in the clear.
    ///   * PAST THE LAST SIGHTING — nothing says they are still there. Bounded at `maxHeldMisses`, unchanged.
    ///
    /// "HOWEVER LONG" IS BOUNDED BY THE ANALYSER, NOT BY THIS FUNCTION, and the two only work together.
    /// `VideoTrackAnalyser.trackExpiryFrames` closes a track the detector has not seen for a while, so a
    /// person seen at frame 0 and again at frame 900 is no longer ONE track with an 899-frame hole — it is
    /// two tracks, and neither has an interior gap longer than the horizon. Without the expiry this hold
    /// would blur a stale box across those 899 frames.
    ///
    /// STRICTLY MORE OBSCURED, NEVER LESS. The hold only ever ADDS a box where there was none: an observed
    /// frame takes the unchanged verdict path, and the hold is refused for any track that would not have
    /// blurred anyway (a keep track, an editorial reveal), so no face that was previously shown clear is
    /// newly covered and no face that was previously covered is newly shown. It does not resize, reshape or
    /// grow the box — the held rect is the previous rect verbatim.
    func obscuringBox(onFrame frameIndex: Int) -> CGRect? {
        if let obs = observations.first(where: { $0.frameIndex == frameIndex }) {
            return shouldObscure(onFrame: frameIndex) ? obs.rect : nil
        }
        // No observation on this frame. Hold ONLY for a track that is obscured for the whole clip — a keep
        // track contributes no blur on the frames it IS seen on, so holding it would newly cover a
        // recognised face, which is a change in the wrong direction even though it obscures more.
        guard verdict == .obscure, editorialReveal != true else { return nil }
        // `last(where:)` searches from the end, so the usual case (a gap right after the track's most
        // recent observation) resolves immediately. Observations are appended in ascending frame order by
        // `VideoTrackAnalyser`, and every transform applied to them since is order-preserving.
        guard let held = observations.last(where: { $0.frameIndex < frameIndex }) else { return nil }
        // INSIDE THE SPAN — observations both sides, so the person was there and the detector blinked.
        // `observations.last` is the highest frame index for the same ascending-order reason.
        if let lastSeen = observations.last?.frameIndex, frameIndex < lastSeen { return held.rect }
        // PAST THE LAST SIGHTING — the trailing bound, exactly as before.
        return frameIndex - held.frameIndex <= Self.maxHeldMisses ? held.rect : nil
    }
}

/// The compact Pass-1 decision map persisted with the video pocket item so loupe corrections (#669 family)
/// and the attention badge (#668) can target whole tracks. OPTIONAL on `PocketRecord` — legacy / still
/// sidecars decode with nil. Privacy-inert review metadata inside the already-encrypted sidecar: opaque
/// person ids + geometry, no embeddings, no cleartext pixels.
struct VideoTrackTimeline: Codable, Equatable, Sendable {
    var tracks: [VideoTrack]
    /// Roster-version stamp the render was computed against (PROTOCOL §8.16). Optional until the
    /// develop-time re-check lands; nil means "no stamp — always eligible for re-render".
    var rosterVersionStamp: String? = nil

    /// Boxes to blur on a given frame, derived from the final (backtrack-corrected) track verdicts, in the
    /// movie's NATIVE (undisplayed) pixel space — the raw `naturalSize` frame, before `preferredTransform`.
    ///
    /// FOR PASS 2 ONLY. Pass 2 obscures the frames exactly as the decoder hands them over — native, unrotated —
    /// and hands the rotation to the writer (`writerInput.transform`), so native boxes on native frames is the
    /// correct pairing there and must stay. Anything obscuring an ALREADY-UPRIGHT image (the Live Photo poster)
    /// needs `blurBoxes(onFrame:nativeSize:transform:)` instead — passing these boxes to a rotated image is a
    /// 90-degree mismatch on every portrait clip.
    /// Includes boxes HELD across a frame the detector missed (A67) — see `VideoTrack.obscuringBox`.
    func blurBoxes(onFrame frameIndex: Int) -> [CGRect] {
        tracks.compactMap { $0.obscuringBox(onFrame: frameIndex) }
    }

    /// Highest Pass-1 frame index across all tracks (nil when the timeline has no observations).
    var maxFrameIndex: Int? {
        tracks.flatMap(\.observations).map(\.frameIndex).max()
    }

    /// How often the detector dropped a track it was mid-way through following — the size of the A67
    /// fail-open, measured rather than assumed. Diagnostic only: nothing renders off these numbers.
    struct MissedFrameStats: Equatable, Sendable {
        /// Tracks in the timeline.
        var trackCount = 0
        /// Frames Pass 1 saw (`maxFrameIndex + 1`).
        var frameCount = 0
        /// (track, frame) pairs strictly INSIDE a track's span with no observation — i.e. the track was
        /// seen before AND after, so the person was demonstrably there and the detector missed them. The
        /// honest measure of the defect: every one of these shipped a face in the clear.
        var missedTrackFrames = 0
        /// Longest single run of consecutive interior misses on any one track.
        ///
        /// EVERY INTERIOR RUN IS NOW FULLY COVERED, so this no longer says "how much is left" — it says how
        /// hard the detector had to be carried. It is also CAPPED by `VideoTrackAnalyser.trackExpiryFrames`
        /// by construction: a longer gap is no longer one track. Read `expiredTrackCount` on the analyser
        /// when the question is whether that horizon is biting.
        var longestGap = 0
        /// (track, frame) pairs the A67 hold puts a box on — the blast radius of the fix. Larger than
        /// `missedTrackFrames` by the frames held just past a track's last observation.
        var heldTrackFrames = 0
    }

    /// Walk the sealed timeline and count missed frames. O(tracks x frames) with set lookups.
    func missedFrameStats() -> MissedFrameStats {
        guard let maxFrame = maxFrameIndex else { return MissedFrameStats() }
        var stats = MissedFrameStats(trackCount: tracks.count, frameCount: maxFrame + 1)
        for track in tracks {
            let seen = track.frameIndices
            guard let firstSeen = seen.min(), let lastSeen = seen.max() else { continue }
            let holds = track.verdict == .obscure && track.editorialReveal != true
            var lastObserved: Int?
            var run = 0
            for frame in 0...maxFrame {
                if seen.contains(frame) {
                    lastObserved = frame
                    run = 0
                    continue
                }
                if frame > firstSeen, frame < lastSeen {
                    stats.missedTrackFrames += 1
                    run += 1
                    stats.longestGap = max(stats.longestGap, run)
                } else {
                    run = 0
                }
                // MIRRORS `VideoTrack.obscuringBox` EXACTLY, and is spelled out rather than delegated to it
                // so this stays O(1) per frame — `obscuringBox` scans a track's observations, and calling it
                // here would turn an O(tracks x frames) diagnostic into O(tracks x frames x observations).
                // Interior: held for the whole gap. Past the last sighting: the trailing bound.
                if holds, let last = lastObserved,
                   frame < lastSeen || frame - last <= VideoTrack.maxHeldMisses {
                    stats.heldTrackFrames += 1
                }
            }
        }
        return stats
    }

    /// Map a scrub time on the render movie to the nearest Pass-1 frame index.
    /// Uses decode-order indices (same as Pass 1/2). Treats `maxFrameIndex + 1` as the
    /// frame count so `time / duration` lands on the expected sample (e.g. 2s of a 3s /
    /// 90-frame clip → frame 60). Empty timelines return nil.
    func nearestFrameIndex(timeSeconds: Double, durationSeconds: Double) -> Int? {
        guard let maxFrame = maxFrameIndex else { return nil }
        guard durationSeconds > 0, timeSeconds.isFinite, durationSeconds.isFinite else { return 0 }
        let fraction = min(max(timeSeconds / durationSeconds, 0), 1)
        let frameCount = maxFrame + 1
        let raw = Int((fraction * Double(frameCount)).rounded(.down))
        return min(max(raw, 0), maxFrame)
    }

    /// Track-backed `FaceRecord`s present on a specific Pass-1 frame — the mid-clip scrub surface (#679).
    /// Same upright mapping as `posterFaces` (preferredTransform + origin normalize). Empty when no track
    /// has an observation on `frameIndex` (honest empty state for "person enters at 2s").
    func faces(onFrame frameIndex: Int, nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let mapping = Self.displayMapping(nativeSize: nativeSize, transform: transform)
        return tracks.compactMap { track -> FaceRecord? in
            guard let obs = track.observations.first(where: { $0.frameIndex == frameIndex }) else { return nil }
            let mapped = obs.rect.applying(mapping)
            let editorial = track.editorialReveal == true
            let kept = (track.verdict == .keep || editorial) && !track.shouldObscure(onFrame: frameIndex)
            let identified = kept && !editorial && track.verdict == .keep
            return FaceRecord(
                id: track.id,
                rect: mapped,
                isMatch: identified,
                isHidden: !kept,
                source: "detected",
                shape: "rect",
                name: identified ? track.personName : nil,
                personID: identified ? track.personID : nil,
                editorialReveal: editorial ? true : nil,
                // AI4 dev diagnostic: the track observation's cosine on this frame, match-gated like the name,
                // so a video marker shows the score after the name in a developer build.
                similarity: identified ? obs.similarity : nil)
        }
    }

    /// Boxes to blur on a given frame in the movie's UPRIGHT DISPLAY space — `nativeSize` put through
    /// `transform` and normalized back to a (0,0) origin, the same space `faces(onFrame:nativeSize:transform:)`
    /// and `displaySize(nativeSize:transform:)` speak.
    ///
    /// The overload the Live Photo poster needs. The poster is an already-rotated, already-upright image, so the
    /// native-space `blurBoxes(onFrame:)` above is 90 degrees wrong against it on any portrait clip. Callers
    /// still scale from this extent into their own image's pixels — display space is the movie's, not the
    /// poster's.
    ///
    /// TWO SHARED IMPLEMENTATIONS, WHICH IS THE POINT. The box SET comes from `VideoTrack.obscuringBox` and the
    /// native -> display mapping from `displayMapping`, both of which `faces(onFrame:)` and the native
    /// `blurBoxes` also go through, so no two callers can drift on either question. This used to be written as
    /// `faces(...).filter(\.isHidden)`, which shared the mapping but tied the box set to the MARKER surface;
    /// once the render started holding boxes across missed frames (A67) and markers deliberately did not, that
    /// spelling would have quietly made the poster the one blur path still failing open.
    ///
    /// In practice the hold cannot fire here today: the only caller asks for frame 0, and a hold looks strictly
    /// backwards, so there is never an earlier observation to hold from. This is written to agree with Pass 2
    /// anyway rather than to rely on that.
    func blurBoxes(onFrame frameIndex: Int, nativeSize: CGSize, transform: CGAffineTransform) -> [CGRect] {
        let mapping = Self.displayMapping(nativeSize: nativeSize, transform: transform)
        return tracks.compactMap { $0.obscuringBox(onFrame: frameIndex)?.applying(mapping) }
    }

    /// The one native -> upright-display mapping this type speaks: `transform`, then the translation that puts
    /// the rotated extent back on a (0,0) origin. Everything that maps a native observation rect into display
    /// space goes through this, so `faces(onFrame:)`, `blurBoxes(onFrame:nativeSize:transform:)` and
    /// `displaySize(nativeSize:transform:)` cannot disagree about where a box lands.
    static func displayMapping(nativeSize: CGSize, transform: CGAffineTransform) -> CGAffineTransform {
        let displayRect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        return transform.concatenating(
            CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY))
    }

    /// Upright pixel extent matching `faces(onFrame:nativeSize:transform:)`. Marker
    /// projection must use this space, not a poster's arbitrary cached dimensions.
    static func displaySize(nativeSize: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// Poster-facing `FaceRecord`s from the first frame that has any track observation (usually frame 0).
    func posterFaces(nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let firstFrame = tracks.flatMap(\.observations).map(\.frameIndex).min() ?? 0
        return faces(onFrame: firstFrame, nativeSize: nativeSize, transform: transform)
    }

    /// Apply Show-anyway = A on a whole track (#669): editorial reveal for develop-to-Photos without
    /// asserting roster identity. Returns a new timeline; caller re-renders from the sealed original.
    /// Unknown `trackID` leaves the timeline unchanged (idempotent).
    func applyingEditorialReveal(trackID: UUID) -> VideoTrackTimeline {
        var copy = self
        guard let i = copy.tracks.firstIndex(where: { $0.id == trackID }) else { return copy }
        copy.tracks[i].editorialReveal = true
        copy.tracks[i].verdict = .keep
        // Do not assert identity — Stream consent stays hard (no personID to clear distribute).
        copy.tracks[i].personID = nil
        copy.tracks[i].personName = nil
        return copy
    }

    /// Clear a Show-anyway editorial reveal (re-blur the whole track). Mirrors stills AH33: blurring drops
    /// identity + editorialReveal. Caller re-renders from the sealed original.
    func applyingEditorialObscure(trackID: UUID) -> VideoTrackTimeline {
        var copy = self
        guard let i = copy.tracks.firstIndex(where: { $0.id == trackID }) else { return copy }
        copy.tracks[i].editorialReveal = false
        copy.tracks[i].verdict = .obscure
        copy.tracks[i].personID = nil
        copy.tracks[i].personName = nil
        return copy
    }
}
