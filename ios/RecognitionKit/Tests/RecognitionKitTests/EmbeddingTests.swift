import XCTest
import Foundation
@testable import RecognitionKit

final class EmbeddingTests: XCTestCase {
    func test_blobRoundTrip_preservesValues() {
        let raw = (0..<512).map { Float($0 % 7) - 3 }
        let e = Embedding(values: raw)
        let restored = Embedding(blob: e.blob)
        XCTAssertEqual(restored.values.count, 512)
        // After defensive L2 re-normalisation, the unit-norm vectors match.
        for i in 0..<512 {
            XCTAssertEqual(restored.values[i], e.values[i], accuracy: 1e-5)
        }
    }

    func test_isUnitNorm_afterInit() {
        let e = Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        let norm = sqrt(e.values.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)
    }

    func test_cosineSimilarity_ofIdenticalVectors_isOne() {
        let e = Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        XCTAssertEqual(e.cosineSimilarity(to: e), 1.0, accuracy: 1e-4)
    }

    func test_blob_is2048Bytes() {
        let e = Embedding(values: (0..<512).map { _ in 1 })
        XCTAssertEqual(e.blob.count, 2048)
    }
}
