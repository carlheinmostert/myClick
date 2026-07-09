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

    /// Frame indices where this track was present.
    var frameIndices: Set<Int> { Set(observations.map(\.frameIndex)) }

    /// Whether Pass 2 should blur this track's box on `frameIndex`. Fail-closed whole-clip rule
    /// (PROTOCOL §8.15): an obscure track blurs every frame; a keep track stays clear EXCEPT on
    /// frames that remain association-ambiguous after backtrack (unresolved crossing spans).
    func shouldObscure(onFrame frameIndex: Int) -> Bool {
        guard let obs = observations.first(where: { $0.frameIndex == frameIndex }) else { return false }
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

    /// Boxes to blur on a given frame, derived from the final (backtrack-corrected) track verdicts.
    func blurBoxes(onFrame frameIndex: Int) -> [CGRect] {
        tracks.compactMap { track in
            guard track.shouldObscure(onFrame: frameIndex),
                  let obs = track.observations.first(where: { $0.frameIndex == frameIndex })
            else { return nil }
            return obs.rect
        }
    }

    /// Poster-facing `FaceRecord`s from the first frame that has any track observation (usually frame 0).
    func posterFaces(nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let firstFrame = tracks.flatMap(\.observations).map(\.frameIndex).min() ?? 0
        let displayRect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        let normalize = CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY)
        return tracks.compactMap { track -> FaceRecord? in
            guard let obs = track.observations.first(where: { $0.frameIndex == firstFrame }) else { return nil }
            let mapped = obs.rect.applying(transform).applying(normalize)
            let kept = track.verdict == .keep && !track.shouldObscure(onFrame: firstFrame)
            return FaceRecord(
                id: track.id,
                rect: mapped,
                isMatch: kept,
                isHidden: !kept,
                source: "detected",
                shape: "rect",
                name: kept ? track.personName : nil,
                personID: kept ? track.personID : nil)
        }
    }
}
