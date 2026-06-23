import Foundation
import Accelerate

/// Thrown by `Embedding`'s public initialisers when the input is not the
/// expected 512-d (`[Float]`) / 2048-byte (`Data`) shape. Recoverable: callers
/// on the recognition path fail closed — a malformed embedding is treated as
/// "not a recognised face" (the record is skipped / the face stays obscured),
/// never an app crash. See issue #297.
public struct EmbeddingDimensionError: Error, Equatable {
    /// The dimension the input actually had (float count for `values`, byte
    /// count for `blob`), for diagnostics.
    public let actual: Int
    /// The dimension the input should have had.
    public let expected: Int

    public init(actual: Int, expected: Int) {
        self.actual = actual
        self.expected = expected
    }
}

/// A 512-dimensional, L2-normalised face embedding.
/// The backing wire form is the 2048-byte (512 x Float32 little-endian) blob the model emits.
public struct Embedding: Equatable, Sendable, Codable {
    public static let dimension = 512
    public static let byteLength = dimension * 4

    public let values: [Float]   // length 512, unit L2 norm

    /// Builds an embedding from a 512-d float vector, L2-normalising it.
    /// Throws `EmbeddingDimensionError` on a wrong-length input rather than
    /// trapping, so untrusted input fails closed instead of crashing (#297).
    public init(values: [Float]) throws {
        guard values.count == Embedding.dimension else {
            throw EmbeddingDimensionError(actual: values.count, expected: Embedding.dimension)
        }
        self.values = Embedding.l2normalised(values)
    }

    /// Builds an embedding from the 2048-byte little-endian Float32 wire blob.
    /// Throws `EmbeddingDimensionError` on a wrong-length blob rather than
    /// trapping, so untrusted input fails closed instead of crashing (#297).
    public init(blob: Data) throws {
        guard blob.count == Embedding.byteLength else {
            throw EmbeddingDimensionError(actual: blob.count, expected: Embedding.byteLength)
        }
        var floats = [Float](repeating: 0, count: Embedding.dimension)
        _ = floats.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        try self.init(values: floats)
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
        try self.init(values: v)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(values, forKey: .values)
    }
}
