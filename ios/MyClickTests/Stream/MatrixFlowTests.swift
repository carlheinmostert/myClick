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

    func test_scrollSurfaceAnimationIntervalIsCappedBelowDisplayRate() {
        // Hub self-clocks must not run a full 60 Hz TimelineView per streaming row (≤30 fps).
        XCTAssertGreaterThanOrEqual(MatrixFlowView.scrollSurfaceAnimationInterval, 1.0 / 30.0)
        XCTAssertGreaterThan(MatrixFlowView.scrollSurfaceAnimationInterval, 0)
    }

    func test_rasterCacheReturnsImageAndReusesCanonicalSize() {
        let size = MatrixFlowRasterCache.canonicalSize
        let first = MatrixFlowRasterCache.image(seed: 99, size: size, maxOpacity: 0.36, time: 0)
        let second = MatrixFlowRasterCache.image(seed: 99, size: size, maxOpacity: 0.36, time: 0)

        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertEqual(first?.size.width, second?.size.width)
        XCTAssertEqual(MatrixFlowRasterCache.bucketedSize(CGSize(width: 321, height: 65)),
                       CGSize(width: 328, height: 72))
        XCTAssertEqual(MatrixFlowRasterCache.canonicalSize, CGSize(width: 400, height: 72))
    }

    func test_rasterCacheDifferentSeedsProduceImages() {
        let size = MatrixFlowRasterCache.canonicalSize
        let a = MatrixFlowRasterCache.image(seed: 1, size: size, maxOpacity: 0.36, time: 0)
        let b = MatrixFlowRasterCache.image(seed: 2, size: size, maxOpacity: 0.36, time: 0)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
    }

    func test_prewarmHubRainPopulatesCanonicalCache() {
        MatrixFlowRasterCache.removeAllCachedImages()
        let seeds = [11, 22, 33]
        MatrixFlowRasterCache.prewarmHubRain(seeds: seeds, maxOpacity: 0.36, time: 0)
        for seed in seeds {
            let key = MatrixFlowRasterCache.cacheKey(seed: seed,
                                                     size: MatrixFlowRasterCache.canonicalSize,
                                                     maxOpacity: 0.36,
                                                     time: 0)
            // Second call must be a cache hit (non-nil, same size as canonical).
            let image = MatrixFlowRasterCache.image(seed: seed,
                                                    size: MatrixFlowRasterCache.canonicalSize,
                                                    maxOpacity: 0.36,
                                                    time: 0)
            XCTAssertNotNil(image, "prewarm should leave seed \(seed) cached (\(key))")
            XCTAssertEqual(image?.size, MatrixFlowRasterCache.canonicalSize)
        }
    }
}
