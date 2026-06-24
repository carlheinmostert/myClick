import CoreGraphics

/// Adapts the canonical MobileFaceNetEmbedder (Data out) to RecognitionKit's Embedding type.
/// myClick consumes the embedder through this adapter; homefit consumes the
/// public MobileFaceNetEmbedder type directly (see README.md).
public struct FaceEmbedder {
    private let core: MobileFaceNetEmbedder

    public init() { self.core = .shared }

    // Package-internal init used in tests to inject a specific instance.
    init(core: MobileFaceNetEmbedder) { self.core = core }

    public func embed(face: CGImage) throws -> Embedding {
        try Embedding(blob: try core.embed(face: face))
    }
}
