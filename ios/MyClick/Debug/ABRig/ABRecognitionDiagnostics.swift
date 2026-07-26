#if DEBUG
import CoreGraphics
import Foundation
import os
import RecognitionKit

/// DEBUG-only per-face recognition telemetry for the A-B rig, written to a plain-text file INSIDE the app
/// container so a device run can be read back with `xcrun devicectl device copy from` (os_log is effectively
/// unreadable off a real phone — see the device-diagnostics pattern used elsewhere in this rig).
///
/// WHY: a Mode-B import that returns "everyone is a stranger" is ambiguous on device — is a known person
/// scoring just UNDER the operating threshold (a tuning problem), scoring wildly wrong (an enrolment /
/// alignment problem), or is the roster simply EMPTY (a provisioning problem, in which case every score is
/// meaningless)? `RecognizedFace` already carries the unconditional best candidate (`bestPersonName` /
/// `bestScore`) alongside the threshold-gated decision, so the answer only needs surfacing, never
/// re-computing. Nothing here re-runs recognition: it records exactly what the pipeline decided.
///
/// PRIVACY: value telemetry only — rects, booleans, scores, and person NAMES that are already in this
/// account's own roster. No embeddings, no crops, no image data, no identifiers beyond the display name.
/// Wholly compiled out of Release.
enum ABRecognitionDiagnostics {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABRecognitionDiagnostics")

    /// `Documents/ab-rig/diagnostics/recognition.log` — under the rig's existing staging root so the
    /// orchestrator pulls diagnostics from the same place it pushes fixtures.
    static var logURL: URL {
        ABRigStaging.defaultBase
            .appendingPathComponent("diagnostics", isDirectory: true)
            .appendingPathComponent("recognition.log")
    }

    /// Serialises appends. The observer fires from the importer's detached compute task, and a batch import
    /// could in principle overlap another writer; one lock keeps lines from interleaving mid-line.
    private static let lock = NSLock()

    private static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Build the sink `CaptureProcessor` calls once per processed image. The operating knobs (`threshold`,
    /// `minFaceRatio`) are captured here because the RESOLVER lives at the assembly point
    /// (`ViewfinderModel.importImages`) — logging them means the log records the operating point the
    /// pipeline ACTUALLY ran at, not one re-derived later from possibly-changed settings.
    static func observer(threshold: Double,
                         minFaceRatio: Double) -> @Sendable (_ faces: [RecognizedFace], _ imageSize: CGSize,
                                                             _ rosterCount: Int, _ headFallbackCount: Int) -> Void {
        { faces, imageSize, rosterCount, headFallbackCount in
            record(faces: faces, imageSize: imageSize, rosterCount: rosterCount,
                   headFallbackCount: headFallbackCount, threshold: threshold, minFaceRatio: minFaceRatio)
        }
    }

    /// Append one import's worth of lines: a header describing the operating point, then one line per
    /// DETECTED face — including strangers, which is the whole point (a rejected face still names its best
    /// candidate and the score it was rejected at).
    static func record(faces: [RecognizedFace], imageSize: CGSize, rosterCount: Int,
                       headFallbackCount: Int, threshold: Double, minFaceRatio: Double) {
        var lines: [String] = []
        lines.append("[\(timestampFormatter.string(from: Date()))] IMPORT"
                     + " image=\(Int(imageSize.width))x\(Int(imageSize.height))"
                     + " threshold=\(fixed(threshold)) minFaceRatio=\(fixed(minFaceRatio))"
                     + " roster=\(rosterCount) faces=\(faces.count) headFallback=\(headFallbackCount)")
        if rosterCount == 0 {
            lines.append("  WARNING roster is EMPTY — every face below is a stranger by construction and the scores mean nothing")
        }
        for (index, face) in faces.enumerated() {
            lines.append(line(index: index, face: face))
        }
        append(lines.joined(separator: "\n") + "\n")
    }

    /// One face. `person` is the threshold-GATED decision (empty unless matched); `best` / `bestScore` are
    /// the UNCONDITIONAL best roster candidate, present even for a stranger — the pair that says whether a
    /// known person landed just under the bar or nowhere near it.
    private static func line(index: Int, face: RecognizedFace) -> String {
        "  face[\(index)] isMatch=\(face.isMatch)"
            + " person=\(quoted(face.personName))"
            + " best=\(quoted(face.bestPersonName))"
            + " bestScore=\(fixed(face.bestScore))"
            + " similarity=\(fixed(face.similarity))"
            + " eyesAligned=\(face.eyesAligned.map(String.init) ?? "-")"
            + " embedFailed=\(face.embedFailed)"
            + " rect=\(Int(face.rect.width.rounded()))x\(Int(face.rect.height.rounded()))"
            + "@(\(Int(face.rect.origin.x.rounded())),\(Int(face.rect.origin.y.rounded())))"
    }

    /// Full precision matters here — the question is whether a score sits a hair under the bar.
    private static func fixed(_ value: Double) -> String {
        value.isFinite ? String(format: "%.4f", value) : "nan"
    }

    private static func quoted(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "-" }
        return "\"\(value)\""
    }

    /// Best-effort APPEND (never overwrite): a diagnostics write must never break an import, so every
    /// failure is logged and swallowed. A locked device can legitimately refuse the write.
    private static func append(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        let url = logURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = Data(text.utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            log.error("ABRecognitionDiagnostics: could not append to the recognition log (\(error.localizedDescription, privacy: .public))")
        }
    }
}

extension CaptureProcessor {
    /// A copy of this processor with the A-B rig's per-face telemetry sink installed. Returning a COPY
    /// keeps the production assembly (`CaptureProcessor(detector:pipeline:)`) untouched and confines the
    /// diagnostic to the ONE processor the Mode-B import path builds — the shutter path's processors are
    /// unaffected, so a capture never writes to this log.
    func withABRecognitionDiagnostics(threshold: Double, minFaceRatio: Double) -> CaptureProcessor {
        var copy = self
        copy.debugRecognitionObserver = ABRecognitionDiagnostics.observer(threshold: threshold,
                                                                          minFaceRatio: minFaceRatio)
        return copy
    }
}
#endif
