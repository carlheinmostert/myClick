import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// PROTOCOL §11.2.1 / §11.2.2 still wire helpers.
///
/// Builds `still-component-v1` + `observation-sidecar-v1`. Outer seal for new still publishes is
/// `StreamEnvelopeCrypto` (`stream-envelope-v1` + HKDF keys + Stream-epoch wrap) — same plane as video.
enum StreamStillWire {

    static let maxEncodedBytes = 16_777_216
    static let maxEdge = 16_384

    enum Codec: UInt64, Equatable {
        case jpeg = 0
        case heic = 1
    }

    struct MeasuredCaps: Equatable {
        let width: Int
        let height: Int
        let codec: Codec
        let orientation: UInt64
    }

    enum WireError: Error, Equatable, CustomStringConvertible {
        case overByteCap(Int)
        case overResolution(width: Int, height: Int)
        case unreadableImage
        case unsupportedCodec
        case malformedComponent
        case malformedSidecar

        var description: String {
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

    // MARK: - Caps

    static func measureAndValidate(image: Data) throws -> MeasuredCaps {
        guard image.count >= 1, image.count <= maxEncodedBytes else {
            throw WireError.overByteCap(image.count)
        }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(image as CFData, srcOpts as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { throw WireError.unreadableImage }

        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width >= 1, height >= 1, width <= maxEdge, height <= maxEdge else {
            throw WireError.overResolution(width: width, height: height)
        }

        let uti = CGImageSourceGetType(src) as String?
        let codec: Codec
        switch uti {
        case "public.jpeg", "public.jpg":
            codec = .jpeg
        case "public.heic", "public.heif":
            codec = .heic
        default:
            // Shared-copy publish path always emits JPEG today; accept JPEG magic as fail-closed fallback.
            if looksLikeJPEG(image) { codec = .jpeg }
            else { throw WireError.unsupportedCodec }
        }

        let orientation = UInt64((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        let clampedOrientation = min(max(orientation, 1), 8)
        return MeasuredCaps(width: width, height: height, codec: codec, orientation: clampedOrientation)
    }

    // MARK: - still-component-v1

    static func encodeStillComponent(image: Data, caps: MeasuredCaps) throws -> Data {
        let clean = pixelRect(x: 0, y: 0, width: caps.width, height: caps.height)
        let identity = affineIdentity()
        let map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(0), // still-kind-v1
            1: .bstr(image),
            2: .uint(UInt64(caps.width)),
            3: .uint(UInt64(caps.height)),
            4: .uint(caps.codec.rawValue),
            5: .uint(caps.orientation),
            6: .array(clean.map { .uint($0) }),
            7: .array(identity.map { .uint($0) }),
        ]
        return try DeterministicCBOR.encode(.map(map))
    }

    static func decodeStillComponentJPEG(_ data: Data) throws -> Data {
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

    // MARK: - observation-sidecar-v1

    static func encodeObservationSidecar(
        image: Data,
        caps: MeasuredCaps,
        faces: [FaceRecord],
        blurredPersonIDs: Set<UUID>
    ) throws -> Data {
        let mediaDigest = Data(SHA256.hash(data: image))
        var generationNonce = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, generationNonce.count, &generationNonce)
        guard status == errSecSuccess else { throw WireError.malformedSidecar }
        let nonceData = Data(generationNonce)
        var genMaterial = Data()
        genMaterial.append(mediaDigest)
        genMaterial.append(nonceData)
        let generationDigest = Data(SHA256.hash(data: genMaterial))

        var tagSet: [UUID] = []
        var seen = Set<UUID>()
        for face in faces {
            if let id = face.personID, !seen.contains(id) {
                seen.insert(id)
                tagSet.append(id)
            }
        }
        tagSet.sort {
            StreamEnvelopeCrypto.Canonical.uuidBytes($0)
                .lexicographicallyPrecedes(StreamEnvelopeCrypto.Canonical.uuidBytes($1))
        }
        let tagIndex = Dictionary(uniqueKeysWithValues: tagSet.enumerated().map { ($0.element, $0.offset) })

        var subjects: [DeterministicCBOR.Value] = []
        for face in faces {
            guard let personID = face.personID, let index = tagIndex[personID] else { continue }
            let keepClear = !face.isHidden && !blurredPersonIDs.contains(personID)
            let verdict: UInt64 = keepClear ? 0 : 1
            let recipeID: UInt64 = keepClear ? 0 : 1
            let rect = normRect(face.rect, width: caps.width, height: caps.height)
            let mask = maskRLE(for: face.rect, width: caps.width, height: caps.height)
            let recipe: DeterministicCBOR.Value = .map([
                0: .uint(1),
                1: .uint(recipeID),
                2: .uint(1),
                3: .map([
                    0: .uint(0),
                    1: .uint(0),
                    2: .uint(0),
                    3: .uint(0),
                    4: .bstr(Data(repeating: 0, count: 16)),
                    5: .uint(recipeID),
                ]),
            ])
            let frame: DeterministicCBOR.Value = .map([
                0: .uint(0),
                1: .uint(0),
                2: .uint(0),
                3: .array(rect.map { .uint($0) }),
                4: mask,
            ])
            subjects.append(.map([
                0: .uint(UInt64(index)),
                1: .uint(verdict),
                2: recipe,
                3: frame,
            ]))
        }

        let clean = pixelRect(x: 0, y: 0, width: caps.width, height: caps.height)
        let identity = affineIdentity()
        let component: DeterministicCBOR.Value = .map([
            0: .uint(0),
            1: .uint(0), // still-kind-v1
            2: .uint(1), // timescale
            3: .uint(0), // duration ticks
            4: .array(clean.map { .uint($0) }),
            5: .uint(caps.orientation),
            6: .array(identity.map { .uint($0) }),
            7: .array(subjects),
        ])

        let sidecar: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(mediaDigest),
            2: .bstr(nonceData),
            3: .bstr(generationDigest),
            4: component,
        ])
        return try DeterministicCBOR.encode(sidecar)
    }

    // MARK: - Geometry

    /// Non-negative 16.16 fixed-point as CBOR uint (upright origin + identity affine).
    static func fixed16(_ value: Int) -> UInt64 {
        UInt64(max(value, 0)) * 65_536
    }

    static func pixelRect(x: Int, y: Int, width: Int, height: Int) -> [UInt64] {
        [fixed16(x), fixed16(y), fixed16(width), fixed16(height)]
    }

    static func affineIdentity() -> [UInt64] {
        [65_536, 0, 0, 65_536, 0, 0]
    }

    private static func normRect(_ rect: CGRect, width: Int, height: Int) -> [UInt64] {
        let w = max(CGFloat(width), 1)
        let h = max(CGFloat(height), 1)
        func q(_ v: CGFloat) -> UInt64 {
            let clamped = min(max(v, 0), 1)
            return UInt64((clamped * 65535).rounded())
        }
        return [
            q(rect.origin.x / w),
            q(rect.origin.y / h),
            q(rect.size.width / w),
            q(rect.size.height / h),
        ]
    }

    /// Minimal closed `mask-rle-v1` covering the face box on an 8×8 grid (alternating 0/1 runs, start at 0).
    private static func maskRLE(for rect: CGRect, width: Int, height: Int) -> DeterministicCBOR.Value {
        let grid = 8
        let w = max(CGFloat(width), 1)
        let h = max(CGFloat(height), 1)
        let x0 = max(0, min(grid - 1, Int((rect.minX / w * CGFloat(grid)).rounded(.down))))
        let y0 = max(0, min(grid - 1, Int((rect.minY / h * CGFloat(grid)).rounded(.down))))
        let x1 = max(x0, min(grid - 1, Int((rect.maxX / w * CGFloat(grid)).rounded(.up)) - 1))
        let y1 = max(y0, min(grid - 1, Int((rect.maxY / h * CGFloat(grid)).rounded(.up)) - 1))

        var cells = [Bool](repeating: false, count: grid * grid)
        for y in y0...y1 {
            for x in x0...x1 {
                cells[y * grid + x] = true
            }
        }
        // Alternating runs starting with 0-run.
        var runs: [UInt64] = []
        var current = false
        var length: UInt64 = 0
        for cell in cells {
            if cell == current {
                length += 1
            } else {
                runs.append(length)
                current = cell
                length = 1
            }
        }
        runs.append(length)
        if runs.isEmpty { runs = [0, UInt64(grid * grid)] }
        return .map([
            0: .uint(UInt64(grid)),
            1: .uint(UInt64(grid)),
            2: .array(runs.map { .uint($0) }),
        ])
    }

    private static func looksLikeJPEG(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        return data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF
    }
}
