import CryptoKit
import Foundation

public enum StreamV1Error: Error, Equatable, Sendable {
    case invalidUUID
    case invalidUUIDVersion
    case duplicateSubjectTag
    case tooManySubjectTags
    case integerOutOfRange
    case invalidRecord
    case unsupportedVersion
    case capExceeded
}

public enum StreamV1EnvelopeKind: Sendable {
    case payload
    case sidecar

    var ciphertextLimit: ClosedRange<Int> {
        switch self {
        case .payload: return 1...16_778_240
        case .sidecar: return 1...8_912_896
        }
    }
}

public struct StreamV1Envelope: Equatable, Sendable {
    public let wireVersion: UInt32
    public let nonce: Data
    public let ciphertext: Data
    public let tag: Data

    public init(
        nonce: Data,
        ciphertext: Data,
        tag: Data,
        kind: StreamV1EnvelopeKind
    ) throws {
        guard nonce.count == 12, tag.count == 16 else { throw StreamV1Error.invalidRecord }
        guard kind.ciphertextLimit.contains(ciphertext.count) else { throw StreamV1Error.capExceeded }
        self.wireVersion = 1
        self.nonce = nonce
        self.ciphertext = ciphertext
        self.tag = tag
    }

    public var canonicalBytes: Data {
        DeterministicCBORValue.map([
            0: .unsigned(UInt64(wireVersion)),
            1: .bytes(nonce),
            2: .bytes(ciphertext),
            3: .bytes(tag),
        ]).canonicalBytes
    }

    public static func decode(_ data: Data, kind: StreamV1EnvelopeKind) throws -> Self {
        let value: DeterministicCBORValue
        do {
            value = try DeterministicCBOR.decode(data)
        } catch {
            throw StreamV1Error.invalidRecord
        }
        let map = try value.closedMap(keys: [0, 1, 2, 3])
        guard try map[0]?.unsigned() == 1 else { throw StreamV1Error.unsupportedVersion }
        guard let nonce = try map[1]?.bytes(count: 12...12),
              let ciphertext = try map[2]?.bytes(count: kind.ciphertextLimit),
              let tag = try map[3]?.bytes(count: 16...16) else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(nonce: nonce, ciphertext: ciphertext, tag: tag, kind: kind)
    }
}

public struct StreamV1PublicationContext: Equatable, Sendable {
    public static let wireVersion: UInt32 = 1
    public static let domainLabel = "myclick.stream.publication.v1"

    public let worldID: UUID
    public let clickID: UUID
    public let clientPublicationID: UUID
    public let publisherAccountID: UUID
    public let publisherDeviceID: UUID
    public let rootExpiresAt: UInt64
    public let consentEpoch: UInt64
    public let subjectTags: [UUID]
    public let subjectTagDigest: Data

    public init(
        worldID: UUID,
        clickID: UUID,
        clientPublicationID: UUID,
        publisherAccountID: UUID,
        publisherDeviceID: UUID,
        rootExpiresAt: UInt64,
        consentEpoch: UInt64,
        subjectTags: [UUID]
    ) throws {
        try StreamV1Canonical.requireProtocolUUID(worldID)
        try StreamV1Canonical.requireProtocolUUID(clickID)
        try StreamV1Canonical.requireProtocolUUID(clientPublicationID)
        try StreamV1Canonical.requireProtocolUUID(publisherAccountID)
        try StreamV1Canonical.requireProtocolUUID(publisherDeviceID)

        guard subjectTags.count <= 256 else { throw StreamV1Error.tooManySubjectTags }
        let sorted = try subjectTags
            .map { tag -> (UUID, Data) in
                try StreamV1Canonical.requireProtocolUUID(tag)
                return (tag, StreamV1Canonical.uuidBytes(tag))
            }
            .sorted { $0.1.lexicographicallyPrecedes($1.1) }
        for pair in zip(sorted, sorted.dropFirst()) where pair.0.1 == pair.1.1 {
            throw StreamV1Error.duplicateSubjectTag
        }

        self.worldID = worldID
        self.clickID = clickID
        self.clientPublicationID = clientPublicationID
        self.publisherAccountID = publisherAccountID
        self.publisherDeviceID = publisherDeviceID
        self.rootExpiresAt = rootExpiresAt
        self.consentEpoch = consentEpoch
        self.subjectTags = sorted.map(\.0)

        var digestInput = Data()
        digestInput.append(StreamV1Canonical.u32(UInt32(sorted.count)))
        sorted.forEach { digestInput.append($0.1) }
        self.subjectTagDigest = Data(SHA256.hash(data: digestInput))
    }

    public var baseAAD: Data {
        StreamV1Canonical.encode([
            Data(Self.domainLabel.utf8),
            StreamV1Canonical.u32(Self.wireVersion),
            StreamV1Canonical.uuidBytes(worldID),
            StreamV1Canonical.uuidBytes(clickID),
            StreamV1Canonical.uuidBytes(clientPublicationID),
            StreamV1Canonical.uuidBytes(publisherAccountID),
            StreamV1Canonical.uuidBytes(publisherDeviceID),
            StreamV1Canonical.u64(rootExpiresAt),
            StreamV1Canonical.u64(consentEpoch),
            subjectTagDigest,
        ])
    }

    public var payloadAAD: Data {
        StreamV1Canonical.encode([baseAAD, Data("payload".utf8)])
    }

    public func sidecarAAD(mediaDigest: Data, sidecarDigest: Data) -> Data {
        StreamV1Canonical.encode([
            baseAAD,
            Data("sidecar".utf8),
            mediaDigest,
            sidecarDigest,
        ])
    }

    public func wrapAAD(
        streamEpochID: UUID,
        streamEpochGeneration: UInt32,
        groupKeyVersionID: UUID
    ) -> Data {
        StreamV1Canonical.encode([
            baseAAD,
            Data("key-wrap".utf8),
            StreamV1Canonical.uuidBytes(streamEpochID),
            StreamV1Canonical.u32(streamEpochGeneration),
            StreamV1Canonical.uuidBytes(groupKeyVersionID),
        ])
    }
}

enum StreamV1Canonical {
    static func u32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func u64(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func uuidBytes(_ value: UUID) -> Data {
        var raw = value.uuid
        return withUnsafeBytes(of: &raw) { Data($0) }
    }

    static func requireProtocolUUID(_ value: UUID, newlyMinted: Bool = false) throws {
        let bytes = uuidBytes(value)
        guard bytes != Data(repeating: 0, count: 16),
              bytes.count == 16,
              bytes[8] & 0xC0 == 0x80 else {
            throw StreamV1Error.invalidUUID
        }
        if newlyMinted, bytes[6] >> 4 != 4 {
            throw StreamV1Error.invalidUUIDVersion
        }
    }

    static func encode(_ fields: [Data]) -> Data {
        var output = Data()
        for field in fields {
            output.append(u32(UInt32(field.count)))
            output.append(field)
        }
        return output
    }
}
