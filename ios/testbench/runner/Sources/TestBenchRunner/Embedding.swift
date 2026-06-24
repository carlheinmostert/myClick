import Foundation
import RecognitionKit

// MARK: - Dev-account embedding loader

struct DevEmbedding {
    /// The dev account's enrolled face as RecognitionKit Embeddings (512-d,
    /// L2-normalised) — ONE per enrolment pose. A detected face is matched
    /// against the MAX similarity over these, exactly like the app's `Matcher`
    /// (these wrap as bare, untiered captures, so the base bar applies to all
    /// of them and max-over-templates IS the full production rule).
    ///
    /// fixtures/embedding.json is a JSON array-of-arrays (`[[Float]]`, one
    /// 512-float array per pose). A bare single array (`[Float]`) is still
    /// accepted — for the zero-example fixture and older single-pose exports.
    let embeddings: [Embedding]

    init(testbenchRoot: URL) throws {
        let path = testbenchRoot
            .appendingPathComponent("fixtures")
            .appendingPathComponent("embedding.json")
        let data = try Data(contentsOf: path)

        let templates: [[Float]]
        if let multi = try? JSONDecoder().decode([[Float]].self, from: data) {
            templates = multi
        } else {
            templates = [try JSONDecoder().decode([Float].self, from: data)]
        }

        guard !templates.isEmpty else { throw EmbeddingError.empty }
        for t in templates where t.count != Embedding.dimension {
            throw EmbeddingError.wrongDimension(t.count)
        }
        // Embedding's initialiser re-normalises defensively; a zero array stays
        // zero (norm 0), which is the intended example behaviour. The dimension
        // is already validated above, so the throwing init never fails here.
        self.embeddings = try templates.map { try Embedding(values: $0) }
    }

    enum EmbeddingError: Error {
        case wrongDimension(Int)
        case empty
    }
}
