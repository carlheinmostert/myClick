import XCTest
import CoreGraphics
@testable import MyClick

/// Mid-clip Show-anyway scrub helpers (#679) — Pass-1 frame mapping + faces-at-time.
final class VideoShowAnywayScrubTests: XCTestCase {

    private func obs(frame: Int, rect: CGRect = CGRect(x: 10, y: 10, width: 20, height: 20))
        -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: false, similarity: 0,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    private func timeline(lateEntryAt frame: Int) -> (VideoTrackTimeline, UUID) {
        let trackID = UUID()
        let track = VideoTrack(
            id: trackID,
            observations: [
                obs(frame: frame, rect: CGRect(x: 40, y: 40, width: 30, height: 30)),
                obs(frame: frame + 1, rect: CGRect(x: 42, y: 41, width: 30, height: 30)),
            ],
            personID: nil, personName: nil, verdict: .obscure)
        return (VideoTrackTimeline(tracks: [track]), trackID)
    }

    func test_nearestFrameIndex_mapsTwoSecondsIntoLateEntryClip() {
        // 60 frames @ ~30fps ≈ 2s duration; person enters at frame 60 of a 90-frame clip.
        let trackID = UUID()
        var observations: [VideoTrackObservation] = []
        for i in 0..<90 {
            // Empty early frames: only emit from frame 60 (≈2s of 3s).
            if i >= 60 {
                observations.append(obs(frame: i))
            }
        }
        // Also need early frames represented somehow for maxFrameIndex — max is 89 from late obs.
        // Add a different early track so maxFrame spans the whole clip? For mapping we need
        // maxFrameIndex across ALL observations. If only late track exists, max=89 min=60 —
        // nearestFrameIndex still scales 0…89. At t=0 → frame 0 (no face); at t=2 of 3 → ~60.
        let late = VideoTrack(id: trackID, observations: observations,
                              personID: nil, personName: nil, verdict: .obscure)
        let timeline = VideoTrackTimeline(tracks: [late])
        XCTAssertEqual(timeline.maxFrameIndex, 89)
        // `movie: nil` — this fixture's observed frames span the whole movie, so the documented
        // proportional fallback is exact here. The truth arms live in `VideoMarkerMovieTruthTests`.
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 0, durationSeconds: 3, movie: nil), 0)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 2, durationSeconds: 3, movie: nil), 60)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 3, durationSeconds: 3, movie: nil), 89)
    }

    func test_facesOnFrame_emptyAtPoster_presentAtMidClip() {
        let (timeline, trackID) = timeline(lateEntryAt: 30)
        let native = CGSize(width: 100, height: 100)
        let transform = CGAffineTransform.identity

        let atZero = timeline.faces(onFrame: 0, nativeSize: native, transform: transform)
        XCTAssertTrue(atZero.isEmpty, "no face on first frame — honest empty for mid-clip entry")

        let atMid = timeline.faces(onFrame: 30, nativeSize: native, transform: transform)
        XCTAssertEqual(atMid.count, 1)
        XCTAssertEqual(atMid[0].id, trackID)
        XCTAssertTrue(atMid[0].isHidden)
        XCTAssertEqual(atMid[0].rect, CGRect(x: 40, y: 40, width: 30, height: 30))
    }

    func test_facesOnFrame_respectsEditorialReveal() {
        let (base, trackID) = timeline(lateEntryAt: 5)
        let revealed = base.applyingEditorialReveal(trackID: trackID)
        let faces = revealed.faces(onFrame: 5, nativeSize: CGSize(width: 100, height: 100),
                                   transform: .identity)
        XCTAssertEqual(faces.count, 1)
        XCTAssertFalse(faces[0].isHidden)
        XCTAssertEqual(faces[0].editorialReveal, true)
        XCTAssertNil(faces[0].personID)
    }

    func test_posterFaces_delegatesToFirstObservationFrame() {
        let (timeline, trackID) = timeline(lateEntryAt: 12)
        let poster = timeline.posterFaces(nativeSize: CGSize(width: 100, height: 100),
                                          transform: .identity)
        // First observation frame is 12 — posterFaces uses min observation frame, not forced 0.
        XCTAssertEqual(poster.count, 1)
        XCTAssertEqual(poster[0].id, trackID)
        XCTAssertEqual(timeline.faces(onFrame: 12, nativeSize: CGSize(width: 100, height: 100),
                                      transform: .identity), poster)
    }

    func test_nearestFrameIndex_emptyTimeline_isNil() {
        let timeline = VideoTrackTimeline(tracks: [])
        XCTAssertNil(timeline.maxFrameIndex)
        XCTAssertNil(timeline.nearestFrameIndex(timeSeconds: 1, durationSeconds: 2, movie: nil))
        // The nil gate outranks every arm — a movie truth cannot conjure a frame from no observations.
        XCTAssertNil(timeline.nearestFrameIndex(
            timeSeconds: 1, durationSeconds: 2,
            movie: .init(videoDurationSeconds: 2, frameCount: 60)))
    }
}
