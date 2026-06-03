import Foundation

// MARK: - Dev-account embedding loader

struct DevEmbedding {
    /// 2048-float face embedding for the dev account's enrolled face.
    let vector: [Float]

    init(testbenchRoot: URL) throws {
        let path = testbenchRoot
            .appendingPathComponent("fixtures")
            .appendingPathComponent("embedding.json")
        let data = try Data(contentsOf: path)
        let decoded = try JSONDecoder().decode([Float].self, from: data)
        guard decoded.count == 2048 else {
            throw EmbeddingError.wrongDimension(decoded.count)
        }
        self.vector = decoded
    }

    enum EmbeddingError: Error {
        case wrongDimension(Int)
    }
}

// MARK: - Cosine similarity

func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
    precondition(a.count == b.count, "Vectors must have equal length")
    var dot: Float = 0
    var normA: Float = 0
    var normB: Float = 0
    for i in 0 ..< a.count {
        dot   += a[i] * b[i]
        normA += a[i] * a[i]
        normB += b[i] * b[i]
    }
    let denom = normA.squareRoot() * normB.squareRoot()
    guard denom > 0 else { return 0 }
    return dot / denom
}
