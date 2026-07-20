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

    /// Whether Pass 2 should blur this track's box on `frameIndex`. Fail-closed whole-clip rule
    /// (PROTOCOL §8.15): an obscure track blurs every frame; a keep / editorial-reveal track stays clear
    /// EXCEPT on frames that remain association-ambiguous after backtrack (unresolved crossing spans).
    func shouldObscure(onFrame frameIndex: Int) -> Bool {
        guard let obs = observations.first(where: { $0.frameIndex == frameIndex }) else { return false }
        if editorialReveal == true { return obs.associationAmbiguous }
        if verdict == .obscure { return true }
        return obs.associationAmbiguous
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
    func blurBoxes(onFrame frameIndex: Int) -> [CGRect] {
        tracks.compactMap { track in
            guard track.shouldObscure(onFrame: frameIndex),
                  let obs = track.observations.first(where: { $0.frameIndex == frameIndex })
            else { return nil }
            return obs.rect
        }
    }

    /// Highest Pass-1 frame index across all tracks (nil when the timeline has no observations).
    var maxFrameIndex: Int? {
        tracks.flatMap(\.observations).map(\.frameIndex).max()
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
        let displayRect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        let normalize = CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY)
        return tracks.compactMap { track -> FaceRecord? in
            guard let obs = track.observations.first(where: { $0.frameIndex == frameIndex }) else { return nil }
            let mapped = obs.rect.applying(transform).applying(normalize)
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
    /// native-space `blurBoxes(onFrame:)` above is 90 degrees wrong against it on any portrait clip. Defined in
    /// terms of `faces(...)` rather than repeating the mapping, so this type holds exactly ONE implementation of
    /// the native -> display transform and the two can never drift apart. Callers still scale from this extent
    /// into their own image's pixels — display space is the movie's, not the poster's.
    func blurBoxes(onFrame frameIndex: Int, nativeSize: CGSize, transform: CGAffineTransform) -> [CGRect] {
        faces(onFrame: frameIndex, nativeSize: nativeSize, transform: transform)
            .filter(\.isHidden)
            .map(\.rect)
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
