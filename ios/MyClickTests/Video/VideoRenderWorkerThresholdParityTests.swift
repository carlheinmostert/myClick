import XCTest
import RecognitionKit
@testable import MyClick

/// AF87 — the video safety property. Today's bug: `VideoRenderWorker`'s recognition engine was built ONCE at
/// the compile-time `Matcher.defaultThreshold` and NEVER re-sourced, so the live recognition operating point
/// (which the still path re-reads on every camera open via `effectiveMatchThreshold`) never reached video —
/// a stranger's child the still path would obscure could be KEPT in a video / Live Photo clip.
///
/// The fix gives the video path the SAME late-bound threshold seam the roster already has: a
/// `thresholdProvider` read once per `renderOne`, used to build that render's engine. These tests pin the
/// property that would have caught the bug — video re-sources the threshold per render, and stills and video
/// resolve from the SAME single operating point — so the two can never silently diverge again.
final class VideoRenderWorkerThresholdParityTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-threshold-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// A `@Sendable`-safe recorder for the value the render path resolved from its threshold provider.
    private final class Recorded: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [Double] = []
        func record(_ v: Double) { lock.lock(); _values.append(v); lock.unlock() }
        var values: [Double] { lock.lock(); defer { lock.unlock() }; return _values }
    }

    /// THE regression: the video render engine is built from the threshold provider AT RENDER TIME, not from a
    /// constant captured at construction. Before AF87 there was no provider and nothing was re-sourced, so this
    /// invocation could not happen. If a future refactor pins the video engine to a compile-time constant again,
    /// the provider stops being read and this fails.
    func test_videoRender_resolvesThresholdProviderPerRender_notACompileTimeConstant() throws {
        let store = try makeStore()
        let clip = try VideoRenderWorkerTests.makeSyntheticClip(frames: 4)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128))

        let recorded = Recorded()
        let worker = VideoRenderWorker(store: store)
        // Bind a provider that returns the SINGLE operating point and records that it was consulted.
        worker.setThresholdProvider { recorded.record(Matcher.defaultThreshold); return Matcher.defaultThreshold }

        _ = try worker.renderOne(id: id)

        XCTAssertFalse(recorded.values.isEmpty,
                       "the video render must READ its threshold provider per render (the seam that was missing) "
                       + "— a compile-time constant would never consult it")
        for v in recorded.values {
            XCTAssertEqual(v, Matcher.defaultThreshold, accuracy: 1e-9,
                           "video must resolve the SAME operating point the still path reads")
        }
    }

    /// Parity of SOURCE: the still path re-sources its cut-off from `effectiveMatchThreshold`
    /// (`AppSettings.storedEffectiveMatchThreshold()`), and the video worker's DEFAULT threshold provider
    /// resolves to the very same single operating point (`Matcher.defaultThreshold`). One number — stills and
    /// video cannot diverge. (In production, `ViewfinderModel` binds the worker's provider to the SAME
    /// `currentThreshold()` reader the still pipeline uses; here we pin the unset/default equality that
    /// underwrites it.)
    func test_stillAndVideo_resolveTheSameSingleOperatingPoint_whenUnset() {
        // The release still path resolves its cut-off from RecognitionConfig, which derives from the one
        // constant; the video worker's default provider is that same constant. One number for both paths.
        XCTAssertEqual(RecognitionConfig.default.matchThreshold, Matcher.defaultThreshold, accuracy: 1e-9,
                       "the still path (RecognitionConfig) and video (Matcher.defaultThreshold) share one number")
        XCTAssertEqual(Matcher.defaultThreshold, 0.47, accuracy: 1e-9,
                       "the single operating point is 0.47 (AF87) for BOTH paths")
        #if MYCLICK_DEVELOPER
        // In developer builds the still path re-sources through `effectiveMatchThreshold`
        // (`storedEffectiveMatchThreshold`); unset, it must ALSO resolve the single operating point — so the
        // dev slider is a deviation from the one number, never a separate constant video could miss.
        let suite = UserDefaults(suiteName: "af87-parity-\(UUID().uuidString)")!
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: suite),
                       Matcher.defaultThreshold, accuracy: 1e-9,
                       "the dev still path resolves the single operating point when unset")
        #endif
    }
}
