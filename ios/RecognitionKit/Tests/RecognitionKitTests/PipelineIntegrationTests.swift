import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class PipelineIntegrationTests: XCTestCase {
    private func loadFixture(_ base: String) throws -> CGImage {
        let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
        var url: URL?
        for e in exts {
            if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break }
        }
        guard let found = url else {
            throw XCTSkip("fixture \(base) not present; drop local face images to run this test")
        }
        let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
        let ctx = CIContext()
        return try XCTUnwrap(ctx.createCGImage(ci, from: ci.extent))
    }

    private func embedLargestFace(_ base: String, _ pipeline: RecognitionPipeline) throws -> Embedding {
        let img = try loadFixture(base)
        let boxes = try pipeline.detectFaces(in: img)
        let largest = try XCTUnwrap(boxes.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }))
        let crop = try XCTUnwrap(img.cropping(to: largest.rect))
        return try pipeline.embed(face: crop)
    }

    func test_enrolledPersonMatches_strangerDoesNot() throws {
        // Use a provisional threshold to assemble the pipeline; the assertion below does
        // not depend on its exact value (we derive a separating threshold from the data).
        let probe = DefaultRecognitionPipeline(threshold: 0.5)

        let aTemplate = try embedLargestFace("personA_1", probe)
        let aCapture = QualityCapture(pose: "straight", embedding: aTemplate, score: -1, yaw: 0, pitch: 0)
        let roster = [EnrolledPerson(name: "A", captures: [aCapture])]

        let aProbe = try embedLargestFace("personA_2", probe) // same person A
        let bProbe = try embedLargestFace("personB_1", probe) // different person B

        let aScore = aProbe.cosineSimilarity(to: aTemplate)
        let bScore = bProbe.cosineSimilarity(to: aTemplate)

        // The enrolled person must score strictly higher than the stranger (separable).
        XCTAssertGreaterThan(aScore, bScore, "aScore=\(aScore) bScore=\(bScore)")

        // A threshold midway between the two must accept A and reject B.
        let mid = (aScore + bScore) / 2.0
        let tuned = DefaultRecognitionPipeline(threshold: mid)
        XCTAssertTrue(tuned.match(aProbe, against: roster).isMatch, "aScore=\(aScore) mid=\(mid)")
        XCTAssertFalse(tuned.match(bProbe, against: roster).isMatch, "bScore=\(bScore) mid=\(mid)")
    }
}
