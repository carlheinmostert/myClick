import XCTest
import Combine
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
@testable import MyClick

/// Regression tests for the Stream-speed wiring on `StreamViewModel`:
///   - COLD-OPEN: a seeded on-disk cache means `ensureDecryptedForDisplay` makes NO `fetch` (no network).
///   - RETRACT: crypto-shreds the cache copy AND drops the in-memory image.
///   - PREFETCH: `prefetchAround(index:)` targets exactly i+1...i+6, de-duped.
@MainActor
final class StreamViewModelCacheTests: XCTestCase {
    private var dir: URL!
    private let cacheKey = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-cache-\(UUID().uuidString)")
        // Deterministic Stream filters regardless of any persisted UserDefaults from a prior sim run: the
        // fixtures are inbound, no Clicks hidden.
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: cacheKey)
    }

    /// A 1x1 white JPEG — valid bytes so `downsampledImage`/`downsampledJPEG` decode.
    private func tinyJPEG() throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    /// A non-square JPEG of `w` x `h` — so the recorded display aspect (w/h) is verifiably non-1.
    private func solidJPEG(w: Int, h: Int) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cg = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private func entry(_ id: BlobID, click: ClickID, version: Int = 0) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: Date(),
                    expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: version)
    }

    // MARK: COLD-OPEN regression — a cache hit makes NO api.fetch

    func test_coldOpen_cacheHit_makesNoFetch() async throws {
        let click = UUID()
        let id = UUID()
        // Seed the on-disk cache with this blob's display bytes (as a prior session would have).
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 0)

        // A FRESH view-model over a counting fake + the seeded cache.
        let api = CountingFakeRelay(entries: [entry(id, click: click)])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: try makeCache())
        await vm.load()                       // lists entries (1 listAllStreams), reconcile keeps the live blob
        let fetchesBefore = api.fetchCount

        vm.ensureDecryptedForDisplay(id)      // cache HIT => no relay byte fetch
        try await waitFor { vm.decryptedImage(id) != nil }
        XCTAssertNotNil(vm.decryptedImage(id))
        XCTAssertEqual(api.fetchCount, fetchesBefore, "a cold-open cache hit must make NO fetchStreamBlobCiphertext")
    }

    // MARK: REGRESSION — reload must reconcile against BOTH sides, not just the shown one

    func test_reload_onEmptyShownSide_doesNotShredOffSideCache() async throws {
        // The cold-relaunch re-download bug: the cache holds an OUTBOUND blob (your own publish); the feed
        // sits on the empty INBOUND side. reload() must reconcile the cache against the COMPLETE live set
        // (inbound ∪ outbound) — reconciling against only the shown (empty inbound) side made the absent-shred
        // treat every cached outbound photo as retracted and wipe the whole cache on Stream-open.
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 0)
        XCTAssertNotNil(try cache.read(id))   // present before reload

        // The blob is OUTBOUND only; the feed side is INBOUND (empty for this account).
        let outbound = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        let api = CountingFakeRelay(entries: [outbound])
        AppSettings.storeStreamSide(.inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()   // reload() reconciles — must see BOTH sides and KEEP the outbound cache

        XCTAssertNotNil(try cache.read(id),
                        "reload on the empty inbound side must NOT shred the outbound cache (both-sides reconcile)")
    }

    // MARK: REGRESSION — an EMPTY (not-yet-loaded) live listing must NOT shred the cache

    func test_reload_emptyLiveListing_doesNotShredCache() async throws {
        // The CONFIRMED cold-relaunch wipe (on-device: reconcile liveCount=0 → absent=N): at a cold relaunch
        // the per-Click listing returns [] for a beat (before subscribed Clicks + group keys resolve), then the
        // real set arrives a moment later. The reload reconcile must treat that successful-but-EMPTY listing as
        // an INCOMPLETE view (pass nil — no absent-shred), NOT as "everything was retracted". Otherwise the
        // whole freshly-warmed cache is crypto-shredded and the feed re-downloads on every launch.
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 0)
        XCTAssertNotNil(try cache.read(id))   // a blob warmed "last session"

        // The relay lists EMPTY on both sides (the cold-start not-yet-loaded view).
        let api = CountingFakeRelay(entries: [])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()   // reload() reconciles against the EMPTY listing — must KEEP the cache, not absent-shred

        XCTAssertNotNil(try cache.read(id),
                        "an empty (not-yet-loaded) live listing must be treated as incomplete, NOT absent-shredded")
    }

    // MARK: FULL-FEED WARMING — reload caches EVERY listed entry, not just scrolled rows

    func test_warmFeed_cachesEveryListedEntry() async throws {
        let click = UUID()
        let ids = (0..<5).map { _ in UUID() }
        let cache = try makeCache()                                   // starts empty
        let api = CountingFakeRelay(entries: ids.map { entry($0, click: click) }, plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()                                              // lists the feed (no warm here)
        vm.warmEntireFeed()                                          // the view-driven full warm
        // The warm is bounded + async; wait for every entry to land on disk.
        try await waitFor { ids.allSatisfy { (try? cache.read($0)) != nil } }
        for id in ids {
            XCTAssertNotNil(try cache.read(id), "warmFeed must decrypt + cache every listed entry, not just viewed rows")
        }
    }

    // MARK: INCREMENTAL WARM (ADR-0021 Slice 1) — re-open warms only the NEW delta

    func test_warmFeed_skipsAlreadyCachedMatchingVersion_warmsNewAndVersionChanged() async throws {
        // Three listed entries: `cached` is already on disk at the matching version (a prior session warmed
        // it), `stale` is on disk but the listing now reports a BUMPED version (a re-blur supersede), and
        // `fresh` is not cached at all. warmEntireFeed must skip `cached` (NO fetch) but warm `stale` and
        // `fresh` (the delta).
        let click = UUID()
        let cached = UUID(), stale = UUID(), fresh = UUID()
        let cache = try makeCache()
        // Seed: `cached` at version 3 (matches the listing), `stale` at version 1 (listing will report 2).
        try cache.store(blobID: cached, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 3)
        try cache.store(blobID: stale, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 1)

        let listed = [entry(cached, click: click, version: 3),
                      entry(stale, click: click, version: 2),   // version bumped vs the cached copy (v1)
                      entry(fresh, click: click, version: 0)]
        let api = CountingFakeRelay(entries: listed, plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        let fetchesBefore = api.fetchCount

        vm.warmEntireFeed()
        // Only `stale` (version-changed) and `fresh` (absent) are warmed => exactly those two are fetched.
        try await waitFor { api.fetchedIDs.contains(stale) && api.fetchedIDs.contains(fresh) }
        try await Task.sleep(nanoseconds: 30_000_000)   // give a (wrongly-issued) `cached` fetch time to appear
        XCTAssertFalse(api.fetchedIDs.contains(cached),
                       "an entry already cached at the matching version must NOT be re-fetched on warm")
        XCTAssertEqual(api.fetchCount - fetchesBefore, 2,
                       "incremental warm fetches only the new + version-changed delta")
    }

    // MARK: a cache MISS does fetch + then populates the cache

    func test_cacheMiss_fetchesOnce_andPopulatesCache() async throws {
        let click = UUID()
        let id = UUID()
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: try tinyJPEG())
        let cache = try makeCache()
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.ensureDecryptedForDisplay(id)      // miss => one fetch
        try await waitFor { vm.decryptedImage(id) != nil }
        XCTAssertEqual(api.fetchCount, 1)
        // The cache is now populated (a later read is a hit, no further fetch).
        try await waitFor { (try? cache.read(id)) != nil }
        XCTAssertNotNil(try cache.read(id))
    }

    // MARK: RETRACT — crypto-shreds the cache + drops the in-memory image

    func test_retract_shredsCache_andDropsMemory() async throws {
        let click = UUID()
        let id = UUID()
        let outbound = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        let api = CountingFakeRelay(entries: [outbound], plaintext: try tinyJPEG())
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        vm.side = .outbound
        await vm.load()
        // Populate the in-memory image too.
        vm.ensureDecryptedForDisplay(id)
        try await waitFor { vm.decryptedImage(id) != nil }

        vm.retract(id)
        try await waitFor { vm.decryptedImage(id) == nil && (try? cache.read(id)) == nil }
        XCTAssertNil(vm.decryptedImage(id), "retract must drop the in-memory image")
        XCTAssertNil(try cache.read(id), "retract must crypto-shred the on-disk cache copy")
    }

    // MARK: PREFETCH — exactly i+1...i+6, de-duped

    func test_prefetchAround_targetsNextSixDeduped() async throws {
        let click = UUID()
        // 12 entries, all on the inbound side. Newest-first sort: build with descending timestamps so the
        // visible order is index 0..11 == e0..e11.
        var made: [StreamEntry] = []
        for i in 0..<12 {
            made.append(StreamEntry(id: UUID(), clickID: click, side: .inbound,
                                    uploadedAt: Date().addingTimeInterval(TimeInterval(-i)),
                                    expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0))
        }
        let api = CountingFakeRelay(entries: made, plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: try makeCache())
        await vm.load()
        let visible = vm.visible
        XCTAssertEqual(visible.count, 12)

        // Prefetch around index 2 => targets visible[3...8] (i+1...i+6), six entries.
        vm.prefetchAround(index: 2)
        try await waitFor { api.fetchedIDs.count >= 6 }
        let expected = Set(visible[3...8].map { $0.id })
        XCTAssertEqual(api.fetchedIDs, expected, "prefetch must target exactly i+1...i+6")

        // A second prefetch around the same index is DE-DUPED (no new fetches for already-cached/in-flight).
        let before = api.fetchCount
        vm.prefetchAround(index: 2)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(api.fetchCount, before, "a repeat prefetch must be de-duped")
    }

    func test_prefetchAround_clampsAtEnd() async throws {
        let click = UUID()
        var made: [StreamEntry] = []
        for i in 0..<4 {
            made.append(StreamEntry(id: UUID(), clickID: click, side: .inbound,
                                    uploadedAt: Date().addingTimeInterval(TimeInterval(-i)),
                                    expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0))
        }
        let api = CountingFakeRelay(entries: made, plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: try makeCache())
        await vm.load()
        // index 2 of 4: only visible[3] is ahead (i+1=3, i+6 clamps to 3).
        vm.prefetchAround(index: 2)
        try await waitFor { api.fetchedIDs.count >= 1 }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(api.fetchedIDs, Set([vm.visible[3].id]))
        // index at the last item: nothing ahead, no fetch.
        let before = api.fetchCount
        vm.prefetchAround(index: 3)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(api.fetchCount, before)
    }

    // MARK: TRUE-ASPECT crop-relax — first decrypt records + persists + publishes the per-photo aspect

    /// A cache-MISS decrypt computes the photo's aspect from the decrypted image, persists it to the encrypted
    /// sidecar, AND publishes it on `model.displayAspects` — so the masonry can read it. The fixture is a 30x60
    /// portrait => aspect w/h = 0.5.
    func test_firstDecrypt_recordsAndPersistsAndPublishesAspect() async throws {
        let click = UUID()
        let id = UUID()
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: try solidJPEG(w: 30, h: 60))
        let cache = try makeCache()
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.ensureDecryptedForDisplay(id)
        try await waitFor { vm.decryptedImage(id) != nil }
        // Published map carries the aspect (the layout reads this).
        try await waitFor { vm.displayAspect(id) != nil }
        XCTAssertEqual(vm.displayAspect(id) ?? 0, 0.5, accuracy: 0.02, "the published aspect is the photo's w/h (portrait)")
        // Persisted to the encrypted sidecar (durable across relaunch).
        try await waitFor { cache.displayAspect(id) != nil }
        XCTAssertEqual(cache.displayAspect(id) ?? 0, 0.5, accuracy: 0.02, "the aspect persisted to the sidecar")
    }

    /// A landscape fixture (60x30 => aspect 2.0) records a >1 aspect, proving the value reflects the real shape
    /// (not a fixed default). Also proves a cache-HIT path records the aspect onto a sidecar that lacked it.
    func test_cacheHit_backfillsAspectOntoOlderSidecar() async throws {
        let click = UUID()
        let id = UUID()
        let landscape = try solidJPEG(w: 60, h: 30)
        let cache = try makeCache()
        // Seed a sidecar WITHOUT an aspect (a prior-session cache that predates the field): store the bytes,
        // which writes a record whose displayAspect is nil.
        try cache.store(blobID: id, displayJPEG: landscape, expiresAt: Date().addingTimeInterval(3600), version: 0)
        XCTAssertNil(cache.displayAspect(id), "the seeded sidecar has no aspect yet")
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: landscape)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        let fetchesBefore = api.fetchCount
        vm.ensureDecryptedForDisplay(id)        // a cache HIT (no fetch)
        try await waitFor { cache.displayAspect(id) != nil }
        XCTAssertEqual(cache.displayAspect(id) ?? 0, 2.0, accuracy: 0.05, "the cache-hit path backfilled the aspect")
        XCTAssertEqual(api.fetchCount, fetchesBefore, "the aspect backfill rode a cache HIT — no fetch")
    }

    /// `reload()` seeds `displayAspects` from the on-disk sidecars (alongside favourites/viewTimes), so a cached
    /// photo's aspect is known BEFORE its first decrypt — the masonry paints true-aspect on the FIRST frame
    /// across a relaunch.
    func test_reload_seedsDisplayAspectsFromSidecars() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.setDisplayAspect(id, 0.75)     // a prior session recorded the aspect
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()                          // load() -> reload() -> refreshDisplayAspects()
        XCTAssertEqual(vm.displayAspect(id) ?? 0, 0.75, accuracy: 1e-9,
                       "reload seeds the aspect from disk so the first paint is true-aspect (no decrypt needed)")
    }

    // MARK: VIDEO RECEIVE — protected movie path, never JPEG/poster

    func test_videoPayload_materializesProtectedPlayableMovie_notPosterImage() async throws {
        let click = UUID()
        let id = UUID()
        let movie = try syntheticMovie()
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: movie)
        let cache = try makeCache()
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        vm.ensureDecryptedForDisplay(id)
        try await waitFor { vm.decryptedVideoURL(id) != nil }

        let url = try XCTUnwrap(vm.decryptedVideoURL(id))
        XCTAssertNil(vm.decryptedImage(id), "a video must never be coerced into the JPEG image path")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(cache.has(id, version: 0), "movies must not enter the persistent JPEG display cache")
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertTrue(playable)
        XCTAssertFalse(tracks.isEmpty)

        vm.discardAllDecryptedVideos()
        XCTAssertNil(vm.decryptedVideoURL(id))
        // X71: this decrypted video was written into the on-disk video cache (auto-created here
        // because a displayCache is present), so it is cache-owned. discard drops the in-memory URL
        // but deliberately LEAVES the file — the video cache owns its lifecycle (shred-on-retract +
        // size-cap sweep), and the bytes are FileProtection-protected at rest. So the cache-backed
        // temp persists after discard, by design; only the non-cached stream-receive-*.mov temps are
        // removed by discard.
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "cache-backed decrypted video persists after discard — the video cache owns its lifecycle (X71)")
    }

    func test_nonImageNonVideoPayload_failsLoudly_insteadOfPresentingPoster() async throws {
        let click = UUID()
        let id = UUID()
        let api = CountingFakeRelay(entries: [entry(id, click: click)], plaintext: Data([0x01, 0x02]))
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: try makeCache())
        await vm.load()

        vm.ensureDecryptedForDisplay(id)
        try await waitFor { vm.displayDecryptDidFail(id) }

        XCTAssertTrue(vm.displayDecryptDidFail(id))
        XCTAssertNil(vm.decryptedImage(id))
        XCTAssertNil(vm.decryptedVideoURL(id))
    }

    // MARK: helper — poll a condition

    private func waitFor(timeout: TimeInterval = 2.0, _ cond: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func syntheticMovie() throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 32, height: 24)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: Int(size.width),
                                                        AVVideoHeightKey: Int(size.height)])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: Int(size.width),
                                          kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "StreamVideoReceive", code: 1) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw NSError(domain: "StreamVideoReceive", code: 2) }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "StreamVideoReceive", code: 3)
        }
        adaptor.append(buffer, withPresentationTime: .zero)
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "StreamVideoReceive", code: 4) }
        return try Data(contentsOf: url)
    }
}

// MARK: - CountingFakeRelay — a minimal StreamRelayApiClient that counts byte fetches
//
// Conforms to `StreamBytesEncrypting` so `StreamViewModel.bytesEncrypted` is true (the cache/decrypt path
// is exercised) without being the concrete `SupabaseStreamRelayApiClient`. Returns `plaintext` from
// `fetchStreamBlobCiphertext` so a miss decrypts to a real image; counts each call so the cold-open + dedup
// assertions can verify NO/limited network.
@MainActor
final class CountingFakeRelay: StreamRelayApiClient, StreamBytesEncrypting {
    private let entries: [StreamEntry]
    /// AF5 regression support — extra entries that "arrive" AFTER the initial load, so a test can prove a fresh
    /// inbound photo surfaces on the next `reload()`. Additive: empty unless a test calls `simulateArrival`, so
    /// every existing test sees the exact same immutable feed as before.
    private var extraArrivals: [StreamEntry] = []
    private var allEntries: [StreamEntry] { entries + extraArrivals }
    /// Push a new entry into the feed as though it just landed from the relay; the next `listAllStreams` /
    /// `listStream` returns it. Used by the AF5 new-arrival test to exercise the literal reload path.
    func simulateArrival(_ e: StreamEntry) { extraArrivals.append(e) }
    /// AF95b regression support — fires on every `listAllStreams` with that call's 1-based index. `reload()`
    /// lists TWICE: once up front (`fetchDisplayEntries`, BEFORE `entries` is replaced) and again for the
    /// receiver-side reconcile (AFTER `entries` is replaced, BEFORE the sticky-set tail). A test installs this
    /// to run work at that exact mid-reload instant — the truthful stand-in for the ~1 Hz ViewTime sampler
    /// ticking while a multi-hundred-ms reload is still in flight. Unset for every other test ⇒ no behaviour
    /// change.
    var onListAllStreams: ((Int) -> Void)?
    private var listAllStreamsCalls = 0
    private let plaintext: Data?
    /// The photographer's provenance token the relay "decrypted" out of the sealed payload (ADR-0040 §2.4) —
    /// carried on the ref exactly as `SupabaseStreamRelayApiClient` carries the opened envelope's token. `nil`
    /// mirrors a pre-field / stub blob (no sealed stamp).
    private let provenanceToken: String?
    private(set) var fetchCount = 0
    private(set) var fetchedIDs: Set<BlobID> = []
    private var retracted: Set<BlobID> = []

    init(entries: [StreamEntry], plaintext: Data? = nil, provenanceToken: String? = nil) {
        self.entries = entries
        self.plaintext = plaintext
        self.provenanceToken = provenanceToken
    }

    func listAllStreams(side: StreamSide) async throws -> [StreamEntry] {
        listAllStreamsCalls += 1
        onListAllStreams?(listAllStreamsCalls)
        return allEntries.filter { $0.side == side && !retracted.contains($0.id) }
    }
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        let e = allEntries.filter { $0.clickID == clickID && $0.side == side && !retracted.contains($0.id) }
        return StreamPage(entries: e, waitingCount: e.count, nextCursor: nil, entitlementGated: false)
    }
    func subscribedClicks() async throws -> [StreamClick] {
        Array(Set(allEntries.map { $0.clickID })).map { StreamClick(id: $0, name: "Click") }
    }
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        fetchCount += 1
        fetchedIDs.insert(blobID)
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: "fake://\(blobID)",
                                       decryptedJPEG: plaintext, provenanceToken: provenanceToken)
    }
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { retracted.insert(blobID) }

    // Unused-by-these-tests protocol surface (fail loud if a test ever reaches them).
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob { throw StreamRelayError.malformedResponse }
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { throw StreamRelayError.malformedResponse }
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob { throw StreamRelayError.malformedResponse }
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef { throw StreamRelayError.malformedResponse }
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws { throw StreamRelayError.malformedResponse }
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws { throw StreamRelayError.malformedResponse }
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws { throw StreamRelayError.malformedResponse }
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus { throw StreamRelayError.malformedResponse }
    func lightTableCaptures() async throws -> [StreamCapture] { [] }
}
