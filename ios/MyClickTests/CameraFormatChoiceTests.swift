import XCTest
@testable import MyClick

/// Regression guard for the item-55 camera-format WEDGE (issue #153). Item 55 made the saved still come from the
/// live `AVCaptureVideoDataOutput` frame and, to keep it full-resolution, pinned the device's largest-AREA format
/// with no streamability test. On a real iPhone 17 Pro that largest format is a ~48MP PHOTO-class format the data
/// output cannot stream continuously; forcing it made the session fail to run, and the self-heal loop re-pinned the
/// same impossible format, hammering and WEDGING mediaserverd (camera dead until a reboot). The path was invisible
/// to the simulator (it early-returns under the rig) AND `AVCaptureDevice.Format` cannot be constructed in a test,
/// so the bug had no regression seam. `CameraSession.chooseStreamingFormatIndex` lifts the decision onto a plain,
/// constructible `VideoFormatCandidate`, and these tests PIN it: a 48MP photo format is NEVER chosen, the largest
/// STREAMABLE format within the area ceiling wins, and non-streamable / over-ceiling / low-frame-rate / empty cases
/// resolve safely.
final class CameraFormatChoiceTests: XCTestCase {

    /// The named ceiling under test — the largest STREAMABLE video area (~12MP). Mirrors the production constant so a
    /// change there flags here too.
    private let ceiling = CameraSession.maxStreamingFormatArea

    // MARK: The core wedge regression — never pick the unstreamable 48MP photo format

    func test_picksLargestStreamableWithinCeiling_neverThe48MPPhotoFormat() {
        let candidates = [
            // A 48MP photo-class format: largest AREA, but NOT a streaming pixel format. The pre-fix `max { area }`
            // picked exactly this and wedged the camera. It must never be chosen.
            VideoFormatCandidate(width: 8064, height: 6048, maxFrameRate: 30, isStreamingPixelFormat: false),
            // 4K video — streamable, but smaller area than the 12MP video below.
            VideoFormatCandidate(width: 3840, height: 2160, maxFrameRate: 60, isStreamingPixelFormat: true),
            // 12MP full-sensor video — the largest STREAMABLE format within the ceiling. The correct choice.
            VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 30, isStreamingPixelFormat: true),
            // 1080p video — streamable but smallest.
            VideoFormatCandidate(width: 1920, height: 1080, maxFrameRate: 30, isStreamingPixelFormat: true),
        ]
        let chosen = CameraSession.chooseStreamingFormatIndex(candidates)
        XCTAssertEqual(chosen, 2, "should pick the 4032x3024 streamable format, not the 48MP photo format")
        XCTAssertEqual(candidates[chosen!].width, 4032)
        XCTAssertEqual(candidates[chosen!].height, 3024)
    }

    // MARK: Over-ceiling exclusion — even a STREAMING-subtype 48MP is excluded by area

    func test_excludes48MPEvenWhenStreamingSubtype_overAreaCeiling() {
        let candidates = [
            // A hypothetical 48MP that IS a 420f streaming subtype but is OVER the area ceiling — still excluded, so
            // the cap (not only the pixel-format test) is load-bearing.
            VideoFormatCandidate(width: 8064, height: 6048, maxFrameRate: 30, isStreamingPixelFormat: true),
            // 4K video — the largest within the ceiling.
            VideoFormatCandidate(width: 3840, height: 2160, maxFrameRate: 60, isStreamingPixelFormat: true),
        ]
        let chosen = CameraSession.chooseStreamingFormatIndex(candidates)
        XCTAssertEqual(chosen, 1, "an over-ceiling format must be excluded even with a streaming subtype")
        XCTAssertEqual(candidates[chosen!].width, 3840)
        XCTAssertEqual(candidates[chosen!].height, 2160)
    }

    // MARK: Frame-rate floor — below 30fps is a still format, not streamable

    func test_excludesFormatBelow30fps() {
        let candidates = [
            // A larger format that only reaches 24fps — a still-photo cadence, excluded as unstreamable.
            VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 24, isStreamingPixelFormat: true),
            // 4K at 60fps — chosen instead even though it is smaller.
            VideoFormatCandidate(width: 3840, height: 2160, maxFrameRate: 60, isStreamingPixelFormat: true),
        ]
        let chosen = CameraSession.chooseStreamingFormatIndex(candidates)
        XCTAssertEqual(chosen, 1, "a sub-30fps format must be excluded as unstreamable")
        XCTAssertEqual(candidates[chosen!].maxFrameRate, 60)
    }

    func test_includesExactly30fps() {
        // 30fps is the floor and must qualify (>=, not >).
        let candidates = [
            VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 30, isStreamingPixelFormat: true)
        ]
        XCTAssertEqual(CameraSession.chooseStreamingFormatIndex(candidates), 0)
    }

    // MARK: Degenerate inputs — nil, never a crash

    func test_emptyList_returnsNil() {
        XCTAssertNil(CameraSession.chooseStreamingFormatIndex([]))
    }

    func test_noStreamableFormat_returnsNil() {
        let candidates = [
            // All non-streamable or out of range — the caller must leave the preset's format and log loud.
            VideoFormatCandidate(width: 8064, height: 6048, maxFrameRate: 30, isStreamingPixelFormat: false),
            VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 24, isStreamingPixelFormat: true),
            VideoFormatCandidate(width: 9000, height: 9000, maxFrameRate: 30, isStreamingPixelFormat: true),
        ]
        XCTAssertNil(CameraSession.chooseStreamingFormatIndex(candidates))
    }

    // MARK: Deterministic tie-break — first of equal area wins

    func test_equalArea_picksFirst() {
        let candidates = [
            VideoFormatCandidate(width: 3840, height: 2160, maxFrameRate: 30, isStreamingPixelFormat: true),
            // Same area as index 0 (3840*2160 == 2160*3840) — index 0 must win on the strict-`>` tie-break.
            VideoFormatCandidate(width: 2160, height: 3840, maxFrameRate: 30, isStreamingPixelFormat: true),
        ]
        XCTAssertEqual(CameraSession.chooseStreamingFormatIndex(candidates), 0)
    }

    // MARK: The invariant the regression depends on — every chosen result is small + streamable

    func test_everyNonNilResult_isWithinCeilingAndStreaming() {
        // A spread of realistic + adversarial candidate lists. For every list that yields a choice, the chosen
        // candidate MUST be within the area ceiling and a streaming pixel format — the two properties whose absence
        // wedged mediaserverd. This is the property-level guard the device bug needed.
        let lists: [[VideoFormatCandidate]] = [
            [VideoFormatCandidate(width: 8064, height: 6048, maxFrameRate: 30, isStreamingPixelFormat: false),
             VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 30, isStreamingPixelFormat: true)],
            [VideoFormatCandidate(width: 3840, height: 2160, maxFrameRate: 60, isStreamingPixelFormat: true),
             VideoFormatCandidate(width: 1920, height: 1080, maxFrameRate: 30, isStreamingPixelFormat: true)],
            [VideoFormatCandidate(width: 4032, height: 3024, maxFrameRate: 30, isStreamingPixelFormat: true),
             VideoFormatCandidate(width: 8064, height: 6048, maxFrameRate: 30, isStreamingPixelFormat: true)],
            [VideoFormatCandidate(width: 1280, height: 720, maxFrameRate: 30, isStreamingPixelFormat: true)],
        ]
        for candidates in lists {
            guard let index = CameraSession.chooseStreamingFormatIndex(candidates) else { continue }
            let chosen = candidates[index]
            XCTAssertLessThanOrEqual(chosen.width * chosen.height, ceiling,
                                     "chosen format must be within the streaming area ceiling")
            XCTAssertTrue(chosen.isStreamingPixelFormat,
                          "chosen format must be a streaming pixel format")
            XCTAssertGreaterThanOrEqual(chosen.maxFrameRate, 30,
                                        "chosen format must sustain at least 30fps")
        }
    }
}
