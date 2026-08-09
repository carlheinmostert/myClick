import CryptoKit
import Foundation

public enum StreamV1StillCodec: UInt8, Sendable {
    case jpeg = 0
    case heic = 1
}

public struct StreamV1PixelRect: Equatable, Sendable {
    public let x: Int32
    public let y: Int32
    public let width: UInt32
    public let height: UInt32

    public init(x: Int32, y: Int32, width: UInt32, height: UInt32) throws {
        guard x >= 0, y >= 0, width > 0, height > 0 else {
            throw StreamV1Error.invalidRecord
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static func fullImage(width: UInt32, height: UInt32) throws -> Self {
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else {
            throw StreamV1Error.capExceeded
        }
        let fixedWidth = UInt64(width) << 16
        let fixedHeight = UInt64(height) << 16
        guard fixedWidth <= UInt32.max, fixedHeight <= UInt32.max else {
            throw StreamV1Error.integerOutOfRange
        }
        return try Self(x: 0, y: 0, width: UInt32(fixedWidth), height: UInt32(fixedHeight))
    }

    func validate(encodedWidth: UInt32, encodedHeight: UInt32) throws {
        let maxX = UInt64(encodedWidth) << 16
        let maxY = UInt64(encodedHeight) << 16
        guard UInt64(x) + UInt64(width) <= maxX,
              UInt64(y) + UInt64(height) <= maxY else {
            throw StreamV1Error.invalidRecord
        }
    }

    var cbor: DeterministicCBORValue {
        .array([
            .signed(Int64(x)),
            .signed(Int64(y)),
            .unsigned(UInt64(width)),
            .unsigned(UInt64(height)),
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let values = try value.array()
        guard values.count == 4,
              let x = Int32(exactly: try values[0].signed()),
              let y = Int32(exactly: try values[1].signed()),
              let width = UInt32(exactly: try values[2].unsigned()),
              let height = UInt32(exactly: try values[3].unsigned()) else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(x: x, y: y, width: width, height: height)
    }
}

public struct StreamV1Affine: Equatable, Sendable {
    public let a: Int32
    public let b: Int32
    public let c: Int32
    public let d: Int32
    public let tx: Int32
    public let ty: Int32

    public init(a: Int32, b: Int32, c: Int32, d: Int32, tx: Int32, ty: Int32) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static func canonical(
        orientation: UInt8,
        cleanAperture: StreamV1PixelRect
    ) throws -> Self {
        let one = Int64(1 << 16)
        let x = Int64(cleanAperture.x)
        let y = Int64(cleanAperture.y)
        let width = Int64(cleanAperture.width)
        let height = Int64(cleanAperture.height)
        let values: [Int64]
        switch orientation {
        case 1: values = [one, 0, 0, one, -x, -y]
        case 2: values = [-one, 0, 0, one, x + width, -y]
        case 3: values = [-one, 0, 0, -one, x + width, y + height]
        case 4: values = [one, 0, 0, -one, -x, y + height]
        case 5: values = [0, one, one, 0, -y, -x]
        case 6: values = [0, one, -one, 0, y + height, -x]
        case 7: values = [0, -one, -one, 0, y + height, x + width]
        case 8: values = [0, -one, one, 0, -y, x + width]
        default: throw StreamV1Error.invalidRecord
        }
        guard values.allSatisfy({ Int32(exactly: $0) != nil }) else {
            throw StreamV1Error.integerOutOfRange
        }
        return Self(
            a: Int32(values[0]), b: Int32(values[1]),
            c: Int32(values[2]), d: Int32(values[3]),
            tx: Int32(values[4]), ty: Int32(values[5]))
    }

    var cbor: DeterministicCBORValue {
        .array([a, b, c, d, tx, ty].map { .signed(Int64($0)) })
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let values = try value.array()
        guard values.count == 6 else { throw StreamV1Error.invalidRecord }
        let decoded = try values.map { value -> Int32 in
            guard let result = Int32(exactly: try value.signed()) else {
                throw StreamV1Error.integerOutOfRange
            }
            return result
        }
        return Self(
            a: decoded[0], b: decoded[1], c: decoded[2],
            d: decoded[3], tx: decoded[4], ty: decoded[5])
    }
}

public struct StreamV1StillComponent: Equatable, Sendable {
    public static let maximumMediaBytes = 16_777_216

    public let mediaBytes: Data
    public let encodedWidth: UInt32
    public let encodedHeight: UInt32
    public let codec: StreamV1StillCodec
    public let orientation: UInt8
    public let cleanAperture: StreamV1PixelRect
    public let affine: StreamV1Affine
    public let mediaDigest: Data

    public init(
        mediaBytes: Data,
        encodedWidth: UInt32,
        encodedHeight: UInt32,
        codec: StreamV1StillCodec,
        orientation: UInt8,
        cleanAperture: StreamV1PixelRect
    ) throws {
        guard (1...Self.maximumMediaBytes).contains(mediaBytes.count),
              (1...16_384).contains(encodedWidth),
              (1...16_384).contains(encodedHeight),
              (1...8).contains(orientation) else {
            throw StreamV1Error.capExceeded
        }
        try cleanAperture.validate(encodedWidth: encodedWidth, encodedHeight: encodedHeight)
        guard Self.hasDeclaredContainerSignature(mediaBytes, codec: codec) else {
            throw StreamV1Error.invalidRecord
        }
        self.mediaBytes = mediaBytes
        self.encodedWidth = encodedWidth
        self.encodedHeight = encodedHeight
        self.codec = codec
        self.orientation = orientation
        self.cleanAperture = cleanAperture
        self.affine = try .canonical(orientation: orientation, cleanAperture: cleanAperture)
        self.mediaDigest = Data(SHA256.hash(data: mediaBytes))
    }

    private static func hasDeclaredContainerSignature(
        _ media: Data,
        codec: StreamV1StillCodec
    ) -> Bool {
        switch codec {
        case .jpeg:
            return media.count >= 4
                && media[media.startIndex] == 0xff
                && media[media.startIndex + 1] == 0xd8
                && media[media.endIndex - 2] == 0xff
                && media[media.endIndex - 1] == 0xd9
        case .heic:
            guard media.count >= 12 else { return false }
            return media.subdata(in: 4..<8) == Data("ftyp".utf8)
        }
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(0),
            1: .bytes(mediaBytes),
            2: .unsigned(UInt64(encodedWidth)),
            3: .unsigned(UInt64(encodedHeight)),
            4: .unsigned(UInt64(codec.rawValue)),
            5: .unsigned(UInt64(orientation)),
            6: cleanAperture.cbor,
            7: affine.cbor,
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let map = try value.closedMap(keys: Set((0...7).map(UInt64.init)))
        guard try map[0]?.unsigned() == 0,
              let width = UInt32(exactly: try map[2]?.unsigned() ?? UInt64.max),
              let height = UInt32(exactly: try map[3]?.unsigned() ?? UInt64.max),
              let codecRaw = UInt8(exactly: try map[4]?.unsigned() ?? UInt64.max),
              let codec = StreamV1StillCodec(rawValue: codecRaw),
              let orientation = UInt8(exactly: try map[5]?.unsigned() ?? UInt64.max),
              let media = try map[1]?.bytes(count: 1...Self.maximumMediaBytes),
              let apertureValue = map[6],
              let affineValue = map[7] else {
            throw StreamV1Error.invalidRecord
        }
        let aperture = try StreamV1PixelRect.decode(apertureValue)
        let decodedAffine = try StreamV1Affine.decode(affineValue)
        let component = try Self(
            mediaBytes: media,
            encodedWidth: width,
            encodedHeight: height,
            codec: codec,
            orientation: orientation,
            cleanAperture: aperture)
        guard component.affine == decodedAffine else { throw StreamV1Error.invalidRecord }
        return component
    }
}

public struct StreamV1MediaManifest: Equatable, Sendable {
    public let context: StreamV1PublicationContext
    public let sidecarDigest: Data
    public let component: StreamV1StillComponent

    public init(
        context: StreamV1PublicationContext,
        sidecarDigest: Data,
        component: StreamV1StillComponent
    ) throws {
        guard sidecarDigest.count == 32 else { throw StreamV1Error.invalidRecord }
        self.context = context
        self.sidecarDigest = sidecarDigest
        self.component = component
    }

    public var canonicalBytes: Data {
        cbor.canonicalBytes
    }

    private var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(1),
            1: .unsigned(0),
            2: .bytes(StreamV1Canonical.uuidBytes(context.worldID)),
            3: .bytes(StreamV1Canonical.uuidBytes(context.clickID)),
            4: .bytes(StreamV1Canonical.uuidBytes(context.clientPublicationID)),
            5: .bytes(StreamV1Canonical.uuidBytes(context.publisherAccountID)),
            6: .bytes(StreamV1Canonical.uuidBytes(context.publisherDeviceID)),
            7: .unsigned(context.rootExpiresAt),
            8: .unsigned(context.consentEpoch),
            9: .bytes(context.subjectTagDigest),
            10: .bytes(component.mediaDigest),
            11: .bytes(sidecarDigest),
            12: component.cbor,
        ])
    }

    public static func decode(
        _ data: Data,
        expectedContext: StreamV1PublicationContext
    ) throws -> Self {
        let value: DeterministicCBORValue
        do {
            value = try DeterministicCBOR.decode(data)
        } catch {
            throw StreamV1Error.invalidRecord
        }
        let map = try value.closedMap(keys: Set((0...12).map(UInt64.init)))
        guard try map[0]?.unsigned() == 1,
              try map[1]?.unsigned() == 0,
              try map[2]?.bytes(count: 16...16) == StreamV1Canonical.uuidBytes(expectedContext.worldID),
              try map[3]?.bytes(count: 16...16) == StreamV1Canonical.uuidBytes(expectedContext.clickID),
              try map[4]?.bytes(count: 16...16) == StreamV1Canonical.uuidBytes(expectedContext.clientPublicationID),
              try map[5]?.bytes(count: 16...16) == StreamV1Canonical.uuidBytes(expectedContext.publisherAccountID),
              try map[6]?.bytes(count: 16...16) == StreamV1Canonical.uuidBytes(expectedContext.publisherDeviceID),
              try map[7]?.unsigned() == expectedContext.rootExpiresAt,
              try map[8]?.unsigned() == expectedContext.consentEpoch,
              try map[9]?.bytes(count: 32...32) == expectedContext.subjectTagDigest,
              let componentValue = map[12],
              let sidecarDigest = try map[11]?.bytes(count: 32...32) else {
            throw StreamV1Error.invalidRecord
        }
        let component = try StreamV1StillComponent.decode(componentValue)
        guard try map[10]?.bytes(count: 32...32) == component.mediaDigest else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(
            context: expectedContext,
            sidecarDigest: sidecarDigest,
            component: component)
    }
}
