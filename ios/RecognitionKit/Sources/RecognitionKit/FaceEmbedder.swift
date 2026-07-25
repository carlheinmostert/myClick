import CoreGraphics

/// Adapts the canonical MobileFaceNetEmbedder (Data out) to RecognitionKit's Embedding type.
/// myClick consumes the embedder through this adapter; homefit consumes the
/// public MobileFaceNetEmbedder type directly (see README.md).
///
/// Declares the `FaceEmbedding` seam it has always satisfied structurally. The protocol's own doc
/// already described this type as "one conformer" and `embed(face:)` already matched the
/// requirement verbatim, but the conformance was never written down — so every consumer wanting
/// the embed slice had to inject a whole `DefaultRecognitionPipeline` (matcher and all) just to
/// get an embedder. Stating it is additive and behaviour-preserving (Refs #263, #814).
public struct FaceEmbedder: FaceEmbedding {
    private let core: MobileFaceNetEmbedder

    public init() { self.core = .shared }

    // Package-internal init used in tests to inject a specific instance.
    init(core: MobileFaceNetEmbedder) { self.core = core }

    public func embed(face: CGImage) throws -> Embedding {
        try Embedding(blob: try core.embed(face: face))
    }
}
