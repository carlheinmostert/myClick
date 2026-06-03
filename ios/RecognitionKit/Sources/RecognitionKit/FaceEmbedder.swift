import CoreGraphics

/// Adapts the lifted MobileFaceNetEmbedder (Data out) to RecognitionKit's Embedding type.
public struct FaceEmbedder {
    private let core: MobileFaceNetEmbedder

    public init() { self.core = .shared }

    // Package-internal init used in tests to inject a specific instance.
    init(core: MobileFaceNetEmbedder) { self.core = core }

    public func embed(face: CGImage) throws -> Embedding {
        Embedding(blob: try core.embed(face: face))
    }
}
