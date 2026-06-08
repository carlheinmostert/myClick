import Foundation
import Accelerate

/// A 512-dimensional, L2-normalised face embedding.
/// The backing wire form is the 2048-byte (512 x Float32 little-endian) blob the model emits.
public struct Embedding: Equatable, Sendable, Codable {
    public static let dimension = 512
    public static let byteLength = dimension * 4

    public let values: [Float]   // length 512, unit L2 norm

    public init(values: [Float]) {
        precondition(values.count == Embedding.dimension, "embedding must be 512-d")
        self.values = Embedding.l2normalised(values)
    }

    /// Initialises from a raw 2048-byte little-endian blob. Returns nil if the byte count is wrong
    /// rather than crashing, so a corrupted roster row is skipped rather than bringing down the app.
    public init?(blob: Data) {
        guard blob.count == Embedding.byteLength else { return nil }
        var floats = [Float](repeating: 0, count: Embedding.dimension)
        _ = floats.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        self.init(values: floats)
    }

    public var blob: Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Cosine similarity == dot product because both vectors are unit-norm.
    public func cosineSimilarity(to other: Embedding) -> Double {
        var dot: Float = 0
        vDSP_dotpr(values, 1, other.values, 1, &dot, vDSP_Length(Embedding.dimension))
        return Double(dot)
    }

    private static func l2normalised(_ v: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        norm = sqrt(norm)
        guard norm > 0 else { return v }
        var out = [Float](repeating: 0, count: v.count)
        var divisor = norm
        vDSP_vsdiv(v, 1, &divisor, &out, 1, vDSP_Length(v.count))
        return out
    }

    // Codable: explicit implementations required because custom inits prevent synthesis.
    private enum CodingKeys: String, CodingKey { case values }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let v = try c.decode([Float].self, forKey: .values)
        guard v.count == Embedding.dimension else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: c.codingPath,
                debugDescription: "embedding must be \(Embedding.dimension)-d, got \(v.count)"))
        }
        self.init(values: v)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(values, forKey: .values)
    }
}
