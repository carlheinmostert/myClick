// MyClick/Camera/CapturePipeline.swift
import CoreGraphics
import RecognitionKit
import os

/// Serialises rigorous capture processing so the recognition pipeline is never run concurrently
/// with itself. Produces a ReviewItem for the tray (no saving here). Logs per-capture timing.
actor CapturePipeline {
    /// Fail-closed processing error, now carrying the failing STAGE of the Mode A pipeline so detection
    /// vs embedding vs matching vs obscuring vs encoding failures are distinguishable in diagnostics
    /// without attaching Xcode in the field. Previously an empty struct, which collapsed every distinct
    /// failure into one contextless error (issue #19). The user-facing message stays generic; the stage
    /// is the engineering signal, logged by the caller (see ViewfinderModel).
    ///
    /// Stage coverage:
    ///  - `.detection` — the rigorous detection fan-out produced nothing to review (e.g. Vision's tiled
    ///    pass threw). This is the only hard-fail inside `CaptureProcessor.process`, which returns nil;
    ///    `run` maps that nil to `.detection` here.
    ///  - `.embedding` / `.matching` — per-face embed/match failures are handled fail-closed INSIDE
    ///    `process` (the face is hidden, the capture proceeds), so they are not thrown today. They are
    ///    part of the vocabulary so a future hard-fail site (or the render step) can name them precisely.
    ///  - `.obscuring` / `.encoding` — the review tray's render + save step (SegmentationObscurer /
    ///    PhotoLibrarySaver) and the camera-output path can fail here; named so a future hard-fail site
    ///    can throw a specific case rather than a contextless one. None are thrown today — the camera-nil
    ///    press path surfaces `lastError` without entering the pipeline.
    enum ProcessingFailed: Error, CustomStringConvertible {
        /// The detection fan-out produced no result to review (fail-closed).
        case detection
        /// A face embedding could not be computed.
        case embedding
        /// A computed embedding could not be matched against the roster.
        case matching
        /// The obscure/render step failed to produce a safe image.
        case obscuring
        /// The capture output / final image could not be encoded.
        case encoding

        var description: String {
            switch self {
            case .detection: return "detection"
            case .embedding: return "embedding"
            case .matching:  return "matching"
            case .obscuring: return "obscuring"
            case .encoding:  return "encoding"
            }
        }
    }

    private let processor: CaptureProcessor
    private let log = Logger(subsystem: "camera.myclick", category: "capture")

    init(processor: CaptureProcessor) { self.processor = processor }

    /// Process one capture into a review item. Returns the item and processing duration in ms.
    /// Throws `ProcessingFailed.detection` (fail-closed) if the detection fan-out produced no item.
    func run(original: CGImage, roster: [EnrolledPerson]) throws -> (item: ReviewItem, ms: Int) {
        let start = DispatchTime.now()
        // `process` returns nil only when the rigorous detection fan-out failed (its tiled pass threw);
        // every other stage is fail-closed in place. Name that stage instead of throwing contextlessly.
        guard let item = processor.process(original, roster: roster) else { throw ProcessingFailed.detection }
        // Guard the UInt64 subtraction: if the monotonic clock appears to go backwards
        // (skew / reordering), `now - start` would underflow-trap in a debug build. Clamp to 0.
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsedNanos = now >= start.uptimeNanoseconds ? now - start.uptimeNanoseconds : 0
        let ms = Int(Double(elapsedNanos) / 1_000_000)
        log.log("capture processed: \(item.faces.count) faces in \(ms) ms")
        return (item, ms)
    }
}
