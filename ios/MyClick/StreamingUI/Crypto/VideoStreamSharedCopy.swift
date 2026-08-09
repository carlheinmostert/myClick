import Foundation
import RecognitionKit

/// Builds a recipient-specific movie from the already-obscured reviewed render.
/// It never opens the clear original and preserves source audio through the movie renderer.
struct VideoStreamSharedCopy {
    struct Result {
        let movie: Data
        let blurredPersonIDs: Set<UUID>
    }

    let obscurer: ImageObscuring

    init(obscurer: ImageObscuring = SegmentationObscurer()) {
        self.obscurer = obscurer
    }

    func build(reviewedMovie: Data,
               timeline: VideoTrackTimeline,
               distributeByPerson: [UUID: Bool]) throws -> Result {
        var recipientTimeline = timeline
        var blurredPersonIDs: Set<UUID> = []

        for index in recipientTimeline.tracks.indices {
            let track = recipientTimeline.tracks[index]
            let permitted = track.editorialReveal != true
                && track.personID.flatMap { distributeByPerson[$0] } == true
            guard !permitted else { continue }

            if let personID = track.personID { blurredPersonIDs.insert(personID) }
            recipientTimeline.tracks[index].verdict = .obscure
            recipientTimeline.tracks[index].editorialReveal = false
        }

        guard recipientTimeline != timeline else {
            return Result(movie: reviewedMovie, blurredPersonIDs: [])
        }

        let token = UUID().uuidString
        let input = FileManager.default.temporaryDirectory
            .appendingPathComponent("stream-review-\(token).mov")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("stream-shared-\(token).mov")
        try FileProtection.writeProtected(reviewedMovie, to: input)
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }

        _ = try VideoRenderWorker.renderMovie(
            at: input,
            to: output,
            engine: RecognitionEngine(
                pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            timelineOverride: recipientTimeline,
            shutterStill: nil
        )
        return Result(movie: try Data(contentsOf: output),
                      blurredPersonIDs: blurredPersonIDs)
    }
}
