import Foundation

/// PROTOCOL §11.2.1 / §11.2.2 still wire — the DECODE half.
///
/// `StreamStillWire` is deliberately split across two modules (ADR-0054 §2.3):
///
/// * **Here, in `NotificationCryptoKit`** — the caps, the codec tag, the wire errors, and
///   `decodeStillComponentJPEG`. Pure Foundation CBOR field extraction, no image framework. This is the
///   half the Notification Service Extension links, so a cold push can turn an opened `still-component-v1`
///   into JPEG bytes in its own process.
/// * **In the app target** (`ios/MyClick/StreamingUI/Crypto/StreamStillWire.swift`) — `MeasuredCaps`,
///   `measureAndValidate`, `encodeStillComponent`, `encodeObservationSidecar`, and the geometry helpers.
///   Those need ImageIO/CoreGraphics and the app's `FaceRecord`, and only the publish path calls them.
///
/// Outer seal for new still publishes is `StreamEnvelopeCrypto` (`stream-envelope-v1` + HKDF keys +
/// Stream-epoch wrap) — same plane as video.
public enum StreamStillWire {

    public static let maxEncodedBytes = 16_777_216
    public static let maxEdge = 16_384

    public enum Codec: UInt64, Equatable {
        case jpeg = 0
        case heic = 1
    }

    public enum WireError: Error, Equatable, CustomStringConvertible {
        case overByteCap(Int)
        case overResolution(width: Int, height: Int)
        case unreadableImage
        case unsupportedCodec
        case malformedComponent
        case malformedSidecar

        public var description: String {
            switch self {
            case let .overByteCap(n): return "Stream still exceeds 16 MiB (\(n) bytes)"
            case let .overResolution(w, h): return "Stream still exceeds 16384 edge (\(w)x\(h))"
            case .unreadableImage: return "Stream still JPEG/HEIC is not readable"
            case .unsupportedCodec: return "Stream still codec must be jpeg or heic"
            case .malformedComponent: return "Stream still-component-v1 malformed"
            case .malformedSidecar: return "Stream observation-sidecar-v1 malformed"
            }
        }
    }

    // MARK: - still-component-v1 (decode)

    public static func decodeStillComponentJPEG(_ data: Data) throws -> Data {
        guard case let .map(map) = try DeterministicCBOR.decode(data) else {
            throw WireError.malformedComponent
        }
        guard case let .uint(kind)? = map[0], kind == 0,
              case let .bstr(image)? = map[1],
              case let .uint(width)? = map[2], width >= 1, width <= UInt64(maxEdge),
              case let .uint(height)? = map[3], height >= 1, height <= UInt64(maxEdge),
              case let .uint(codecRaw)? = map[4], Codec(rawValue: codecRaw) != nil,
              case let .uint(orientation)? = map[5], orientation >= 1, orientation <= 8,
              case .array = map[6],
              case .array = map[7]
        else { throw WireError.malformedComponent }
        guard image.count >= 1, image.count <= maxEncodedBytes else {
            throw WireError.overByteCap(image.count)
        }
        return image
    }
}
