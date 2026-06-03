// MyClick/Camera/CapturePipeline.swift
import CoreGraphics
import RecognitionKit
import os

/// Serialises rigorous capture processing so the recognition pipeline is never run concurrently
/// with itself. Produces a ReviewItem for the tray (no saving here). Logs per-capture timing.
actor CapturePipeline {
    struct ProcessingFailed: Error {}
    private let processor: CaptureProcessor
    private let log = Logger(subsystem: "camera.myclick", category: "capture")

    init(processor: CaptureProcessor) { self.processor = processor }

    /// Process one capture into a review item. Returns the item and processing duration in ms.
    /// Throws ProcessingFailed (fail-closed) if no item could be produced.
    func run(original: CGImage, roster: [EnrolledPerson]) throws -> (item: ReviewItem, ms: Int) {
        let start = DispatchTime.now()
        guard let item = processor.process(original, roster: roster) else { throw ProcessingFailed() }
        let ms = Int(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
        log.log("capture processed: \(item.faces.count) faces in \(ms) ms")
        return (item, ms)
    }
}
