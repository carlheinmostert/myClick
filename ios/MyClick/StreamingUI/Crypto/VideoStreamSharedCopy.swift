import Foundation
import RecognitionKit

/// Builds the recipient-specific Stream rendition for a reviewed video.
///
/// The pocket render is already privacy-safe for local review, but a Click can have stricter distribution
/// consent. This re-renders that already-obscured movie with every sharing-off, unknown, or editorial-reveal
/// track obscured. It never reads the clear original and preserves the reviewed movie's audio unchanged.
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

            if let personID = track.personID {
                blurredPersonIDs.insert(personID)
            }
            recipientTimeline.tracks[index].verdict = .obscure
            recipientTimeline.tracks[index].editorialReveal = false
        }

        // No additional recipient masking is needed: use the already-obscured review movie verbatim.
        guard recipientTimeline != timeline else {
            return Result(movie: reviewedMovie, blurredPersonIDs: [])
        }

        let directory = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let input = directory.appendingPathComponent("stream-review-\(token).mov")
        let output = directory.appendingPathComponent("stream-shared-\(token).mov")
        try FileProtection.writeProtected(reviewedMovie, to: input)
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }

        // A timeline override skips recognition and only applies stricter recipient masking. The movie renderer
        // remuxes the source audio unchanged, matching the capture render's audio contract.
        _ = try VideoRenderWorker.renderMovie(at: input, to: output,
                                              engine: RecognitionEngine(
                                                pipeline: DefaultRecognitionPipeline(
                                                    threshold: Matcher.defaultThreshold)),
                                              obscurer: obscurer,
                                              roster: [],
                                              onProgress: nil,
                                              timelineOverride: recipientTimeline,
                                              shutterStill: nil,
                                              governanceCheck: nil)
        return Result(movie: try Data(contentsOf: output), blurredPersonIDs: blurredPersonIDs)
    }
}
