import Foundation
import RecognitionKit

// MARK: - Dev-account embedding loader

struct DevEmbedding {
    /// The dev account's enrolled face as a real RecognitionKit Embedding
    /// (512-d, L2-normalised). Built from the 512-float JSON array in
    /// fixtures/embedding.json so the bench matches faces exactly the way
    /// the iOS app does.
    let embedding: Embedding

    init(testbenchRoot: URL) throws {
        let path = testbenchRoot
            .appendingPathComponent("fixtures")
            .appendingPathComponent("embedding.json")
        let data = try Data(contentsOf: path)
        let decoded = try JSONDecoder().decode([Float].self, from: data)
        guard decoded.count == Embedding.dimension else {
            throw EmbeddingError.wrongDimension(decoded.count)
        }
        // Embedding's initialiser re-normalises defensively; a zero array
        // stays zero (norm 0), which is the intended example behaviour.
        self.embedding = Embedding(values: decoded)
    }

    enum EmbeddingError: Error {
        case wrongDimension(Int)
    }
}
