import Foundation

/// Minimal deterministic CBOR (RFC 8949 §4.2) for Stream wire records.
/// Supports definite-length maps with unsigned integer keys, arrays, bstr, bool, and unsigned ints.
/// Map keys are always emitted in ascending integer order. No floats, tags, or indefinite lengths.
///
/// Lives in `NotificationCryptoKit` (not the app target) because the Notification Service Extension can
/// only link this package, and every `stream-envelope-v1` record it must parse is deterministic CBOR
/// (ADR-0054 §1.1). Pure Foundation — no media framework reaches it.
public enum DeterministicCBOR {

    public enum Value: Equatable {
        case uint(UInt64)
        case bool(Bool)
        case bstr(Data)
        case array([Value])
        case map([UInt64: Value])
    }

    public enum Error: Swift.Error, Equatable {
        case unsupported
        case truncated
        case duplicateMapKey
        case unexpectedType
        case overflow
    }

    public static func encode(_ value: Value) throws -> Data {
        var out = Data()
        try append(value, into: &out)
        return out
    }

    public static func decode(_ data: Data) throws -> Value {
        var offset = 0
        let value = try read(data, offset: &offset)
        guard offset == data.count else { throw Error.truncated }
        return value
    }

    // MARK: - Encode

    private static func append(_ value: Value, into out: inout Data) throws {
        switch value {
        case let .uint(n):
            try appendHeader(major: 0, value: n, into: &out)
        case let .bool(b):
            out.append(b ? 0xF5 : 0xF4)
        case let .bstr(bytes):
            try appendHeader(major: 2, value: UInt64(bytes.count), into: &out)
            out.append(bytes)
        case let .array(items):
            try appendHeader(major: 4, value: UInt64(items.count), into: &out)
            for item in items { try append(item, into: &out) }
        case let .map(entries):
            let keys = entries.keys.sorted()
            try appendHeader(major: 5, value: UInt64(keys.count), into: &out)
            for key in keys {
                try appendHeader(major: 0, value: key, into: &out)
                try append(entries[key]!, into: &out)
            }
        }
    }

    private static func appendHeader(major: UInt8, value: UInt64, into out: inout Data) throws {
        let maj = major << 5
        switch value {
        case 0...23:
            out.append(maj | UInt8(value))
        case 24...0xFF:
            out.append(maj | 24)
            out.append(UInt8(value))
        case 0x100...0xFFFF:
            out.append(maj | 25)
            out.append(UInt8((value >> 8) & 0xFF))
            out.append(UInt8(value & 0xFF))
        case 0x1_0000...0xFFFF_FFFF:
            out.append(maj | 26)
            for shift in [24, 16, 8, 0] {
                out.append(UInt8((value >> shift) & 0xFF))
            }
        default:
            out.append(maj | 27)
            for shift in [56, 48, 40, 32, 24, 16, 8, 0] {
                out.append(UInt8((value >> shift) & 0xFF))
            }
        }
    }

    // MARK: - Decode

    private static func read(_ data: Data, offset: inout Int) throws -> Value {
        guard offset < data.count else { throw Error.truncated }
        let initial = data[offset]
        offset += 1
        let major = initial >> 5
        let additional = initial & 0x1F

        if major == 7 {
            switch additional {
            case 20: return .bool(false)
            case 21: return .bool(true)
            default: throw Error.unsupported
            }
        }

        let argument = try readArgument(additional, data, offset: &offset)
        switch major {
        case 0:
            return .uint(argument)
        case 2:
            let count = Int(argument)
            guard count >= 0, offset + count <= data.count else { throw Error.truncated }
            let slice = data.subdata(in: offset..<(offset + count))
            offset += count
            return .bstr(slice)
        case 4:
            let count = Int(argument)
            var items: [Value] = []
            items.reserveCapacity(count)
            for _ in 0..<count {
                items.append(try read(data, offset: &offset))
            }
            return .array(items)
        case 5:
            let count = Int(argument)
            var map: [UInt64: Value] = [:]
            map.reserveCapacity(count)
            for _ in 0..<count {
                guard case let .uint(key) = try read(data, offset: &offset) else {
                    throw Error.unexpectedType
                }
                if map[key] != nil { throw Error.duplicateMapKey }
                map[key] = try read(data, offset: &offset)
            }
            return .map(map)
        default:
            throw Error.unsupported
        }
    }

    private static func readArgument(_ additional: UInt8, _ data: Data, offset: inout Int) throws -> UInt64 {
        switch additional {
        case 0...23:
            return UInt64(additional)
        case 24:
            guard offset < data.count else { throw Error.truncated }
            let v = UInt64(data[offset])
            offset += 1
            return v
        case 25:
            guard offset + 1 < data.count else { throw Error.truncated }
            let v = (UInt64(data[offset]) << 8) | UInt64(data[offset + 1])
            offset += 2
            return v
        case 26:
            guard offset + 3 < data.count else { throw Error.truncated }
            var v: UInt64 = 0
            for i in 0..<4 {
                v = (v << 8) | UInt64(data[offset + i])
            }
            offset += 4
            return v
        case 27:
            guard offset + 7 < data.count else { throw Error.truncated }
            var v: UInt64 = 0
            for i in 0..<8 {
                v = (v << 8) | UInt64(data[offset + i])
            }
            offset += 8
            return v
        default:
            throw Error.unsupported
        }
    }
}
