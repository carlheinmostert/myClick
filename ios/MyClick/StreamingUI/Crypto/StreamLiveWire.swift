import CryptoKit
import Foundation
import NotificationCryptoKit

/// PROTOCOL §11.2.3 Live-aggregate wire helper.
///
/// A Live Photo publishes as ONE atomic aggregate carrying BOTH halves. `StreamStillWire` /
/// `StreamVideoWire` build the two `still-component-v1` / `video-component-v1` bodies and
/// `StreamEnvelopeCrypto.sealLive` welds them (+ the pairing facts + each half's digest) into the
/// `live-component-v1`. This helper builds the OTHER §11.2.3 requirement: the ONE whole-pair
/// `observation-sidecar-live-v1` — a single verdict set spanning still + movie under `K_sidecar`.
///
/// It composes (never re-derives) the still + video observation components: it calls the existing
/// `StreamStillWire` / `StreamVideoWire` sidecar encoders — so the per-subject verdict/recipe/region
/// logic lives in exactly ONE place per media kind and can never drift — and lifts each inner
/// observation component into the aggregate sidecar. The aggregate's `media_digest` (field 1) is the
/// whole-pair `SHA-256(still_digest || movie_digest)` that `StreamEnvelopeCrypto` binds in the manifest
/// and `AAD_sidecar`, so the two MUST be computed over the SAME obscured bytes the components carry.
enum StreamLiveWire {

    enum WireError: Error, Equatable, CustomStringConvertible {
        case malformedComponent
        var description: String {
            switch self {
            case .malformedComponent: return "Stream observation-sidecar-live-v1 could not compose a half"
            }
        }
    }

    /// Build `observation-sidecar-live-v1` CBOR: `{0:1, 1:aggregate_media_digest, 2:nonce, 3:gen_digest,
    /// 4:still-observation-component, 5:video-observation-component}`.
    ///
    /// `stillImage` / `movie` MUST be the exact obscured bytes carried by the components handed to
    /// `sealLive` (the shared-copy JPEG + the shared-copy MOV) — the aggregate digest is bound to them.
    static func encodeObservationSidecar(
        stillImage: Data,
        stillCaps: StreamStillWire.MeasuredCaps,
        movie: Data,
        movieCaps: StreamVideoWire.MeasuredCaps,
        faces: [FaceRecord],
        blurredPersonIDs: Set<UUID>,
        timeline: VideoTrackTimeline
    ) throws -> Data {
        // The whole-pair aggregate = SHA-256(still_digest || movie_digest), computed over the SAME obscured
        // bytes the components carry — so it equals the manifest `media_digest` `sealLive` derives.
        let stillDigest = Data(SHA256.hash(data: stillImage))
        let movieDigest = Data(SHA256.hash(data: movie))
        let aggregate = Data(SHA256.hash(data: stillDigest + movieDigest))

        // Reuse the still + video sidecar encoders, then lift each inner observation component (their field 4).
        // Their own field-1 digests / field-2 nonces are discarded — this aggregate carries its own.
        let stillSidecar = try StreamStillWire.encodeObservationSidecar(
            image: stillImage, caps: stillCaps, faces: faces, blurredPersonIDs: blurredPersonIDs)
        let movieSidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: movieCaps, faces: faces, blurredPersonIDs: blurredPersonIDs, timeline: timeline)
        let stillComponent = try liftObservationComponent(stillSidecar)
        let movieComponent = try liftObservationComponent(movieSidecar)

        // Publication-local generation nonce/digest over the aggregate (no biometric), mirroring the still/video
        // sidecars' `SHA-256(media_digest || nonce)` shape.
        var nonceBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, nonceBytes.count, &nonceBytes) == errSecSuccess else {
            throw WireError.malformedComponent
        }
        let nonce = Data(nonceBytes)
        let generationDigest = Data(SHA256.hash(data: aggregate + nonce))

        let sidecar: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(aggregate),
            2: .bstr(nonce),
            3: .bstr(generationDigest),
            4: stillComponent,   // still observation component (StreamStillWire sidecar field 4)
            5: movieComponent,    // video observation component (StreamVideoWire sidecar field 4)
        ])
        return try DeterministicCBOR.encode(sidecar)
    }

    /// Decode a standalone still/video sidecar and lift its inner observation component (field 4).
    private static func liftObservationComponent(_ sidecar: Data) throws -> DeterministicCBOR.Value {
        guard case let .map(map) = try DeterministicCBOR.decode(sidecar),
              let component = map[4],
              case .map = component
        else { throw WireError.malformedComponent }
        return component
    }
}
