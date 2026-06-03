import CoreGraphics

/// The shared-library seam: image in, recognition result out.
/// Knows nothing about cameras, app state, crypto, storage, or UI.
public protocol RecognitionPipeline {
    func detectFaces(in image: CGImage) throws -> [FaceBox]
    func embed(face: CGImage) throws -> Embedding
    func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult
}

public struct DefaultRecognitionPipeline: RecognitionPipeline {
    private let detector: FaceDetector
    private let embedder: FaceEmbedder
    private let matcher: Matcher

    public init(threshold: Double) {
        self.detector = FaceDetector()
        self.embedder = FaceEmbedder()
        self.matcher = Matcher(threshold: threshold)
    }

    public func detectFaces(in image: CGImage) throws -> [FaceBox] { try detector.detectFaces(in: image) }
    public func embed(face: CGImage) throws -> Embedding { try embedder.embed(face: face) }
    public func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        matcher.match(e, against: roster)
    }
}
