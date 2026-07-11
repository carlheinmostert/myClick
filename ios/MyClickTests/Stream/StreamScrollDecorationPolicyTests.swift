import XCTest
@testable import MyClick

/// X31 — Stream scroll decoration policy (Matrix rain freeze + deferred spine/block work during feed scroll).
final class StreamScrollDecorationPolicyTests: XCTestCase {

    func test_matrixBackdropAnimates_onlyWhenSceneActiveAndNotScrolling() {
        XCTAssertTrue(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: true,
                                                                          feedIsScrolling: false))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: true,
                                                                           feedIsScrolling: true))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: false,
                                                                           feedIsScrolling: false))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: false,
                                                                           feedIsScrolling: true))
    }

    func test_visibleBlockPublishDeferredWhileScrolling() {
        XCTAssertFalse(StreamScrollDecorationPolicy.publishesVisibleBlocksWhileScrolling(),
                       "layoutAttributes union must not run every scroll tick")
    }

    func test_gridSpineRevealUsesOffsetNotFraction() {
        XCTAssertTrue(StreamScrollDecorationPolicy.gridSpineRevealUsesScrollOffset(),
                      "spine reveal must follow scrollRevealDecision, not gridScrollFraction onChange")
    }
}
