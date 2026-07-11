import XCTest
@testable import MyClick

/// Pure helpers behind the horizontal Matrix rain (`MatrixFlowView.swift`).
final class MatrixFlowTests: XCTestCase {

    override func tearDown() {
        MatrixFlowRasterCache.removeAllCachedImages()
        super.tearDown()
    }

    func test_seedFromClickIDIsDeterministic() {
        let id = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!
        XCTAssertEqual(MatrixFlowView.clickSeed(for: id), MatrixFlowView.clickSeed(for: id))
    }

    func test_differentClickIDsYieldDifferentSeeds() {
        let a = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let b = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        XCTAssertNotEqual(MatrixFlowView.clickSeed(for: a), MatrixFlowView.clickSeed(for: b))
    }

    func test_animatedMotionRequiresClockAndTracksItsTime() {
        let motion = MatrixFlowMotion.animated

        XCTAssertTrue(motion.requiresAnimationClock)
        XCTAssertEqual(motion.resolvedTime(animationTime: 123), 123)
    }

    func test_frozenMotionIgnoresAnimationTime() {
        let motion = MatrixFlowMotion.frozen(at: 42)

        XCTAssertFalse(motion.requiresAnimationClock)
        XCTAssertEqual(motion.resolvedTime(animationTime: 123), 42)
    }

    func test_rasterCacheReturnsImageAndReusesBucketedSize() {
        let size = CGSize(width: 320, height: 64)
        let first = MatrixFlowRasterCache.image(seed: 99, size: size, maxOpacity: 0.36, time: 0)
        let second = MatrixFlowRasterCache.image(seed: 99, size: size, maxOpacity: 0.36, time: 0)

        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertEqual(first?.size, second?.size)
        XCTAssertEqual(MatrixFlowRasterCache.bucketedSize(CGSize(width: 321, height: 65)),
                       CGSize(width: 328, height: 72))
    }

    func test_rasterCacheDifferentSeedsProduceImages() {
        let size = CGSize(width: 200, height: 48)
        let a = MatrixFlowRasterCache.image(seed: 1, size: size, maxOpacity: 0.36, time: 0)
        let b = MatrixFlowRasterCache.image(seed: 2, size: size, maxOpacity: 0.36, time: 0)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
    }
}
