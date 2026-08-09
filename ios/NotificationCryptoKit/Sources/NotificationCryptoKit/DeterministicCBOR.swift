import Foundation

enum DeterministicCBORValue: Equatable, Sendable {
    case unsigned(UInt64)
    case negative(Int64)
    case bytes(Data)
    case array([DeterministicCBORValue])
    case map([UInt64: DeterministicCBORValue])
    case boolean(Bool)
    case null

    static func signed(_ value: Int64) -> Self {
        value >= 0 ? .unsigned(UInt64(value)) : .negative(value)
    }

    var canonicalBytes: Data {
        switch self {
        case let .unsigned(value):
            return Self.head(major: 0, value: value)
        case let .negative(value):
            precondition(value < 0)
            return Self.head(major: 1, value: UInt64(-(value + 1)))
        case let .bytes(bytes):
            return Self.head(major: 2, value: UInt64(bytes.count)) + bytes
        case let .array(values):
            return values.reduce(into: Self.head(major: 4, value: UInt64(values.count))) {
                $0.append($1.canonicalBytes)
            }
        case let .map(values):
            let entries = values.map { key, value in
                (key: Self.head(major: 0, value: key), value: value.canonicalBytes)
            }.sorted {
                if $0.key.count != $1.key.count { return $0.key.count < $1.key.count }
                return $0.key.lexicographicallyPrecedes($1.key)
            }
            return entries.reduce(into: Self.head(major: 5, value: UInt64(entries.count))) {
                $0.append($1.key)
                $0.append($1.value)
            }
        case let .boolean(value):
            return Data([value ? 0xf5 : 0xf4])
        case .null:
            return Data([0xf6])
        }
    }

    private static func head(major: UInt8, value: UInt64) -> Data {
        let prefix = major << 5
        switch value {
        case 0...23:
            return Data([prefix | UInt8(value)])
        case 24...UInt64(UInt8.max):
            return Data([prefix | 24, UInt8(value)])
        case 256...UInt64(UInt16.max):
            var encoded = UInt16(value).bigEndian
            return Data([prefix | 25]) + withUnsafeBytes(of: &encoded) { Data($0) }
        case 65_536...UInt64(UInt32.max):
            var encoded = UInt32(value).bigEndian
            return Data([prefix | 26]) + withUnsafeBytes(of: &encoded) { Data($0) }
        default:
            var encoded = value.bigEndian
            return Data([prefix | 27]) + withUnsafeBytes(of: &encoded) { Data($0) }
        }
    }
}

enum DeterministicCBORError: Error, Equatable {
    case truncated
    case unsupportedType
    case nonCanonical
    case duplicateOrUnsortedMapKey
    case mapKeyIsNotUnsigned
    case containerLimit
    case nestingLimit
    case integerOverflow
    case trailingData
}

enum DeterministicCBOR {
    private static let maximumContainerItems = 16_384
    private static let maximumDepth = 32

    static func decode(_ data: Data) throws -> DeterministicCBORValue {
        var parser = Parser(data: data)
        let value = try parser.read(depth: 0)
        guard parser.isAtEnd else { throw DeterministicCBORError.trailingData }
        guard value.canonicalBytes == data else { throw DeterministicCBORError.nonCanonical }
        return value
    }

    private struct Parser {
        let data: Data
        var offset = 0

        var isAtEnd: Bool { offset == data.count }

        mutating func read(depth: Int) throws -> DeterministicCBORValue {
            guard depth <= DeterministicCBOR.maximumDepth else {
                throw DeterministicCBORError.nestingLimit
            }
            let initial = try byte()
            let major = initial >> 5
            let additional = initial & 0x1f
            switch major {
            case 0:
                return .unsigned(try argument(additional))
            case 1:
                let encoded = try argument(additional)
                guard encoded <= UInt64(Int64.max) else {
                    throw DeterministicCBORError.integerOverflow
                }
                return .negative(-1 - Int64(encoded))
            case 2:
                let count = try count(try argument(additional))
                return .bytes(try bytes(count))
            case 4:
                let count = try containerCount(try argument(additional))
                var values: [DeterministicCBORValue] = []
                values.reserveCapacity(count)
                for _ in 0..<count {
                    values.append(try read(depth: depth + 1))
                }
                return .array(values)
            case 5:
                let count = try containerCount(try argument(additional))
                var values: [UInt64: DeterministicCBORValue] = [:]
                var previousKeyEncoding: Data?
                for _ in 0..<count {
                    let keyStart = offset
                    let keyValue = try read(depth: depth + 1)
                    let keyEncoding = data.subdata(in: keyStart..<offset)
                    guard case let .unsigned(key) = keyValue else {
                        throw DeterministicCBORError.mapKeyIsNotUnsigned
                    }
                    if let previousKeyEncoding {
                        let follows: Bool
                        if previousKeyEncoding.count != keyEncoding.count {
                            follows = previousKeyEncoding.count < keyEncoding.count
                        } else {
                            follows = previousKeyEncoding.lexicographicallyPrecedes(keyEncoding)
                        }
                        guard follows else {
                            throw DeterministicCBORError.duplicateOrUnsortedMapKey
                        }
                    }
                    previousKeyEncoding = keyEncoding
                    guard values[key] == nil else {
                        throw DeterministicCBORError.duplicateOrUnsortedMapKey
                    }
                    values[key] = try read(depth: depth + 1)
                }
                return .map(values)
            case 7:
                switch additional {
                case 20: return .boolean(false)
                case 21: return .boolean(true)
                case 22: return .null
                default: throw DeterministicCBORError.unsupportedType
                }
            default:
                throw DeterministicCBORError.unsupportedType
            }
        }

        private mutating func argument(_ additional: UInt8) throws -> UInt64 {
            switch additional {
            case 0...23:
                return UInt64(additional)
            case 24:
                let value = UInt64(try byte())
                guard value >= 24 else { throw DeterministicCBORError.nonCanonical }
                return value
            case 25:
                let value = try fixedUInt(byteCount: 2)
                guard value > UInt8.max else { throw DeterministicCBORError.nonCanonical }
                return value
            case 26:
                let value = try fixedUInt(byteCount: 4)
                guard value > UInt16.max else { throw DeterministicCBORError.nonCanonical }
                return value
            case 27:
                let value = try fixedUInt(byteCount: 8)
                guard value > UInt32.max else { throw DeterministicCBORError.nonCanonical }
                return value
            default:
                throw DeterministicCBORError.unsupportedType
            }
        }

        private mutating func fixedUInt(byteCount: Int) throws -> UInt64 {
            let raw = try bytes(byteCount)
            return raw.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }

        private mutating func byte() throws -> UInt8 {
            guard offset < data.count else { throw DeterministicCBORError.truncated }
            defer { offset += 1 }
            return data[offset]
        }

        private mutating func bytes(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - offset else {
                throw DeterministicCBORError.truncated
            }
            defer { offset += count }
            return data.subdata(in: offset..<(offset + count))
        }

        private func count(_ value: UInt64) throws -> Int {
            guard value <= UInt64(Int.max) else { throw DeterministicCBORError.integerOverflow }
            return Int(value)
        }

        private func containerCount(_ value: UInt64) throws -> Int {
            let count = try count(value)
            guard count <= DeterministicCBOR.maximumContainerItems else {
                throw DeterministicCBORError.containerLimit
            }
            return count
        }
    }
}

extension DeterministicCBORValue {
    func closedMap(keys: Set<UInt64>) throws -> [UInt64: DeterministicCBORValue] {
        guard case let .map(map) = self, Set(map.keys) == keys else {
            throw StreamV1Error.invalidRecord
        }
        return map
    }

    func unsigned() throws -> UInt64 {
        guard case let .unsigned(value) = self else { throw StreamV1Error.invalidRecord }
        return value
    }

    func signed() throws -> Int64 {
        switch self {
        case let .unsigned(value):
            guard value <= UInt64(Int64.max) else { throw StreamV1Error.integerOutOfRange }
            return Int64(value)
        case let .negative(value):
            return value
        default:
            throw StreamV1Error.invalidRecord
        }
    }

    func bytes(count: ClosedRange<Int>? = nil) throws -> Data {
        guard case let .bytes(value) = self else { throw StreamV1Error.invalidRecord }
        if let count, !count.contains(value.count) { throw StreamV1Error.invalidRecord }
        return value
    }

    func array() throws -> [DeterministicCBORValue] {
        guard case let .array(value) = self else { throw StreamV1Error.invalidRecord }
        return value
    }
}
