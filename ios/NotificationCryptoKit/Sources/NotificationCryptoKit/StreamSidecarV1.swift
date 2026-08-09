import CryptoKit
import Foundation

public enum StreamV1Verdict: UInt8, Sendable {
    case keep = 0
    case obscure = 1
}

public enum StreamV1RecipeID: UInt8, Sendable {
    case keep = 0
    case gaussian = 1
    case mosaicSquare = 2
    case mosaicHex = 3
    case mosaicCrystal = 4
    case painterlyWatercolor = 5
    case painterlyDots = 6
    case sticker = 7
    case sceneBlur = 8
}

public struct StreamV1RecipeParameters: Equatable, Sendable {
    public let anonymityFloorRatio: UInt16
    public let mosaicBlocksAcross: UInt8
    public let smoothingRadiusRatio: UInt16
    public let glyphID: UInt8
    public let renderSeed: Data
    public let stickerBaseRecipe: StreamV1RecipeID

    public init(
        anonymityFloorRatio: UInt16,
        mosaicBlocksAcross: UInt8,
        smoothingRadiusRatio: UInt16,
        glyphID: UInt8,
        renderSeed: Data,
        stickerBaseRecipe: StreamV1RecipeID
    ) throws {
        guard mosaicBlocksAcross <= 64, renderSeed.count == 16 else {
            throw StreamV1Error.invalidRecord
        }
        self.anonymityFloorRatio = anonymityFloorRatio
        self.mosaicBlocksAcross = mosaicBlocksAcross
        self.smoothingRadiusRatio = smoothingRadiusRatio
        self.glyphID = glyphID
        self.renderSeed = renderSeed
        self.stickerBaseRecipe = stickerBaseRecipe
    }

    public static let keep = try! StreamV1RecipeParameters(
        anonymityFloorRatio: 0,
        mosaicBlocksAcross: 0,
        smoothingRadiusRatio: 0,
        glyphID: 0,
        renderSeed: Data(repeating: 0, count: 16),
        stickerBaseRecipe: .keep)

    var isAllZero: Bool {
        anonymityFloorRatio == 0
            && mosaicBlocksAcross == 0
            && smoothingRadiusRatio == 0
            && glyphID == 0
            && renderSeed == Data(repeating: 0, count: 16)
            && stickerBaseRecipe == .keep
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(UInt64(anonymityFloorRatio)),
            1: .unsigned(UInt64(mosaicBlocksAcross)),
            2: .unsigned(UInt64(smoothingRadiusRatio)),
            3: .unsigned(UInt64(glyphID)),
            4: .bytes(renderSeed),
            5: .unsigned(UInt64(stickerBaseRecipe.rawValue)),
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let map = try value.closedMap(keys: Set((0...5).map(UInt64.init)))
        guard let floor = UInt16(exactly: try map[0]?.unsigned() ?? UInt64.max),
              let blocks = UInt8(exactly: try map[1]?.unsigned() ?? UInt64.max),
              let smoothing = UInt16(exactly: try map[2]?.unsigned() ?? UInt64.max),
              let glyph = UInt8(exactly: try map[3]?.unsigned() ?? UInt64.max),
              let seed = try map[4]?.bytes(count: 16...16),
              let baseRaw = UInt8(exactly: try map[5]?.unsigned() ?? UInt64.max),
              let base = StreamV1RecipeID(rawValue: baseRaw) else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(
            anonymityFloorRatio: floor,
            mosaicBlocksAcross: blocks,
            smoothingRadiusRatio: smoothing,
            glyphID: glyph,
            renderSeed: seed,
            stickerBaseRecipe: base)
    }
}

public struct StreamV1Recipe: Equatable, Sendable {
    public let recipeSchemaVersion: UInt8
    public let id: StreamV1RecipeID
    public let rendererVersion: UInt32
    public let parameters: StreamV1RecipeParameters

    public init(
        id: StreamV1RecipeID,
        rendererVersion: UInt32,
        parameters: StreamV1RecipeParameters
    ) throws {
        guard rendererVersion > 0 else { throw StreamV1Error.invalidRecord }
        try Self.validate(id: id, parameters: parameters)
        self.recipeSchemaVersion = 1
        self.id = id
        self.rendererVersion = rendererVersion
        self.parameters = parameters
    }

    public static func keep(rendererVersion: UInt32) throws -> Self {
        try Self(id: .keep, rendererVersion: rendererVersion, parameters: .keep)
    }

    private static func validate(
        id: StreamV1RecipeID,
        parameters: StreamV1RecipeParameters
    ) throws {
        let seedIsZero = parameters.renderSeed == Data(repeating: 0, count: 16)
        switch id {
        case .keep:
            guard parameters.isAllZero else { throw StreamV1Error.invalidRecord }
        case .gaussian, .painterlyWatercolor, .sceneBlur:
            guard parameters.anonymityFloorRatio > 0,
                  parameters.mosaicBlocksAcross == 0,
                  parameters.smoothingRadiusRatio > 0,
                  parameters.glyphID == 0,
                  seedIsZero,
                  parameters.stickerBaseRecipe == .keep else {
                throw StreamV1Error.invalidRecord
            }
        case .mosaicSquare, .mosaicHex:
            guard parameters.anonymityFloorRatio > 0,
                  parameters.mosaicBlocksAcross > 0,
                  parameters.smoothingRadiusRatio == 0,
                  parameters.glyphID == 0,
                  seedIsZero,
                  parameters.stickerBaseRecipe == .keep else {
                throw StreamV1Error.invalidRecord
            }
        case .mosaicCrystal, .painterlyDots:
            guard parameters.anonymityFloorRatio > 0,
                  !seedIsZero,
                  parameters.glyphID == 0,
                  parameters.stickerBaseRecipe == .keep else {
                throw StreamV1Error.invalidRecord
            }
        case .sticker:
            guard parameters.anonymityFloorRatio > 0,
                  parameters.glyphID > 0,
                  !seedIsZero,
                  parameters.stickerBaseRecipe != .keep,
                  parameters.stickerBaseRecipe != .sticker else {
                throw StreamV1Error.invalidRecord
            }
        }
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(UInt64(recipeSchemaVersion)),
            1: .unsigned(UInt64(id.rawValue)),
            2: .unsigned(UInt64(rendererVersion)),
            3: parameters.cbor,
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let map = try value.closedMap(keys: [0, 1, 2, 3])
        guard try map[0]?.unsigned() == 1,
              let idRaw = UInt8(exactly: try map[1]?.unsigned() ?? UInt64.max),
              let id = StreamV1RecipeID(rawValue: idRaw),
              let renderer = UInt32(exactly: try map[2]?.unsigned() ?? UInt64.max),
              let parametersValue = map[3] else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(
            id: id,
            rendererVersion: renderer,
            parameters: StreamV1RecipeParameters.decode(parametersValue))
    }
}

public struct StreamV1NormalizedRect: Equatable, Sendable {
    public let x: UInt16
    public let y: UInt16
    public let width: UInt16
    public let height: UInt16

    public init(x: UInt16, y: UInt16, width: UInt16, height: UInt16) throws {
        guard width > 0, height > 0,
              UInt32(x) + UInt32(width) <= UInt32(UInt16.max),
              UInt32(y) + UInt32(height) <= UInt32(UInt16.max) else {
            throw StreamV1Error.invalidRecord
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var cbor: DeterministicCBORValue {
        .array([x, y, width, height].map { .unsigned(UInt64($0)) })
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let values = try value.array()
        guard values.count == 4,
              let x = UInt16(exactly: try values[0].unsigned()),
              let y = UInt16(exactly: try values[1].unsigned()),
              let width = UInt16(exactly: try values[2].unsigned()),
              let height = UInt16(exactly: try values[3].unsigned()) else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(x: x, y: y, width: width, height: height)
    }
}

public struct StreamV1MaskRLE: Equatable, Sendable {
    public let width: UInt16
    public let height: UInt16
    public let runs: [UInt32]

    public init(width: UInt16, height: UInt16, runs: [UInt32]) throws {
        guard (1...256).contains(width),
              (1...256).contains(height),
              (1...8_192).contains(runs.count),
              runs.allSatisfy({ $0 <= 65_536 }),
              !runs.dropFirst().contains(0) else {
            throw StreamV1Error.invalidRecord
        }
        let expected = UInt64(width) * UInt64(height)
        let actual = runs.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard actual == expected else { throw StreamV1Error.invalidRecord }
        self.width = width
        self.height = height
        self.runs = runs
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(UInt64(width)),
            1: .unsigned(UInt64(height)),
            2: .array(runs.map { .unsigned(UInt64($0)) }),
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let map = try value.closedMap(keys: [0, 1, 2])
        guard let width = UInt16(exactly: try map[0]?.unsigned() ?? UInt64.max),
              let height = UInt16(exactly: try map[1]?.unsigned() ?? UInt64.max),
              let runValues = try map[2]?.array() else {
            throw StreamV1Error.invalidRecord
        }
        let runs = try runValues.map { value -> UInt32 in
            guard let run = UInt32(exactly: try value.unsigned()) else {
                throw StreamV1Error.integerOutOfRange
            }
            return run
        }
        return try Self(width: width, height: height, runs: runs)
    }
}

public struct StreamV1SubjectObservation: Equatable, Sendable {
    public let subjectTagIndex: UInt8
    public let verdict: StreamV1Verdict
    public let recipe: StreamV1Recipe
    public let normalizedBox: StreamV1NormalizedRect
    public let mask: StreamV1MaskRLE

    public init(
        subjectTagIndex: UInt8,
        verdict: StreamV1Verdict,
        recipe: StreamV1Recipe,
        normalizedBox: StreamV1NormalizedRect,
        mask: StreamV1MaskRLE
    ) throws {
        guard (verdict == .keep && recipe.id == .keep)
                || (verdict == .obscure && recipe.id != .keep) else {
            throw StreamV1Error.invalidRecord
        }
        self.subjectTagIndex = subjectTagIndex
        self.verdict = verdict
        self.recipe = recipe
        self.normalizedBox = normalizedBox
        self.mask = mask
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(UInt64(subjectTagIndex)),
            1: .unsigned(UInt64(verdict.rawValue)),
            2: recipe.cbor,
            3: .map([
                0: .unsigned(0),
                1: .unsigned(0),
                2: .unsigned(0),
                3: normalizedBox.cbor,
                4: mask.cbor,
            ]),
        ])
    }

    static func decode(_ value: DeterministicCBORValue) throws -> Self {
        let map = try value.closedMap(keys: [0, 1, 2, 3])
        guard let index = UInt8(exactly: try map[0]?.unsigned() ?? UInt64.max),
              let verdictRaw = UInt8(exactly: try map[1]?.unsigned() ?? UInt64.max),
              let verdict = StreamV1Verdict(rawValue: verdictRaw),
              let recipeValue = map[2],
              let frameValue = map[3] else {
            throw StreamV1Error.invalidRecord
        }
        let frame = try frameValue.closedMap(keys: [0, 1, 2, 3, 4])
        guard try frame[0]?.unsigned() == 0,
              try frame[1]?.unsigned() == 0,
              try frame[2]?.unsigned() == 0,
              let boxValue = frame[3],
              let maskValue = frame[4] else {
            throw StreamV1Error.invalidRecord
        }
        return try Self(
            subjectTagIndex: index,
            verdict: verdict,
            recipe: StreamV1Recipe.decode(recipeValue),
            normalizedBox: StreamV1NormalizedRect.decode(boxValue),
            mask: StreamV1MaskRLE.decode(maskValue))
    }
}

public struct StreamV1StillObservation: Equatable, Sendable {
    public let cleanAperture: StreamV1PixelRect
    public let orientation: UInt8
    public let affine: StreamV1Affine
    public let subjects: [StreamV1SubjectObservation]

    public init(
        stillComponent: StreamV1StillComponent,
        subjects: [StreamV1SubjectObservation]
    ) throws {
        guard subjects.count <= 256 else { throw StreamV1Error.tooManySubjectTags }
        for (expected, subject) in subjects.enumerated() {
            guard subject.subjectTagIndex == UInt8(expected) else {
                throw StreamV1Error.invalidRecord
            }
        }
        self.cleanAperture = stillComponent.cleanAperture
        self.orientation = stillComponent.orientation
        self.affine = stillComponent.affine
        self.subjects = subjects
    }

    var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(0),
            1: .unsigned(0),
            2: .unsigned(1),
            3: .unsigned(0),
            4: cleanAperture.cbor,
            5: .unsigned(UInt64(orientation)),
            6: affine.cbor,
            7: .array(subjects.map(\.cbor)),
        ])
    }

    static func decode(
        _ value: DeterministicCBORValue,
        expectedStillComponent: StreamV1StillComponent,
        expectedSubjectCount: Int
    ) throws -> Self {
        let map = try value.closedMap(keys: Set((0...7).map(UInt64.init)))
        guard try map[0]?.unsigned() == 0,
              try map[1]?.unsigned() == 0,
              try map[2]?.unsigned() == 1,
              try map[3]?.unsigned() == 0,
              let apertureValue = map[4],
              try map[5]?.unsigned() == UInt64(expectedStillComponent.orientation),
              let affineValue = map[6],
              let subjectValues = try map[7]?.array(),
              subjectValues.count == expectedSubjectCount else {
            throw StreamV1Error.invalidRecord
        }
        let aperture = try StreamV1PixelRect.decode(apertureValue)
        let affine = try StreamV1Affine.decode(affineValue)
        guard aperture == expectedStillComponent.cleanAperture,
              affine == expectedStillComponent.affine else {
            throw StreamV1Error.invalidRecord
        }
        let subjects = try subjectValues.map(StreamV1SubjectObservation.decode)
        return try Self(stillComponent: expectedStillComponent, subjects: subjects)
    }
}

public struct StreamV1ObservationSidecar: Equatable, Sendable {
    public let mediaDigest: Data
    public let generationNonce: Data
    public let generationRecordDigest: Data
    public let component: StreamV1StillObservation

    public init(
        mediaDigest: Data,
        generationNonce: Data,
        component: StreamV1StillObservation
    ) throws {
        guard mediaDigest.count == 32, generationNonce.count == 16 else {
            throw StreamV1Error.invalidRecord
        }
        self.mediaDigest = mediaDigest
        self.generationNonce = generationNonce
        self.component = component
        self.generationRecordDigest = Self.generationDigest(
            mediaDigest: mediaDigest,
            generationNonce: generationNonce,
            component: component)
        guard canonicalBytes.count <= 8_912_896 else { throw StreamV1Error.capExceeded }
    }

    public var canonicalBytes: Data {
        cbor.canonicalBytes
    }

    public var sidecarDigest: Data {
        Data(SHA256.hash(data: canonicalBytes))
    }

    private var cbor: DeterministicCBORValue {
        .map([
            0: .unsigned(1),
            1: .bytes(mediaDigest),
            2: .bytes(generationNonce),
            3: .bytes(generationRecordDigest),
            4: component.cbor,
        ])
    }

    private static func generationDigest(
        mediaDigest: Data,
        generationNonce: Data,
        component: StreamV1StillObservation
    ) -> Data {
        let componentDigest = Data(SHA256.hash(data: component.cbor.canonicalBytes))
        let context = StreamV1Canonical.encode([
            Data("myclick.stream.render-generation.v1".utf8),
            mediaDigest,
            generationNonce,
            componentDigest,
        ])
        return Data(SHA256.hash(data: context))
    }

    public static func decode(
        _ data: Data,
        expectedMediaDigest: Data,
        expectedStillComponent: StreamV1StillComponent,
        expectedSubjectCount: Int
    ) throws -> Self {
        guard data.count <= 8_912_896 else { throw StreamV1Error.capExceeded }
        let value: DeterministicCBORValue
        do {
            value = try DeterministicCBOR.decode(data)
        } catch {
            throw StreamV1Error.invalidRecord
        }
        let map = try value.closedMap(keys: [0, 1, 2, 3, 4])
        guard try map[0]?.unsigned() == 1,
              let mediaDigest = try map[1]?.bytes(count: 32...32),
              mediaDigest == expectedMediaDigest,
              let nonce = try map[2]?.bytes(count: 16...16),
              let claimedGenerationDigest = try map[3]?.bytes(count: 32...32),
              let componentValue = map[4] else {
            throw StreamV1Error.invalidRecord
        }
        let component = try StreamV1StillObservation.decode(
            componentValue,
            expectedStillComponent: expectedStillComponent,
            expectedSubjectCount: expectedSubjectCount)
        let decoded = try Self(
            mediaDigest: mediaDigest,
            generationNonce: nonce,
            component: component)
        guard decoded.generationRecordDigest == claimedGenerationDigest else {
            throw StreamV1Error.invalidRecord
        }
        return decoded
    }
}
