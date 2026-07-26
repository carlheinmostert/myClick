import SwiftUI
import Combine
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import os

// MARK: - StreamViewModel — all receive-side Stream logic (no business logic in the view)
//
// Owns: the merged inbound/outbound feed, the per-Click display filter pills, the pinch zoom-out
// ladder (feed → 5-min → 30-min → day), per-photo seen-state (via the local-only `ReadStateStore`),
// the coverage-heatmap projection, anchor-preserving new arrivals, and Download / Retract through the
// relay seam. Talks to the relay ONLY through `StreamRelayApiClient`; reads/writes seen+downloaded
// ONLY through `ReadStateStoring` (never the relay — that would be a read-receipt).

/// LEGACY discrete zoom levels (pre-Item-6). The Stream zoom is now a CONTINUOUS scale snapped onto the
/// `BucketLadder` (see `StreamZoomLadder.swift`); this enum survives ONLY as the persisted-default bridge —
/// `AppSettings` stores/reads a coarse level so a relaunch resumes near the saved granularity, and the
/// `bucketSeconds` here map a legacy level onto the nearest continuous rung. New rendering reads the model's
/// `bucketSeconds` (continuous), never this enum's four cases.
enum StreamZoom: Int, CaseIterable, Sendable {
    case feed = 0, fiveMin = 1, thirtyMin = 2, day = 3
    var label: String {
        switch self {
        case .feed: return "Feed"
        case .fiveMin: return "5-min"
        case .thirtyMin: return "30-min"
        case .day: return "Day"
        }
    }
    /// Seconds per time bucket (0 = the feed level, no bucketing).
    var bucketSeconds: TimeInterval {
        switch self {
        case .feed: return 0
        case .fiveMin: return 5 * 60
        case .thirtyMin: return 30 * 60
        case .day: return 24 * 3600
        }
    }

    /// The continuous-ladder RUNG nearest this legacy level — the bridge that seeds the continuous scale from
    /// the persisted coarse default and back. Feed→rung 0; 5-min→the 5m rung; 30-min→the 30m rung; Day→the 1d
    /// rung. Resolved against `BucketLadder.rungs` so editing the ladder keeps the bridge correct.
    var ladderRung: Int {
        let target = bucketSeconds
        guard target > 0 else { return 0 }
        // Nearest rung by absolute span difference.
        return BucketLadder.rungs.enumerated().min(by: {
            abs($0.element - target) < abs($1.element - target)
        })?.offset ?? 0
    }

    /// The legacy level whose `ladderRung` is nearest a continuous rung — the inverse bridge for persistence.
    static func nearestLevel(forRung rung: Int) -> StreamZoom {
        let secs = BucketLadder.seconds(forRung: rung)
        guard secs > 0 else { return .feed }
        return allCases.min(by: { abs($0.bucketSeconds - secs) < abs($1.bucketSeconds - secs) }) ?? .feed
    }
}

/// The scroll target the re-hosted Timeline Spine drives (Stream grid rebuild — spine re-host). The grid
/// Coordinator conforms; the model holds it weakly and forwards the spine's drag / tap-to-jump fraction so the
/// SwiftUI spine overlay can scroll the UIKit collection view it sits over. Pure on-device UI plumbing.
@MainActor
protocol StreamGridScrolling: AnyObject {
    /// Scroll the grid so `frac` (0 = newest/top, 1 = oldest/bottom) maps onto the collection view's offset.
    func scrollGrid(toFraction frac: CGFloat)

    /// C13 — the photos ACTUALLY on screen this instant, as ViewTime blocks (Item 7b shares: a feed row is a
    /// one-member block; a wrapped bucket is an N-member block). The model pulls this on EVERY ~1 Hz sampler tick
    /// (and on Stream re-appear) so ViewTime accrues to what is genuinely on screen NOW — not the frozen snapshot
    /// `setVisibleBlocks` last filed on a scroll-settle / structural apply / zoom change. A pure read of laid-out
    /// cell frames; no mutation, no publish. Empty when the collection view has no usable viewport yet.
    func currentOnScreenBlocks() -> [ViewTimeBlockShare]

    /// AF42/AF43 — the ViewTime ACCRUAL shares: one entry per ON-SCREEN cell, each carrying its OWN visible-area
    /// fraction of the viewport (ADR-0022 §2.6 — "each on-screen photo earns its screen-area share × elapsed").
    /// This is DISTINCT from `currentOnScreenBlocks()` (which groups the feed / a bucket into ONE block for the
    /// spine's mark-HEIGHT weighting): a block's share split EVENLY across its members mis-credits accrual — at the
    /// Feed level the single `.feed` block spread `1/N` of the second across EVERY photo (on-screen AND off-screen),
    /// so dwelling on one photo earned no more than an off-screen one (nothing reddened, AF42) yet every photo
    /// slowly crept past the keep threshold and auto-loved into an all-red column spine (AF43). Per on-screen CELL,
    /// by true visible area, an off-screen photo earns 0 (stays black) and the photo filling the screen earns ~1.0.
    /// Empty when the collection view has no usable viewport yet.
    func currentOnScreenPhotoShares() -> [ViewTimeAreaShare]
}

private enum StreamDisplayMediaResult {
    case image(display: UIImage, jpeg: Data, stamp: ProvenanceStamp?, expiresAt: Date?, version: Int)
    /// `hasAudio` comes from the MATERIALIZED ASSET, never from the wire manifest — see `videoHasAudio`.
    case video(url: URL, version: Int, hasAudio: Bool)
    /// §11.2.3 Live aggregate: the obscured key STILL (the grid poster) + the obscured paired MOVIE URL
    /// (surfaced through `decryptedVideoURLs` for press-and-hold playback, exactly as `.video` does) — plus
    /// `livePhotoBlobIDs.insert` on apply, so `cellCaptureMode == .live` lights the dormant glyph + hold-ring.
    case live(still: UIImage, movieURL: URL, version: Int, hasAudio: Bool)
}

@MainActor
final class StreamViewModel: ObservableObject {

    private let api: StreamRelayApiClient
    let readState: ReadStateStore
    /// Writes a developed copy to Apple Photos on Download (the receive-side verb). Injectable for tests;
    /// the real path goes through `PHPhotoLibrary` add-only authorization + `performChanges`.
    private let photoSaver: PhotoSaving
    /// Writes a received §11.2.3 Live Photo to Apple Photos on Download — the obscured still + paired movie as
    /// one genuine Live asset (`.photo` + `.pairedVideo`), reconstituted via `LivePhotoPairing`. Injectable for
    /// tests; the real path is the same `PhotoLibrarySaver` conformer as `photoSaver`.
    private let livePhotoSaver: LivePhotoSaving

    /// Writes a developed VIDEO to Apple Photos on Download (X61) — the video analogue of `photoSaver`. A
    /// received video cannot go through `UIImage(data:)`, so `download` classifies the opened bytes and, for a
    /// movie, hands the materialized render to this `VideoSaving` spine (which bakes the provenance stamp into
    /// the QuickTime metadata). `PhotoLibrarySaver` conforms to BOTH `PhotoSaving` and `VideoSaving`, so the
    /// default wires one saver for both; tests inject a fake. Precedent: the pocket store's `saveOneToPhotos`.
    private let videoSaver: VideoSaving

    /// The encrypted on-disk DISPLAY cache (Part a) — persists downsampled display copies across cold
    /// relaunch so a cache hit needs NO network and NO group-key recovery (PROTOCOL.md §8.x). `nil` on the
    /// mock path (the mock has no real bytes to cache) — the cache is meaningful only on the live encrypted
    /// path. See `StreamDisplayCacheStore`.
    private let displayCache: StreamDisplayCacheStore?

    /// The durable on-device USER-STATE store (PROTOCOL.md §8.22) — the home of LOVE, HIDE, and DWELL, keyed by
    /// the PUBLICATION id (not by the local display copy). Distinct from `displayCache` on purpose: dropping the
    /// display cache (a wipe, a sweep, a re-warm) must NOT take the viewer's marks with it, and — critically —
    /// a video / Live Photo gets a user-state record even though it is NEVER display-cached, so it can be loved
    /// and hidden. `nil` ONLY when the durable store could not open: the love/hide controls then render INERT
    /// (they refuse a tap they cannot honour) rather than a tappable control that silently loses the mark, and
    /// auto-love from dwell stops (the sampler is not built). See `StreamUserStateStore`.
    private let userState: StreamUserStateStore?

    /// Whether the durable user-state store is available. When false, the heart / eye controls render visibly
    /// dead and DO NOT accept taps (PROTOCOL.md §8.22 / no-silent-fallbacks: the absence IS the signal). The UI
    /// (`StreamPhotoStateCorner`) reads this to render an inert affordance.
    var userStateAvailable: Bool { userState != nil }

    /// The publication's own `root_expires_at` for `id` (the §8.22 reconcile backstop stored on a minted
    /// user-state record). `.distantFuture` when the id is not in the current feed (a defensive mint).
    private func rootExpiry(for id: BlobID) -> Date {
        entries.first(where: { $0.id == id })?.expiresAt ?? .distantFuture
    }

    /// The protected on-disk VIDEO cache (X71) — the video parallel of `displayCache`. A decrypted received
    /// movie is persisted here (version-keyed, `NSFileProtectionComplete` + backup-excluded) so RE-ENTERING the
    /// Stream plays it straight from disk instead of re-running the full 8-24 MB AES-GCM decrypt. Created on the
    /// SAME live-encrypted path as the display cache (nil on the mock / preview path). See `StreamVideoCacheStore`.
    private let videoCache: StreamVideoCacheStore?

    /// The bounded display-decrypt gate (Part b). Every display decrypt routes through this so a fast scroll
    /// or a prefetch window fans out at most `DecryptLimiter.maxConcurrent` concurrent decrypts. The existing
    /// `displayDecrypting` set stays the per-blob de-dupe; this caps the TOTAL in flight.
    private let decryptLimiter = DecryptLimiter()

    /// True when the bound client supports the dev-only synthetic-arrival affordance (the Mock). The
    /// live `SupabaseStreamRelayApiClient` does not conform, so the `+` "new arrival" button is hidden
    /// against the live relay — arrivals there come from real publishes by other members.
    var supportsArrivalSimulation: Bool { api is StreamArrivalSimulating }

    /// True when the photo BYTES are encrypted-and-undecryptable on this path — i.e. the live relay,
    /// whose control plane is wired but whose device-side decrypt (the crypto pipeline) is NOT built.
    /// The feed then renders the honest "Encrypted — decryption pending" placeholder instead of a scene.
    /// A client may also opt in via `StreamBytesEncrypting` (the test fake does this so the cache/decrypt
    /// path is exercisable without the concrete `SupabaseStreamRelayApiClient`).
    var bytesEncrypted: Bool { api is SupabaseStreamRelayApiClient || api is StreamBytesEncrypting }

    @Published private(set) var clicks: [StreamClick] = []
    /// The raw entries for the current side, newest-first (the relay's delivered set).
    @Published private(set) var entries: [StreamEntry] = []

    @Published var side: StreamSide = .both {
        didSet {
            guard oldValue != side else { return }
            AppSettings.storeStreamSide(side)   // Task C — persist the direction across full relaunch
            // AF95b — a DIRECTION change swaps the whole feed for a different side's photos. Those are not
            // arrivals, they are a different working set, so the next reload must RE-BASELINE the arrival ledger
            // rather than admit every one of them (which would resurface already-seen photos of the other side
            // under the Unseen filter). A deliberate act re-baselines — the same doctrine as filter re-entry.
            unseenArrivalBaselineIsStale = true
            Task { await reload() }
        }
    }
    /// The CONTINUOUS zoom scale (Item 6) — the pinch-driven magnitude, `1.0` = the Feed floor, growing as you
    /// zoom OUT. The visible bucket granularity is auto-selected from it via `BucketLadder`. The discrete
    /// `StreamZoom` enum is gone from rendering; everything reads `bucketSeconds` / `visibleRung` off THIS.
    /// Seeded from the persisted coarse default on init (so a relaunch resumes near the saved granularity).
    @Published private(set) var zoomScale: CGFloat = StreamZoomScale.minScale
    /// True while the outer SwiftUI grid pinch is actively driving `zoomScale`. The collection grid uses this to
    /// avoid doing snapshot/spine/background churn on every gesture tick; the pinch path itself owns live layout.
    @Published private(set) var gridPinchActive = false
    /// Clicks whose pills are OFF (a pure display filter — never changes what is received).
    @Published var hiddenClicks: Set<ClickID> = []
    @Published var selectedID: BlobID?

    /// SELECT MODE (item 5 — the toolbar toggle). OFF (default): a single tap on a photo PEEKS it (item 4); ON:
    /// a single tap MULTI-SELECTS (toggles the photo's membership in `selection`) for batch actions. A pure
    /// client display/interaction state — never persisted, never a server flow. Turning it OFF clears the
    /// in-progress multi-selection so a re-entry starts clean.
    @Published var selectMode: Bool = false {
        didSet {
            guard oldValue != selectMode else { return }
            if !selectMode { selection.removeAll() }
            // COHERENCE (polish b): select mode and an open peek must never overlap (a tap means "select", not
            // "the peeked photo"). Entering select mode drops any open peek; the view observes `peekedID` and
            // animates the overlay out. Nilling directly (not via `endPeek()`) keeps this a pure state mutation.
            if selectMode { peekedID = nil }
        }
    }

    /// The MULTI-SELECTION set (item 5) — the photos picked for a batch action while `selectMode` is on. The
    /// single-selection `selectedID` (the card's one-photo Download / Retract target, the focus/peek anchor)
    /// stays the pre-existing path; this is the orthogonal batch set a thumb's selected affordance reads.
    @Published var selection: Set<BlobID> = []

    /// PEEK (item 4) — the photo currently popped to feed-size over a hazy grid, or nil when not peeking. While
    /// non-nil ViewTime accrues EXCLUSIVELY to this id (see `currentAreaShares`), and a tap-out clears it back to
    /// the same zoomed-out grid (the zoom scale is untouched, so it is preserved). A pure on-device display
    /// state — never persisted, never a server flow.
    @Published var peekedID: BlobID?

    @Published var status: String?

    /// In-memory cache of DECRYPTED photos (PROTOCOL.md §11.3): blob id → the opened UIImage, populated when
    /// the real client downloads + decrypts a blob's ciphertext on Download. The view renders `Image(uiImage:)`
    /// for any blob present here instead of the "Encrypted" placeholder. Memory-only DISPLAY cache; the
    /// Download act ALSO develops the copy to Apple Photos (the gated leak-boundary write — see `download`).
    /// Cleared with the view model.
    @Published private(set) var decryptedImages: [BlobID: UIImage] = [:]

    func decryptedImage(_ id: BlobID) -> UIImage? { decryptedImages[id] }

    /// In-memory map of blob id -> the media's OWN provenance stamp, parsed from the DECRYPTED plaintext at
    /// display-decrypt time (`ProvenanceReader`, off the FULL plaintext — the downsampled display JPEG strips
    /// metadata). Drives the 1-up viewer's provenance info pill ("Taken by …" + the identity-free context).
    /// Empty for any blob whose bytes carry no stamp — the pill is then gracefully ABSENT (never a guess, never
    /// a lie), the same honest posture the provenance report takes. Memory-only, like `decryptedImages`; never
    /// persisted, never a server flow. Cleared with the view model.
    @Published private(set) var provenanceStamps: [BlobID: ProvenanceStamp] = [:]

    /// The media's own provenance stamp for a blob when one was read from its bytes — else nil (no stamp).
    func provenanceStamp(_ id: BlobID) -> ProvenanceStamp? { provenanceStamps[id] }

    /// Decrypted video posts as protected temporary movies only (never JPEG cache / poster).
    @Published private(set) var decryptedVideoURLs: [BlobID: URL] = [:]
    private var decryptedVideoVersions: [BlobID: Int] = [:]

    func decryptedVideoURL(_ id: BlobID) -> URL? { decryptedVideoURLs[id] }

    /// Whether a decrypted received clip carries an AUDIO TRACK (AN4 Part 2) — the third state of the Stream's
    /// sound control. Absent = not known yet; the control renders `PlaybackSoundState.unknown` until it lands.
    ///
    /// THIS READS THE ASSET, NOT THE WIRE BIT, and that is deliberate on two counts. First, the publish side
    /// resolves `StreamVideoWire.MeasuredCaps.hasAudio` with `try?`, so an asset-load failure at publish time
    /// stamps `hasAudio: false` onto a clip that does have sound — a manifest bit is a hint, not a guarantee
    /// (`decodeVideoComponent` says so too). Second, and decisively, the X71 on-disk video cache returns a
    /// cached URL for a RE-OPENED clip WITHOUT ever calling the CBOR decode, so a wire-bit reader would have no
    /// value at all on the most common path. Both the fresh-decrypt and the cache-hit paths probe the
    /// materialized movie instead, which is the one source that is always present and always true.
    ///
    /// Memory-only, on-device only. Dropped with the URL in `discardVideo` so a re-blur at a new version
    /// re-probes rather than trusting a stale answer.
    @Published private(set) var videoHasAudio: [BlobID: Bool] = [:]

    /// The audio-capability answer for a decrypted clip, or nil while it is still unknown.
    func videoHasAudioTrack(_ id: BlobID) -> Bool? { videoHasAudio[id] }

    /// FIX 5 — a real POSTER FRAME extracted from a decrypted PLAIN video (which has no stored still), so a
    /// non-playing video cell shows a frame instead of a black plate. Cached per blob id; `@Published` so the cell
    /// swaps the neutral plate for the frame the instant it lands. Cleared with the video URL (`discardVideo`) so a
    /// re-blur at a new version regenerates. Memory-only, on-device only — never a server field, never persisted.
    @Published private(set) var videoPosterFrames: [BlobID: UIImage] = [:]
    /// Blobs whose poster-frame extraction is in flight — the per-blob de-dupe so the cell body re-render doesn't
    /// kick a second generation.
    private var videoPosterGenerating: Set<BlobID> = []

    /// The cached poster frame for a decrypted plain video, or nil (still generating / failed / not a video).
    func videoPosterFrame(_ id: BlobID) -> UIImage? { videoPosterFrames[id] }

    /// Extract + cache an early poster frame from a decrypted plain video (FIX 5). Idempotent + de-duped; a no-op
    /// once cached or if the blob has no decrypted movie URL (or already carries a still — a Live's key photo is
    /// its poster, so it never needs one). Fail-closed: on any extraction failure the cache stays empty and the
    /// cell keeps its neutral plate — never a broken or partial thumbnail.
    func ensureVideoPosterFrame(_ id: BlobID) {
        guard videoPosterFrames[id] == nil,
              !videoPosterGenerating.contains(id),
              decryptedImages[id] == nil,           // a still already IS the poster — no frame needed
              let url = decryptedVideoURLs[id] else { return }
        videoPosterGenerating.insert(id)
        // `StreamViewModel` is `@MainActor`, so this `Task` resumes on main after the `await`; the extraction
        // itself runs OFF main (`extractPosterFrame` is a `nonisolated` async static), so the @Published writes
        // below land on the main actor without a nested `MainActor.run`.
        Task { [weak self] in
            let image = await Self.extractPosterFrame(url: url)
            guard let self else { return }
            self.videoPosterGenerating.remove(id)
            // Only store on success — a failure leaves the neutral plate in place (fail-closed).
            if let image { self.videoPosterFrames[id] = image }
        }
    }

    /// Pure, off-main early-frame extraction via `AVAssetImageGenerator` (downsampled — it is only a poster).
    /// A hair into the clip (0.1s) to skip a possible black leading frame; tolerant snapping so a keyframe a bit
    /// off the requested time is fine. Returns nil on any failure (unplayable, no video track, generation threw).
    nonisolated private static func extractPosterFrame(url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)   // poster only — cap the decode
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        do {
            let cg = try await generator.image(at: time).image
            return UIImage(cgImage: cg)
        } catch {
            return nil
        }
    }

    /// Blobs the feed knows to be LIVE PHOTOS — the media-kind seam the grid cell's info-bar glyph + centre
    /// hold-ring read. Kept parallel to `decryptedVideoURLs` so the cell's media type resolves off ONE model
    /// surface. Populated when a §11.2.3 Live aggregate (mediaKind == 2) is opened on the display decrypt: the
    /// key still lands in `decryptedImages`, the paired movie in `decryptedVideoURLs`, and the blob id here — so
    /// `cellCaptureMode` reads `.live` (Live wins over plain video) and the glyph + `StreamLiveHoldRing` light.
    @Published private(set) var livePhotoBlobIDs: Set<BlobID> = []

    /// Whether the feed knows this blob to be a Live Photo (drives the `.live` glyph + the hold-ring).
    func isLivePhotoBlob(_ id: BlobID) -> Bool { livePhotoBlobIDs.contains(id) }

    /// The media type a grid cell should render for a blob — resolved off the model's in-memory decrypt supply
    /// through the SAME pure mapping the Light Table media chip uses (`CaptureMode.forLightTableMedia`, where
    /// Live wins over plain video). Video is known once a protected movie URL is present; Live once the blob is
    /// in `livePhotoBlobIDs`; otherwise it reads as a photo (including before decrypt). The cell observes the
    /// model, so the glyph settles reactively as the decrypt lands.
    func cellCaptureMode(_ id: BlobID) -> CaptureMode {
        CaptureMode.forLightTableMedia(isVideo: decryptedVideoURLs[id] != nil,
                                       isLivePhoto: isLivePhotoBlob(id))
    }

    /// Blobs LEARNED to be MOTION media (video / Live) from a decrypt or a protected-video-cache hit — the STICKY
    /// pre-decrypt signal `isMotionMediaBlob` reads (FIX 6a). It only ever grows and survives the in-memory movie
    /// URL being discarded on Stream exit / memory reclaim, so a clip stays recognised as motion for autoplay
    /// candidacy even after its `decryptedVideoURLs` entry is dropped. Not `@Published` (a pure hint); the
    /// `motionRecognitionEpoch` below is what drives the reactive autoplay re-resolve.
    private var knownMotionBlobIDs: Set<BlobID> = []

    /// Monotone counter bumped the first time each blob is recognised as motion (a video/Live decrypt landed or a
    /// video-cache hit). The grid Coordinator latches this at every autoplay resolve; a move means a clip that was
    /// an undecrypted `.photo`-reading cell just became known-motion, so the ≤2-slot candidate walk must re-run
    /// (otherwise an on-screen clip that decrypts while the feed sits still never becomes an autoplay candidate —
    /// the device stall). Pure on-device UI state; never a server field.
    private(set) var motionRecognitionEpoch: Int = 0

    /// Record that `id` is motion media (idempotent). Bumps `motionRecognitionEpoch` on the FIRST recognition so a
    /// resting feed re-resolves its autoplay slots the instant a visible clip's kind becomes known.
    private func noteMotionBlob(_ id: BlobID) {
        guard !knownMotionBlobIDs.contains(id) else { return }
        knownMotionBlobIDs.insert(id)
        motionRecognitionEpoch &+= 1
    }

    /// Whether this blob is MOTION media (video / Live) by any signal known WITHOUT a fresh decrypt (FIX 6a):
    /// already decrypted this session (`decryptedVideoURLs` / `livePhotoBlobIDs`), or LEARNED motion from an
    /// earlier decrypt / video-cache hit (`knownMotionBlobIDs`). This is what autoplay candidacy + the grid cell's
    /// motion-surface routing test, so an UNDECRYPTED clip is still an autoplay candidate — the reconcile then
    /// kicks its `ensureDecryptedForDisplay` and attaches the player when the URL lands. Fail-closed: an unknown
    /// blob reads as a still (a still simply never autoplays), never a black video cell. Note the relay carries no
    /// media-kind on the `StreamEntry`, so this is the honest on-device pre-decrypt signal.
    func isMotionMediaBlob(_ id: BlobID) -> Bool {
        decryptedVideoURLs[id] != nil || livePhotoBlobIDs.contains(id) || knownMotionBlobIDs.contains(id)
    }

    /// Blobs whose DISPLAY-decrypt is in flight. `@Published` so a row can show a spinner while it fetches +
    /// unlocks (the feed reads `displayDecrypting.contains(id)`); also guards against a re-appearing row kicking
    /// a duplicate fetch.
    @Published private(set) var displayDecrypting: Set<BlobID> = []

    /// R2 — blobs whose DISPLAY-decrypt FAILED (fetch/decrypt threw, no plaintext came back, or the on-screen
    /// downsample failed). `@Published` so the cell can render a distinct "Couldn't decrypt — tap to retry"
    /// state instead of a permanent "pending" placeholder indistinguishable from "no photo" (the "no silent
    /// fallbacks" violation this fixes). A benign limiter cancellation NEVER lands here — it stays a normal
    /// pending row so a re-appear re-attempts. Cleared per-blob on a retry tap (`retryDisplayDecrypt`).
    @Published private(set) var displayDecryptFailed: Set<BlobID> = []

    /// Whether a blob's display-decrypt has failed (drives the cell's FAILED state).
    func displayDecryptDidFail(_ id: BlobID) -> Bool { displayDecryptFailed.contains(id) }

    /// Blobs refused because they were sealed under a RETIRED world (`StreamRelayError.retiredWorld` — a
    /// pre-reset dump whose group key still collides, §2.1 / §11.2.1). This is NOT a decrypt failure and is
    /// NOT retryable — re-attempting will always re-refuse — so it is kept SEPARATE from
    /// `displayDecryptFailed`: the cell shows a gentle, permanent "from before a reset — no longer viewable"
    /// tile with no retry affordance, rather than the "Couldn't decrypt — tap to retry" state that would lie
    /// about both the cause (not a key problem) and the remedy (retry can't help).
    @Published private(set) var displayRetiredWorld: Set<BlobID> = []

    /// Whether a blob was refused as retired-world content (drives the cell's gentle "no longer viewable" state).
    func displayIsRetiredWorld(_ id: BlobID) -> Bool { displayRetiredWorld.contains(id) }

    /// K37b (device retest fix) — latch that the FIRST photo has decrypted-and-rendered, so the cold-start
    /// initial-loading overlay hands off to the real grid the instant a tile has actual pixels (not merely when
    /// entries loaded). Idempotent; a no-op once set.
    private func markFirstPhotoRenderedIfNeeded() {
        guard !hasRenderedFirstPhoto else { return }
        hasRenderedFirstPhoto = true
        logLoadingState("first-photo")
    }

    /// R2 — the retry affordance on a FAILED cell: clear the failure mark and re-attempt the display decrypt
    /// at user-initiated priority. Idempotent; a no-op if the blob already decrypted since.
    func retryDisplayDecrypt(_ id: BlobID) {
        displayDecryptFailed.remove(id)
        ensureDecryptedForDisplay(id, priority: .userInitiated)
    }

    /// Set by Stream poke deep link; cleared after a prioritized decrypt is kicked off post-reload.
    private var priorityDisplayBlobID: BlobID?

    /// Flavor B gates — true while the Stream surface is mounted and the app is foreground-active.
    private(set) var isStreamOnScreen = false
    private(set) var isAppActive = false

    /// Decrypt a blob's bytes FOR DISPLAY ONLY — cache the UIImage so the feed renders the real photo instead
    /// of the "Encrypted" placeholder. NO save to Apple Photos and NO downloaded mark (that is the gated
    /// leak-boundary `download(_:)` act). Lazy: the view calls this as a row appears (and `prefetchAround`
    /// for the look-ahead), so only near-screen blobs are fetched. Fail-soft: on any error the encrypted
    /// placeholder simply stays (a tap-Download still surfaces the loud error). Only meaningful on the live
    /// encrypted path; a no-op for the mock.
    ///
    /// CACHE-FIRST (Part a): if the on-disk display cache holds this blob (and it is not expired /
    /// version-stale vs the freshly-listed live version), decode the cached ~1024px JPEG and render it — NO
    /// network, NO group-key recovery. On a miss, the existing fetch+decrypt runs, then the downsampled JPEG
    /// is cached (soft — display is non-load-bearing, must-fix 2) keyed with the relay's per-blob version
    /// (must-fix 4).
    ///
    /// BOUNDED (Part b): the whole fetch/decrypt routes through `decryptLimiter` so at most
    /// `DecryptLimiter.maxConcurrent` run at once; `displayDecrypting` stays the per-blob de-dupe. `priority`
    /// is `.userInitiated` for a visible row and `.utility` for a prefetched look-ahead.
    func ensureDecryptedForDisplay(_ id: BlobID, priority: TaskPriority = .userInitiated) {
        // FIX 7 — a KNOWN Live whose paired movie was discarded (`discardVideo` on Stream exit / cleanup drops
        // `decryptedVideoURLs` but KEEPS the still + `livePhotoBlobIDs`) must RE-OPEN to re-materialize the movie.
        // Otherwise the still-present guard below refuses, and the Live is stuck as a flat still with NO play
        // control in 1-up (`StreamProtectedMediaContent`'s `livePrefersMotion` path needs the paired movie). So a
        // Live missing its movie counts as NOT-yet-decrypted — and the caches below are skipped for it (the stills
        // cache holds only the poster; the video cache never holds a Live's movie), so the full aggregate re-open
        // runs and re-sets BOTH the movie URL and `livePhotoBlobIDs`.
        let liveMovieMissing = livePhotoBlobIDs.contains(id) && decryptedVideoURLs[id] == nil
        guard bytesEncrypted,
              (decryptedImages[id] == nil || liveMovieMissing),
              decryptedVideoURLs[id] == nil,
              !displayDecrypting.contains(id) else { return }
        displayDecrypting.insert(id)
        // A fresh attempt clears any prior failure mark so the cell reads "decrypting" again (a retry, or a
        // re-appear after a transient failure), not stuck on the FAILED state. The retired-world mark clears
        // too so the tile doesn't flash a stale "no longer viewable" over an in-flight re-attempt; a genuine
        // retired-world blob simply re-refuses and re-marks below.
        displayDecryptFailed.remove(id)
        displayRetiredWorld.remove(id)
        let cache = displayCache
        // Resolve the blob's entry ONCE — its Click id decouples the receive decrypt from which side was last
        // listed (R2, part 3), and its uploaded day + Click feed the diagnostic when a decrypt fails.
        let entry = entries.first(where: { $0.id == id })
        let liveVersion = entry?.version
        let knownClickID = entry?.clickID
        let uploadedDay = entry?.uploadedAt
        // X71 — the on-disk video cache is version-keyed. `blobVersion` matches the `.video` result's
        // `entry?.version ?? 0`, and `videoDest` is the cache WRITE target — a plain Sendable `URL?` captured
        // here so the off-main decrypt closure never reaches for `@MainActor` model state to build it.
        let blobVersion = liveVersion ?? 0
        let videoDest = videoCache?.targetURL(for: id, version: blobVersion)
        Task(priority: priority) { @MainActor in
            defer { displayDecrypting.remove(id) }
            // (1) CACHE-FIRST: a hit short-circuits the relay + crypto entirely. SKIPPED for a Live re-open (FIX 7):
            // the stills cache holds only the poster, so a hit would re-set the still and return WITHOUT the paired
            // movie — leaving the Live stuck exactly as before.
            if !liveMovieMissing, let cache, let jpeg = try? cache.read(id, now: Date(), liveVersion: liveVersion) {
                if let img = await Self.downsampledImage(jpeg: jpeg, maxPixel: Self.displayMaxPixel) {
                    decryptedImages[id] = img
                    markFirstPhotoRenderedIfNeeded()   // K37b — first real pixels ⇒ drop the cold-start overlay
                    // FIRST-decrypt aspect record: persist this photo's real shape to the encrypted sidecar so the
                    // 1-up PEEK geometry (`StreamView.imageSize(for:)`) sizes it true-aspect on first paint. The
                    // grid layout itself reads NO aspect — it lays hard 1:1 squares at every column count — so the
                    // peek is the reader this record serves. A cache hit means the record already exists, so this
                    // is the cheap re-seal that backfills the aspect onto an older sidecar written before the
                    // field existed. ON-DEVICE ONLY.
                    recordDisplayAspect(id, from: img)
                    return
                }
            }
            // (1b) VIDEO CACHE-FIRST (X71): a movie decrypted in a PRIOR Stream entry — play it straight from the
            // protected on-disk cache, skipping the whole relay fetch + 8-24 MB AES-GCM re-decrypt + re-validate.
            // Version-keyed, so a re-blur-in-place (bumped relay version) misses this and re-decrypts at the new
            // version. This is the perf / thermal win: re-opening the same video is now a `fileExists` stat, not a
            // full decrypt.
            // SKIPPED for a Live re-open (FIX 7): a Live's paired movie is never written to this video cache, and a
            // cache hit here would set `decryptedVideoURLs` WITHOUT `livePhotoBlobIDs` (reading as a plain video),
            // so a Live must fall through to the full aggregate re-open below.
            if !liveMovieMissing, let videoCache, let cachedURL = videoCache.cachedURL(for: id, version: blobVersion) {
                decryptedVideoURLs[id] = cachedURL
                decryptedVideoVersions[id] = blobVersion
                noteMotionBlob(id)   // FIX 6a — a cached movie means this blob is motion (sticky pre-decrypt hint)
                probeCachedVideoAudio(id, url: cachedURL)   // AN4 Part 2 — the cache path skips the decode entirely
                markFirstPhotoRenderedIfNeeded()
                return
            }
            // (2) MISS: fetch + decrypt, bounded by the limiter. Acquisition is cancellable (a row scrolled
            // away mid-wait throws and frees the gate); the body is the existing fetch + display downsample.
            //
            // R2 — NO SILENT DROP. The lower layer throws LOUD on an undecryptable blob (`.cannotDecrypt`); we
            // no longer swallow that with a `try?`. On any real failure we MARK the blob failed (so the cell
            // shows a "Couldn't decrypt — tap to retry" affordance, not a permanent blank) AND record the
            // concrete details to the diagnostic channel. A benign limiter cancellation is distinguished and
            // left as a normal pending row (logged at debug only).
            let result: StreamDisplayMediaResult?
            do {
                result = try await decryptLimiter.withPermit { [weak self] () -> StreamDisplayMediaResult? in
                    guard let self else { return nil }
                    let ref = try await self.api.fetchStreamBlobCiphertext(blobID: id, knownClickID: knownClickID)
                    // §11.2.3 Live aggregate: BOTH halves arrive in `ref.live` (never the single JPEG slot). The
                    // key still is the grid poster; the paired movie is materialized as a protected temp MOV and
                    // surfaced through `decryptedVideoURLs` on apply (press-and-hold playback), with the blob
                    // marked in `livePhotoBlobIDs` so the cell reads `.live`. Both-or-nothing — never a flat still.
                    if let live = ref.live {
                        let liveEntry = await self.entries.first(where: { $0.id == id })
                        let movie = try await Self.materializeValidatedMovie(live.movie, blobID: id)
                        guard let still = await Self.downsampledImage(jpeg: live.stillJPEG, maxPixel: Self.displayMaxPixel) else {
                            throw StreamDisplayDecryptError.downsampleFailed
                        }
                        return .live(still: still, movieURL: movie.url, version: liveEntry?.version ?? 0,
                                     hasAudio: movie.hasAudio)
                    }
                    guard let plaintext = ref.decryptedJPEG else {
                        throw StreamDisplayDecryptError.noPlaintext
                    }
                    let entry = await self.entries.first(where: { $0.id == id })
                    // Classify OPENED bytes: §11.2.1 video-component CBOR → MOV; else JPEG still; else legacy raw MOV.
                    // No poster fallback.
                    if let componentMovie = try? StreamVideoWire.decodeVideoComponentMovie(plaintext) {
                        // X71 — write the validated movie straight into the protected on-disk cache (`videoDest`)
                        // when caching; nil keeps the legacy shorter-lived stream-receive-*.mov temp.
                        //
                        // AN4 Part 2 — the audio answer comes from the materialized ASSET here, not from the
                        // component's `hasAudio` field, even though we have just decoded it. The publish side
                        // writes that field under `try?`, so it can say `false` about a clip that has sound.
                        let movie = try await Self.materializeValidatedMovie(componentMovie, blobID: id,
                                                                            destination: videoDest)
                        return .video(url: movie.url, version: entry?.version ?? 0, hasAudio: movie.hasAudio)
                    }
                    if let img = await Self.downsampledImage(jpeg: plaintext, maxPixel: Self.displayMaxPixel) {
                        let downJPEG = await Self.downsampledJPEG(jpeg: plaintext, maxPixel: Self.displayMaxPixel)
                            ?? plaintext
                        // Read the media's OWN provenance stamp off the FULL plaintext (the downsampled display
                        // JPEG re-encode strips EXIF/XMP). Pure, cheap (metadata parse, no pixel decode), and
                        // safe off-main. nil when the bytes carry no stamp — the 1-up pill is then absent.
                        let stamp = ProvenanceReader.read(from: plaintext)
                        return .image(display: img, jpeg: downJPEG, stamp: stamp,
                                      expiresAt: entry?.expiresAt, version: entry?.version ?? 0)
                    }
                    let movie = try StreamVideoWire.extractMoviePlaintext(plaintext)
                    let materialized = try await Self.materializeValidatedMovie(movie, blobID: id,
                                                                                destination: videoDest)
                    return .video(url: materialized.url, version: entry?.version ?? 0,
                                  hasAudio: materialized.hasAudio)
                }
            } catch is CancellationError {
                StreamDecryptDiagnostic.record(blobID: id, clickID: knownClickID, stage: .cancelled,
                                               clickIDKnown: knownClickID != nil, day: uploadedDay, error: nil)
                return
            } catch {
                let stage: StreamDecryptDiagnostic.Stage
                switch error {
                case StreamDisplayDecryptError.noPlaintext:       stage = .noPlaintext
                case StreamDisplayDecryptError.downsampleFailed:  stage = .downsampleFailed
                case StreamDisplayDecryptError.unplayableVideo:   stage = .unplayableVideo
                default:                                          stage = .fetchOrDecryptThrew
                }
                StreamDecryptDiagnostic.record(blobID: id, clickID: knownClickID, stage: stage,
                                               clickIDKnown: knownClickID != nil, day: uploadedDay, error: error)
                // A blob refused as RETIRED-world content (sealed before a world reset) is NOT a decrypt
                // failure and cannot be retried — mark it in its own set so the cell shows the gentle,
                // permanent "no longer viewable" tile instead of the "Couldn't decrypt — tap to retry" state.
                if case StreamRelayError.retiredWorld = error {
                    displayRetiredWorld.insert(id)
                } else {
                    displayDecryptFailed.insert(id)
                }
                return
            }
            guard let result else {
                StreamDecryptDiagnostic.record(blobID: id, clickID: knownClickID, stage: .fetchOrDecryptThrew,
                                               clickIDKnown: knownClickID != nil, day: uploadedDay, error: nil)
                return
            }
            switch result {
            case let .image(display, jpeg, stamp, expiresAt, version):
                decryptedImages[id] = display
                // Retain the media's own stamp (when present) so the 1-up viewer's info pill can read it back
                // locally. Absent bytes leave the map untouched — the pill stays gracefully hidden.
                if let stamp { provenanceStamps[id] = stamp }
                markFirstPhotoRenderedIfNeeded()
                try? cache?.store(blobID: id, displayJPEG: jpeg, expiresAt: expiresAt, version: version)
                recordDisplayAspect(id, from: display)
            case let .video(url, version, hasAudio):
                decryptedVideoURLs[id] = url
                decryptedVideoVersions[id] = version
                videoHasAudio[id] = hasAudio   // AN4 Part 2 — the sound control's third state
                noteMotionBlob(id)   // FIX 6a — recognised as motion; re-resolve autoplay for a resting feed

                // X71 — the movie just materialized straight into the protected cache (`url == videoDest`): drop
                // any superseded-version sibling and keep the cache under its size cap. Prune keys on `blobVersion`
                // (the version `videoDest`'s filename was built from), NOT the result's `version`, so it can never
                // delete the file we just wrote. A fallback temp (no cache) leaves both no-ops.
                if let videoDest, url == videoDest {
                    videoCache?.pruneOtherVersions(id, keeping: blobVersion)
                    videoCache?.enforceSizeCap()
                }
                markFirstPhotoRenderedIfNeeded()
            case let .live(still, movieURL, version, hasAudio):
                // Live cell: the still is the grid poster (`StreamProtectedMediaContent` shows it first), the
                // movie rides `decryptedVideoURLs` for press-and-hold playback, and `livePhotoBlobIDs` flips
                // `cellCaptureMode` to `.live` so the dormant glyph + `StreamLiveHoldRing` light up. Not
                // display-cached (parallel to `.video`) — re-decrypted on relaunch so the Live-ness never
                // degrades to a flat still.
                decryptedImages[id] = still
                decryptedVideoURLs[id] = movieURL
                decryptedVideoVersions[id] = version
                videoHasAudio[id] = hasAudio   // AN4 Part 2 — a Live's paired clip can carry sound too
                livePhotoBlobIDs.insert(id)
                noteMotionBlob(id)   // FIX 6a — recognised as motion (Live); re-resolve autoplay for a resting feed
                markFirstPhotoRenderedIfNeeded()
            }
        }
    }

    /// Materialize already-obscured received video as a protected MOV for AVPlayer (§8.10.1). A non-nil
    /// `destination` (X71) writes the validated movie STRAIGHT into the protected on-disk video cache (persists
    /// across Stream exits); nil keeps a shorter-lived `stream-receive-*.mov` temp in the system temp dir. Either
    /// way the bytes land through `FileProtection.writeProtected` (`NSFileProtectionComplete` + backup exclusion),
    /// and a movie that fails the playability check is removed rather than left behind — so a bad blob never
    /// pollutes the cache.
    ///
    /// AN4 Part 2 — the AUDIO-TRACK probe rides the validation that was already here. It costs one more
    /// `loadTracks` on an asset this function has already opened, and it is what feeds `videoHasAudio` (see
    /// there for why the UI reads the asset rather than the wire manifest).
    nonisolated private static func materializeValidatedMovie(_ plaintext: Data, blobID: BlobID,
                                                              destination: URL? = nil)
    async throws -> (url: URL, hasAudio: Bool) {
        try await Task.detached(priority: .userInitiated) {
            let url = destination ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("stream-receive-\(blobID.uuidString)-\(UUID().uuidString).mov")
            do {
                try FileProtection.writeProtected(plaintext, to: url)
                let asset = AVURLAsset(url: url)
                let playable = try await asset.load(.isPlayable)
                let videoTrack = try await asset.loadTracks(withMediaType: .video).first
                guard playable, videoTrack != nil else { throw StreamDisplayDecryptError.unplayableVideo }
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                return (url, !audioTracks.isEmpty)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }.value
    }

    /// One-shot audio probe for a clip served straight from the X71 on-disk video cache, which never reaches
    /// `materializeValidatedMovie` at all (that is the whole point of the cache: no re-decrypt, no re-validate).
    /// Without this, a RE-OPENED clip — the common case — would show the sound control's unknown state forever.
    ///
    /// Fail-CLOSED and quiet about it: a probe that throws leaves `videoHasAudio` absent, so the control stays
    /// dimmed and non-interactive rather than offering an unmute we cannot honour. The clip itself still plays;
    /// the cache hit already proved it readable when it was written.
    private func probeCachedVideoAudio(_ id: BlobID, url: URL) {
        guard videoHasAudio[id] == nil else { return }
        Task { @MainActor in
            let asset = AVURLAsset(url: url)
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return }
            guard decryptedVideoURLs[id] == url else { return }   // superseded by a re-decrypt: drop the answer
            videoHasAudio[id] = !tracks.isEmpty
        }
    }

    private func discardVideo(_ id: BlobID) {
        guard let url = decryptedVideoURLs.removeValue(forKey: id) else { return }
        decryptedVideoVersions.removeValue(forKey: id)
        // FIX 5 — drop the cached poster frame with the URL so a re-decrypt at a new version regenerates it (a
        // stale poster is never served for a superseded/re-blurred clip).
        videoPosterFrames.removeValue(forKey: id)
        videoPosterGenerating.remove(id)
        // AN4 Part 2 — same reasoning for the audio answer: a re-blur at a new version must re-probe rather
        // than serve a stale verdict about a clip it no longer describes.
        videoHasAudio.removeValue(forKey: id)
        // X71 — a cache-backed URL PERSISTS across Stream exits (that is the whole point of the on-disk video
        // cache): only the transient stream-receive-*.mov temps are removed here. The cache owns its own
        // lifecycle — shred on retract + the size-cap sweep — so leaving its files in place is correct.
        if videoCache?.contains(url: url) == true { return }
        do { try FileManager.default.removeItem(at: url) }
        catch {
            Self.cacheLog.error("stream video temp removal failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Drop every protected receive temp (Stream exit / model teardown).
    func discardAllDecryptedVideos() {
        for id in Array(decryptedVideoURLs.keys) {
            discardVideo(id)
        }
    }

    /// Decrypt ahead of the scroll (Part b — prefetch). Snapshots `visible` ONCE (it is a computed
    /// re-filter/re-sort — taking it once avoids index drift), bounds-checks, and for the look-ahead slice
    /// `i+1 ... i+window` calls `ensureDecryptedForDisplay` at `.utility` priority (cache-fronted, de-duped,
    /// limiter-bounded). A window of 6 keeps the next page or so warm without over-fetching.
    func prefetchAround(index: Int, window: Int = 6) {
        let snap = visible
        guard index >= 0, !snap.isEmpty else { return }
        let lower = index + 1
        guard lower < snap.count else { return }
        let upper = min(index + window, snap.count - 1)
        guard lower <= upper else { return }
        for j in lower...upper {
            ensureDecryptedForDisplay(snap[j].id, priority: .utility)
        }
    }

    /// Option B — Stream poke tap: decrypt this blob at user-initiated priority before the rest of the feed.
    /// Safe to call before `reload()`; `reload()` re-invokes if the blob is still pending.
    func prioritizeDisplayBlob(_ id: BlobID) {
        priorityDisplayBlobID = id
        ensureDecryptedForDisplay(id, priority: .userInitiated)
    }

    /// The longest-side pixel cap for the DISPLAY decrypt cache (Task B). The feed never shows more than a
    /// full-width row, so this is generous; it keeps decode time + memory down vs the full-res original,
    /// which only the gated `download(_:)` path needs.
    private static let displayMaxPixel: CGFloat = 1024

    /// The shared decode-time downsample (#530): the ONE place the ImageIO pixel-math lives — build a
    /// `CGImage` thumbnail from JPEG bytes capped at `maxPixel` on its longest side via
    /// `createThumbnailFromImageAlways`, so the full-res image is never fully decoded into memory.
    /// Synchronous and `nonisolated` — both callers already run it inside their own `Task.detached` (each
    /// with its own priority), so the extraction keeps that threading while ending the duplicated
    /// `CGImageSource` setup + thumbnail-options that `downsampledImage` and `downsampledJPEG` used to carry
    /// independently (and would have drifted). Returns `nil` on any ImageIO failure; each caller applies its
    /// own fallback.
    nonisolated private static func downsampledCGImage(jpeg: Data, maxPixel: CGFloat) -> CGImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, srcOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    /// Decode-time downsample (Task B): build a thumbnail UIImage from JPEG bytes capped at `maxPixel` on its
    /// longest side. Runs in a detached task off the main actor (decode is the CPU cost). Returns the
    /// original-data decode as a fallback if thumbnailing fails (never a blank when bytes are valid).
    nonisolated private static func downsampledImage(jpeg: Data, maxPixel: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let cg = downsampledCGImage(jpeg: jpeg, maxPixel: maxPixel) else {
                return UIImage(data: jpeg)
            }
            return UIImage(cgImage: cg)
        }.value
    }

    /// Decode-time downsample to JPEG BYTES (should-fix): produce a downsampled JPEG capped at `maxPixel`
    /// directly from the source JPEG bytes — JPEG-to-JPEG once via ImageIO, NOT a re-encode of an already-
    /// decoded `UIImage`. This is what the on-disk display cache stores, so the cache round-trip is the same
    /// bytes the feed shows (the byte-identical-round-trip test is meaningful). Off the main actor. Returns
    /// nil if thumbnailing fails (the caller then caches the full plaintext as a fallback). NOTE the cache is
    /// keyed by content, so a tiny test image already under the cap round-trips to the same pixels.
    nonisolated static func downsampledJPEG(jpeg: Data, maxPixel: CGFloat) async -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            guard let cg = downsampledCGImage(jpeg: jpeg, maxPixel: maxPixel) else {
                return nil
            }
            return try? ImageCodec.encodeJPEG(cg, quality: 0.9)
        }.value
    }
    /// `true` when the inbound side is entitlement-gated (a lapsed member) — show a count-only state.
    @Published private(set) var entitlementGated: Bool = false
    @Published private(set) var waitingCount: Int = 0

    /// AS5 — the FIRST feed load threw (offline / list error), so the empty grid is NOT "nothing shared with
    /// you" but "we couldn't load". Kept separate from `genuinelyEmpty` so the Stream shows an honest offline
    /// message (with pull-to-refresh) rather than the narrative empty copy. Set in `reload()` when the initial
    /// fetch throws while `!loadedOnce`, and cleared the moment any fetch succeeds. A later transient re-mount
    /// failure (`loadedOnce` already true) does NOT set it — that path keeps the silent swallow it always had.
    @Published private(set) var initialLoadFailed = false

    // MARK: ViewTime (ADR-0022 — on-device-only attention heatmap source)

    /// The per-photo ViewTime (seconds) the Timeline Spine projects as the black-to-blue attention heatmap.
    /// Read from the on-device display-cache sidecars (`StreamDisplayCacheStore.viewTimes`) plus the live,
    /// not-yet-flushed in-memory accumulator, so the strip lights up the moment you start looking — before
    /// the periodic flush lands. ON-DEVICE ONLY: it never leaves the device, never syncs, never enters a
    /// developed photo's EXIF/XMP (ADR-0022 §3). `@Published` so the Spine re-derives when it refreshes.
    @Published private(set) var viewTimes: [BlobID: Double] = [:]

    /// The ids that actually accrued ViewTime on the latest eligible sampler tick. Display-only: the Stream uses
    /// this to show a subtle beating heart while auto-love is being earned, instead of exposing a timer/countdown.
    @Published private(set) var viewTimeAccumulatingIDs: Set<BlobID> = []

    /// The ViewTime engine (Slice B) — a gated, ~1 Hz, area-weighted sampler. Built lazily on the live
    /// encrypted path (where the display cache exists to flush into); `nil` on the mock path. The Stream view
    /// drives its three gates (on-screen / active / unlocked) and feeds it the on-screen photos' area shares.
    private var viewTimeSampler: ViewTimeSampler?

    /// The on-screen photos' visible-area shares for the CURRENT layout (set by the Stream view on scroll /
    /// layout). The sampler reads this each tick to split the eligible second by area. Plain stored state
    /// (not `@Published` — only the sampler reads it, every tick).
    private var currentAreaShares: [ViewTimeAreaShare] = []

    /// The area shares the sampler ACTUALLY accrues against this tick. Accrual is AREA-WEIGHTED across ALL
    /// on-screen photos at EVERY zoom level (ADR-0022 §2.6 spec): the feed floor accrues each row by its
    /// measured one-column area, and the zoomed-out grid accrues every on-screen photo by its per-bucket
    /// area share (one of seven tiled earns ~1/7) — the per-bucket per-photo shares `setVisibleBlocks`
    /// computes into `currentAreaShares` at any rung, feed or zoomed. Peek and Focus funnel 100% to the
    /// active photo. Only SELECT mode (a deliberate multi-pick, not looking) and an OFF-SCREEN Stream
    /// (`currentAreaShares` cleared) accrue nothing.
    private var effectiveAreaShares: [ViewTimeAreaShare] {
        if let id = peekedID { return [ViewTimeAreaShare(blobID: id, share: 1.0)] }
        if let id = streamFocusedID { return [ViewTimeAreaShare(blobID: id, share: 1.0)] }
        guard !selectMode else { return [] }
        return currentAreaShares
    }

    // MARK: Favourite / Heart (Heart Slice A — on-device-only display mark)

    /// The per-photo explicit FAVOURITE tri-state, keyed by id, for the photos that carry an EXPLICIT choice
    /// (`true`/`false`). Absent ⇒ no explicit choice (auto). Read from the on-device display-cache sidecars;
    /// `@Published` so the heart + the heart filter re-derive when a heart is toggled. ON-DEVICE ONLY — never
    /// leaves the device, never syncs, no receipts (same posture as `viewTimes`).
    @Published private(set) var favourites: [BlobID: Bool] = [:]

    /// The HEART display FILTER (Heart Slice A): when on, `visible` shows ONLY effectively-hearted photos. A
    /// pure display filter — it never changes what is received. Persisted in `AppSettings` like the other
    /// display filters. ON-DEVICE ONLY.
    @Published var heartFilterOn = false {
        didSet { AppSettings.storeStreamHeartFilter(heartFilterOn) }
    }

    /// UNSEEN FILTER (notification accumulation #51): when true, the feed shows only inbound photos that are
    /// still unseen. Seen = ViewTime > 0 OR hidden OR loved — no separate mark-seen tap.
    ///
    /// AF5 — STICKY MEMBERSHIP: entering the filter CAPTURES the currently-unseen id-set; while the filter is on,
    /// `displayFiltered` unions that set in so a photo you SEE or DOWNLOAD while working the inbox does NOT vanish
    /// under your finger — it drops out only on the next filter re-entry or an explicit pull-to-refresh. Turning
    /// the filter off releases the capture.
    @Published var unseenFilterOn = false {
        didSet {
            AppSettings.storeStreamUnseenFilter(unseenFilterOn)
            // Re-evaluate the sticky set only on ENTRY (this is a filter re-entry). Release it on exit so the
            // next entry recomputes from scratch.
            if unseenFilterOn {
                captureUnseenStickySet()
            } else {
                unseenStickySet = nil
                unseenBaselineFeedIDs = nil   // AF95b — the arrival baseline shares the sticky set's lifecycle
            }
        }
    }

    /// AF5 — the STICKY unseen membership: the ids that were unseen when the Unseen filter was ENTERED or last
    /// pull-to-refreshed. While the filter is on, `displayFiltered` shows a photo if it is CURRENTLY unseen OR in
    /// this set — so newly-arrived unseen photos still surface (they are currently unseen) while photos you have
    /// just worked through (now seen/downloaded) stay put until the next re-evaluation. `nil` = not captured yet
    /// ⇒ FAIL-CLOSED: the display behaves exactly as before (pure `isUnseen`). Re-evaluated ONLY on filter
    /// re-entry (the `unseenFilterOn` didSet) or an explicit pull-to-refresh (`refresh()`) — never on an
    /// automatic reload/live-poke, so an arrival never re-shuffles the inbox out from under the user. ON-DEVICE
    /// ONLY — derived from `viewTimes` / `favourites` / hide state, never a server seam.
    @Published private(set) var unseenStickySet: Set<BlobID>?

    /// Snapshot the currently-unseen ids as the AF5 sticky membership. Called on filter entry and on an explicit
    /// pull-to-refresh only — deliberately NOT from `reload()` / `handleLivePoke`, so working the inbox is never
    /// re-shuffled by a background arrival. Captures over the FULL loaded feed (scope filters still apply on top
    /// in `displayFiltered`, so a sticky id whose Click is later hidden still drops correctly).
    func captureUnseenStickySet() {
        // Never snapshot an UNLOADED feed. The `unseenFilterOn` didSet fires while `init` seeds the persisted
        // value — before `load()` populates `entries` — so without this guard a relaunch into a persisted-on
        // filter would pin an empty set and lose the fail-closed (nil) contract. Skipping the empty case keeps
        // the sticky set nil (⇒ pure `isUnseen`) until there is a real feed to capture at a genuine entry.
        guard !entries.isEmpty else { return }
        unseenStickySet = Set(entries.filter { isUnseen($0.id) }.map { $0.id })
        // AF95b — the ARRIVAL baseline is taken at the SAME two moments as the sticky snapshot: every id in the
        // feed right now is, by definition, not an arrival. Anything that shows up in `entries` after this is.
        unseenBaselineFeedIDs = Set(entries.map { $0.id })
    }

    /// AF95b — every BlobID the feed has held since the sticky baseline was taken (filter entry / pull-to-refresh),
    /// plus every arrival admitted since. `admitUnseenArrivals` diffs the freshly-listed feed against this to find
    /// what is genuinely NEW, so an id that merely came and went (a transient failed listing wipes `entries` to
    /// `[]`) can never be misread as an arrival and re-admit a photo the user already worked through. Nil exactly
    /// when `unseenStickySet` is nil — the same fail-closed contract, the same lifecycle. ON-DEVICE ONLY.
    private var unseenBaselineFeedIDs: Set<BlobID>?

    /// AF95b — set when a deliberate DIRECTION change means the next reload's feed is a different working set, not
    /// a batch of arrivals. Consumed (and cleared) by the next `reload()`, which re-baselines instead of admitting.
    private var unseenArrivalBaselineIsStale = false

    /// AF95b — admit ARRIVALS to the sticky unseen set at the instant they ENTER `entries`, unconditionally on
    /// their seen-state.
    ///
    /// THE BUG THIS FIXES (Carl, build 1919 — switch to Unseen, publish, return to the Stream: the photo "flashed
    /// up and disappeared"): `growUnseenStickySet` runs at the TAIL of `reload()`, many awaits after `entries` was
    /// replaced — an entitlement probe, two reconcile listings and a cache reconcile later. The grid paints the
    /// arrival the moment `entries` lands (the "flash"), and the ~1 Hz ViewTime sampler — running on its own timer,
    /// not ours — accrues to that freshly-painted cell and flips it SEEN inside that window. Grow then unions only
    /// *currently-unseen* ids, so it skips the very photo it exists to protect; the photo satisfies neither arm of
    /// `displayFiltered`'s union and vanishes. Growing at the tail can never close that race, because the tail is
    /// on the far side of it. Admitting at ENTRY can: at that instant the id is, by construction, brand new.
    ///
    /// SEEN-STATE IS DELIBERATELY NOT CONSULTED. "Arrived after you started working this inbox" is the whole
    /// membership test. A photo you actually worked through is NOT re-admitted — it was already in the feed, so it
    /// is in `unseenBaselineFeedIDs` and is not an arrival. Only `refresh()` / filter re-entry re-baselines.
    /// Guards mirror the sticky set's: filter ON, and a real snapshot already exists (nil ⇒ fail-closed, pure
    /// `isUnseen`, exactly as before). ON-DEVICE ONLY — derived from the listed feed, never a server seam.
    private func admitUnseenArrivals() {
        // CONSUME the direction-change flag unconditionally — before any guard — so it can never leak past the
        // reload it was raised for and suppress a genuine arrival on some later one.
        let isRebaseline = unseenArrivalBaselineIsStale
        unseenArrivalBaselineIsStale = false
        guard unseenFilterOn, let existing = unseenStickySet, let baseline = unseenBaselineFeedIDs else { return }
        // A deliberate direction change re-baselines: this feed is a different working set, not arrivals.
        if isRebaseline {
            unseenBaselineFeedIDs = Set(entries.map { $0.id })
            return
        }
        let arrivals = Set(entries.map { $0.id }).subtracting(baseline)
        guard !arrivals.isEmpty else { return }
        unseenStickySet = existing.union(arrivals)
        unseenBaselineFeedIDs = baseline.union(arrivals)
    }

    /// AF95 — GROW the sticky unseen membership by UNIONING the currently-unseen ids into it. This COMPLEMENTS
    /// `captureUnseenStickySet` (which REPLACES the snapshot at filter entry / pull-to-refresh): called at the
    /// tail of every `reload()` (which also covers `handleLivePoke`), it admits any id that is unseen right now
    /// but was not in the entry snapshot — e.g. a photo UN-HEARTED after entry, which becomes unseen without ever
    /// being an arrival.
    ///
    /// AF95b — GROW IS NO LONGER THE ARRIVAL MECHANISM, and never could be: it runs at the reload TAIL, on the far
    /// side of the window in which the ~1 Hz ViewTime sampler flips a freshly-painted arrival to seen, and it
    /// unions only *currently-unseen* ids — so it skipped exactly the just-published photo it was added to protect
    /// (Carl, build 1919: "flashed up and disappeared"). Arrivals are now admitted by `admitUnseenArrivals` at the
    /// instant they ENTER `entries`, where freshness is guaranteed. Grow remains for the non-arrival case above.
    /// GROW NEVER REMOVES — a photo already worked through (now seen) is not re-admitted,
    /// because only *currently-unseen* ids are unioned in. Guards mirror `captureUnseenStickySet`:
    ///   • only while the filter is ON (else the grow is meaningless);
    ///   • only when a real snapshot already exists (`unseenStickySet != nil`) — preserving the nil = pure-
    ///     `isUnseen` FAIL-CLOSED contract when the filter was never entered on a loaded feed;
    ///   • skip an EMPTY feed (nothing to union, and never mint a set an entry didn't).
    /// ON-DEVICE ONLY — derived from `viewTimes` / `favourites` / hide state, never a server seam.
    private func growUnseenStickySet() {
        guard unseenFilterOn, !entries.isEmpty, let existing = unseenStickySet else { return }
        let currentlyUnseen = entries.filter { isUnseen($0.id) }.map { $0.id }
        // S2 — BOUND the set: intersect the grown membership with the current `entries` ids so ids that scrolled
        // out of the feed don't linger forever (they only cleared on pull-to-refresh before). An id absent from
        // `entries` is non-displayable anyway — `displayFiltered`'s sticky clause can only keep a still-present
        // entry visible — so pruning it cannot change the visible result, it only stops unbounded growth. Ids
        // still in `entries` (including now-seen ones the sticky clause must keep) survive the intersection.
        let entryIDs = Set(entries.map { $0.id })
        unseenStickySet = existing.union(currentlyUnseen).intersection(entryIDs)
        // AF95b — bound the arrival ledger the same way, for the same reason (it would otherwise accumulate every
        // id the feed has ever held). Safe here and NOT at the assignment site: this runs only on a NON-EMPTY
        // feed, so a transient failed listing (which wipes `entries` to `[]`) can never empty the ledger and make
        // the whole feed look like arrivals on the next successful reload.
        unseenBaselineFeedIDs = unseenBaselineFeedIDs?.intersection(entryIDs)
    }

    /// Per-photo HIDE (Row E) — ids hidden from the user's timeline (persisted in display-cache sidecars).
    /// `@Published` so dimming + the hide filter re-derive when hide toggles. ON-DEVICE ONLY.
    @Published private(set) var hiddenPhotoIDs: Set<BlobID> = []

    /// When true, hidden photos reappear in the timeline DIMMED so the user can unhide them. Persisted in
    /// `AppSettings` like the heart filter. A pure display filter — never changes what is received.
    @Published var showHiddenPhotos = false {
        didSet { AppSettings.storeStreamShowHiddenPhotos(showHiddenPhotos) }
    }

    /// Bumped to remount Stream floating toolbar after Show everything / Change filters (X20).
    @Published var toolbarChromeEpoch: Int = 0

    /// TRANSIENT "arrivals" display FILTER (Live Activity tile Tap-to-View): when non-nil, `visible`
    /// shows ONLY these blob ids — the exact set the tile announced. A pure display filter, never
    /// persisted (unlike the click/heart/hide filters), never changes what is received. Set when the
    /// tile deep link lands, cleared when the user leaves one-up so they drop back to the full stream.
    @Published var arrivalsFilter: Set<BlobID>?

    /// Apply the transient arrivals filter to the given blob ids (order-preserving newest-first from the
    /// LA cache). Empty ⇒ no filter (fall back to the full stream). ON-DEVICE ONLY.
    func setArrivalsFilter(_ ids: [BlobID]) {
        arrivalsFilter = ids.isEmpty ? nil : Set(ids)
    }

    /// Drop the transient arrivals filter — the user left one-up; show the full Click stream again.
    func clearArrivalsFilter() {
        guard arrivalsFilter != nil else { return }
        arrivalsFilter = nil
    }

    /// A one-shot request to drop STRAIGHT into one-up on this blob once the Stream is mounted and the feed
    /// has reloaded (Live Activity Tap-to-View). The View owns the `enterPeek` machinery (it holds the local
    /// `@State peekedID` mirror), so `RingNavShell` can't call it directly — it parks the target here and
    /// `StreamView` observes + consumes it. Cleared by `consumePendingArrivalsPeek()`.
    @Published var pendingArrivalsPeek: BlobID?

    /// Consume the one-shot arrivals peek target (returns it once, then nils it). ON-DEVICE ONLY.
    func consumePendingArrivalsPeek() -> BlobID? {
        guard let id = pendingArrivalsPeek else { return nil }
        pendingArrivalsPeek = nil
        return id
    }

    // NOTE (2026-07-03): the `useCollectionViewGrid` dev flag is GONE — the `UICollectionView` grid IS the
    // Stream (Carl retired the legacy eager grid + its Settings > Developer toggle; a device stuck on a
    // persisted `false` was how the F10 fixes silently missed their target). The eager `feed` branch in
    // `StreamView` survives ONLY as the renderer of the entitlement-gate / heart-empty states, where
    // `visible` is empty and no photo grid mounts.

    // MARK: - Timeline-spine ⇄ UICollectionView grid scroll bridge (Stream grid rebuild — spine re-host)
    //
    // The Timeline Spine + the ViewTime heatmap were wired to the OLD eager `LazyVStack` scroll (via SwiftUI
    // `@State` + a `ScrollViewReader`). The new `UICollectionView` grid owns its own scroll, so the spine is
    // re-hosted onto it through this thin bridge — the same two wires the eager path uses, just routed through
    // the model so the SwiftUI spine overlay and the UIKit collection view can talk:
    //   - FEED → THUMB: the grid's `scrollViewDidScroll` writes `gridScrollFraction` + `gridThumbHeightFraction`;
    //     the spine binds to them so its thumb + position track the grid's scroll. These are on the INDEX axis —
    //     `TimelineSpineGeometry.viewportTopFraction` (`firstVisibleIndex / total`) and `viewportLengthFraction`
    //     (`visibleCount / total`) — NOT the points-axis `autoTrackFraction` this note used to name, which FIX 3
    //     moved off precisely because it drifted from the marks whenever tile heights varied. Only `offsetMinY`
    //     still travels in the `autoTrackFraction` convention (reveal detector + coalesce timing). Anything
    //     resolving this fraction back to an ITEM must therefore stay on the index axis; see
    //     `refreshCurrentTopGroup`.
    //   - DRAG → FEED: the spine's thumb drag / tap-to-jump calls `gridRequestScroll(toFraction:)`, which the
    //     attached `gridScroller` (the grid Coordinator) turns into a `setContentOffset`.
    // PRIVACY: pure on-device UI plumbing — no protocol, no server field, nothing synced. Only meaningful while
    // the `UICollectionView` grid is mounted; the eager path keeps its own SwiftUI `@State` wiring untouched.

    /// Spine-only scroll bridge (X31). High-frequency FEED→THUMB writes land HERE so they invalidate the spine
    /// chrome without re-diffing the whole Stream tree (`@ObservedObject` on `StreamViewModel`).
    let spineScroll = StreamSpineScrollBridge()

    /// The grid's scroll fraction (0 = newest/top, 1 = oldest/bottom). Forwarded onto `spineScroll` so existing
    /// call sites / tests keep working; the spine chrome observes the bridge directly.
    var gridScrollFraction: CGFloat {
        get { spineScroll.fraction }
        set { spineScroll.fraction = newValue }
    }

    /// The grid's live scroll offset in the `autoTrackFraction` convention (0 at top, negative as content scrolls
    /// up). Published via `spineScroll` so the re-hosted spine can apply E1 entry seeding without treating the
    /// first layout sample as user scroll — and without invalidating Matrix / pill / grid host.
    var gridScrollOffsetMinY: CGFloat { spineScroll.offsetMinY }

    /// True while the feed (`UICollectionView` or eager `ScrollView`) is in an active user scroll — tracking,
    /// decelerating, or a recent offset delta on the eager path. Drives X31 decoration policy: freeze the
    /// Matrix backdrop clock and defer visible-block layout publishes until scroll ends.
    @Published private(set) var feedIsScrolling = false

    /// The grid's viewport-proportional thumb height as a fraction of the spine track (§2.5). Forwarded onto
    /// `spineScroll` (spine-only invalidation).
    var gridThumbHeightFraction: CGFloat {
        get { spineScroll.thumbHeightFraction }
        set { spineScroll.thumbHeightFraction = newValue }
    }

    /// The DRAG-VS-AUTO-TRACK guard for the grid spine (§2.5). True while the thumb is being dragged; the grid's
    /// `scrollViewDidScroll` then stands its FEED → THUMB write DOWN so the drag's own offset echo can't fight it.
    /// Set by the spine's `isDragging` binding (via `gridSpineDragging`).
    var gridSpineIsDragging = false

    // MARK: - Ring nav wrap handle ↔ timeline spine (RingNavShell reads; StreamView publishes)

    /// Whether the timeline spine overlay is visible (multi-photo grid — not peek or Focus).
    @Published private(set) var timelineSpineVisibleForRingNav = false
    /// Whether the spine is expanded wide vs the collapsed sliver. Meaningful only when `timelineSpineVisibleForRingNav`.
    @Published private(set) var timelineSpineExpandedForRingNav = false
    /// The focused photo while the Stream's Focus overlay is up. The Boolean stays published for existing UI
    /// diagnostics, while the id lets ViewTime accrue 100% to the active single photo.
    private var streamFocusedID: BlobID?
    /// True while the Stream's Focus overlay is up (the view publishes this; peek uses `peekedID` directly).
    @Published private(set) var streamFocusActive = false

    /// Hide the Stream's floating beans (toolbar pill + per-photo metadata capsules) while the timeline spine is
    /// expanded wide (so they do not shift with the spine animation), or during 1-up peek / Focus overlays (E2/E7/E10).
    /// Stored + Combine-derived (not a computed getter) so `@Published` fires and UIKit-hosted grid cells reconfigure.
    @Published private(set) var streamBeansHidden = false

    /// Stand grid autoplay down while a 1-up peek / Focus overlay owns playback. Deliberately NOT a function of the
    /// timeline spine, and NOT `streamBeansHidden`: the spine expands constantly while scrolling or brushing near it,
    /// so gating the autoplay zone on the bean rule (which folds the spine in) dropped the zone on every spine flip
    /// and tore the players down mid-play — each one reached `.playing`, then grace-parked and released ~1.5 s later
    /// while its id was STILL a target (build 1837: ap_create=35, ap_gracefire=19, ap_reuse=1). The spine is CHROME;
    /// it must never reach playback. Keep this rule free of chrome terms.
    @Published private(set) var autoplaySuppressed = false

    /// AF72 — the user's standing grid-AUTOPLAY preference (Settings, not the toolbar). DEFAULT ON; persisted in
    /// `AppSettings`, survives launches. When OFF, the grid stops auto-playing motion cells; an explicit tap still
    /// plays one, and 1-up is unaffected (the controller only reads this for the grid resolve). DELIBERATELY SEPARATE
    /// from `autoplaySuppressed` (the transient 1-up/Focus ZONE flag): routing this through the zone would tear the
    /// players down and break tap-to-play — this is a pure input to `StreamAutoplayPolicy.resolve`, folded with
    /// system Reduce Motion in the controller. ON-DEVICE ONLY — never a server seam.
    @Published var autoplayEnabled = AppSettings.streamAutoplayDefault {
        didSet { AppSettings.storeStreamAutoplay(autoplayEnabled) }
    }

    /// Publishes Focus overlay presence so bean visibility, ring-nav spine state, and ViewTime exclusivity stay
    /// in sync with the view.
    func setStreamFocusActive(_ active: Bool, focusedID: BlobID? = nil) {
        streamFocusedID = active ? focusedID : nil
        if streamFocusActive != active { streamFocusActive = active }
        syncOverlayFlags()
    }

    /// Convenience for the Focus overlay's active id; nil means Focus is closed.
    func setStreamFocusedPhoto(_ id: BlobID?) {
        setStreamFocusActive(id != nil, focusedID: id)
    }

    /// Publishes spine overlay state so RingNavShell can inset the Stream wrap peanut handle ONLY while the spine
    /// is expanded wide (zero when collapsed/hidden so the handle sits on the true left edge).
    func publishTimelineSpineRingNavState(shows: Bool, expanded: Bool) {
        if timelineSpineVisibleForRingNav != shows { timelineSpineVisibleForRingNav = shows }
        if timelineSpineExpandedForRingNav != expanded { timelineSpineExpandedForRingNav = expanded }
        syncOverlayFlags()
    }

    /// Recompute the overlay-derived flags synchronously from peek, Focus, and expanded-spine inputs. Load-bearing:
    /// the prior Combine + `.receive(on: RunLoop.main)` deferred the assign one tick — SwiftUI re-rendered on
    /// spine @Published changes while `streamBeansHidden` was still stale (build 1177: spine=1/1, hidden=0).
    /// Both flags derive HERE, off the same inputs and on the same tick, so the CHROME rule and the PLAYBACK rule
    /// can never drift apart at a call site that remembers only one of them.
    private func syncOverlayFlags() {
        let overlayUp = (peekedID != nil) || streamFocusActive
        if autoplaySuppressed != overlayUp { autoplaySuppressed = overlayUp }
        let shouldHide = overlayUp
            || (timelineSpineVisibleForRingNav && timelineSpineExpandedForRingNav)
        guard streamBeansHidden != shouldHide else { return }
        streamBeansHidden = shouldHide
        StreamBeansDiagnostic.logFlip(
            hidden: shouldHide,
            peeked: peekedID != nil,
            focus: streamFocusActive,
            spineVisible: timelineSpineVisibleForRingNav,
            spineExpanded: timelineSpineExpandedForRingNav,
            vmID: ObjectIdentifier(self)
        )
    }

    /// The scroll target the spine drives — the grid Coordinator, attached on `makeUIView`. Weak so the
    /// representable owns its lifetime; cleared when the grid is dismantled.
    private weak var gridScroller: StreamGridScrolling?

    /// Attach (or clear) the grid's scroll target so the spine's drag / jump can move the collection view.
    func attachGridScroller(_ scroller: StreamGridScrolling?) { gridScroller = scroller }

    /// FEED → THUMB: the grid's `scrollViewDidScroll` publishes the live scroll fraction + thumb proportion here,
    /// computed with the SAME pure geometry the eager path uses. Stands down (no write) while the thumb is being
    /// dragged so the drag's own offset echo can't fight the auto-track. A tiny deadband avoids thrash.
    /// X31 — feed scroll phase for decoration policy (Matrix rain freeze + deferred block publishes).
    func setFeedScrolling(_ scrolling: Bool) {
        guard feedIsScrolling != scrolling else { return }
        feedIsScrolling = scrolling
    }

    func gridPublishScroll(offsetMinY: CGFloat, viewport: CGFloat, content: CGFloat,
                           firstVisibleIndex: Int, visibleCount: Int, total: Int,
                           visibleShares: [ViewTimeAreaShare] = [],
                           centreRowBucketKeys: Set<Int> = [],
                           scrollDirection: Int = 0,
                           feedWidth: CGFloat = 0) {
        // X31 — coalesce onto the spine-only bridge. Deadband + min-interval live in
        // `StreamScrollDecorationPolicy` so slow drags no longer 120 Hz-invalidate StreamView.
        // FIX 3 — the bridge now positions the handle + white viewport box from the top-most VISIBLE item's index
        // + the on-screen count (the SAME index axis the marks use), NOT the scroll-offset-in-points fraction.
        spineScroll.publish(offsetMinY: offsetMinY,
                            firstVisibleIndex: firstVisibleIndex,
                            visibleCount: visibleCount,
                            total: total,
                            isDraggingThumb: gridSpineIsDragging,
                            feedIsScrolling: feedIsScrolling)
        // CURRENT-GROUP SPOTLIGHT (AN-T8 centred-past): the lit bucket is whichever day-period owns a cell on the
        // viewport's vertical CENTRE row, committed one-index-per-tick (no march) and advancing through co-row
        // buckets in feed order (no skip). Stickiness is GEOMETRIC (position), not area-based — a 1–2 photo
        // bucket stays lit exactly as long as a large one. Fallback to area-dominance / index-axis top-item only
        // when the centre isn't measurable (first layout / unit tests without a collection view).
        refreshCurrentTopGroup(visibleShares: visibleShares,
                               centreRowBucketKeys: centreRowBucketKeys,
                               scrollDirection: scrollDirection,
                               feedWidth: feedWidth,
                               viewportHeight: viewport,
                               fallbackFraction: TimelineSpineGeometry.viewportTopFraction(
                                firstVisibleIndex: firstVisibleIndex, total: total))
    }

    /// Flush a coalesced scroll publish (drag / deceleration end) so the thumb + reveal detector catch up.
    func gridFlushScrollPublish(offsetMinY: CGFloat, viewport: CGFloat, content: CGFloat,
                                firstVisibleIndex: Int, visibleCount: Int, total: Int,
                                visibleShares: [ViewTimeAreaShare] = [],
                                centreRowBucketKeys: Set<Int> = [],
                                scrollDirection: Int = 0,
                                feedWidth: CGFloat = 0) {
        spineScroll.flush(offsetMinY: offsetMinY,
                          firstVisibleIndex: firstVisibleIndex,
                          visibleCount: visibleCount,
                          total: total,
                          isDraggingThumb: gridSpineIsDragging)
        // Settle the spotlight on the centred bucket (drag / deceleration end). Same AN-T8 rule as the per-tick
        // path — caption + highlight stay locked because both read `currentTopGroupKey`.
        refreshCurrentTopGroup(visibleShares: visibleShares,
                               centreRowBucketKeys: centreRowBucketKeys,
                               scrollDirection: scrollDirection,
                               feedWidth: feedWidth,
                               viewportHeight: viewport,
                               fallbackFraction: TimelineSpineGeometry.viewportTopFraction(
                                firstVisibleIndex: firstVisibleIndex, total: total))
    }

    /// DRAG → FEED: the spine's thumb drag / tap-to-jump asks the grid to scroll to a fraction. Forwarded to the
    /// attached Coordinator, which maps it onto a `setContentOffset` over the collection view's scrollable span.
    func gridRequestScroll(toFraction frac: CGFloat) {
        gridScroller?.scrollGrid(toFraction: max(0, min(1, frac)))
    }

    /// Refresh `favourites` from the on-disk sidecars (the explicit-choice subset). Called on reload and after
    /// a heart toggle so the heart + the filter reflect the persisted state.
    func refreshFavourites() {
        guard let userState else { return }
        favourites = userState.favourites()
    }

    /// Refresh `hiddenPhotoIDs` from the §8.22 user-state sidecars. Called on reload and after a hide toggle.
    func refreshHiddenPhotos() {
        guard let userState else { return }
        hiddenPhotoIDs = userState.hiddenPhotoIDs()
    }

    /// Whether `id` is hidden from the user's stream timeline.
    func isPhotoHidden(_ id: BlobID) -> Bool { hiddenPhotoIDs.contains(id) }

    /// Opacity for a timeline cell — dimmed when hidden photos are being shown.
    func photoTimelineOpacity(_ id: BlobID) -> Double {
        (showHiddenPhotos && isPhotoHidden(id)) ? 0.42 : 1.0
    }

    /// Hide or unhide a photo from the stream timeline. Persists to the encrypted sidecar. Clears peek if the
    /// peeked photo was hidden. ON-DEVICE ONLY — never a server write.
    func setPhotoHidden(_ id: BlobID, hidden: Bool) {
        // INERT when the durable store is dead: the eye rendered visibly dead and should not have accepted this
        // tap; if it somehow fires, refuse it rather than pretend to persist (no silent no-op).
        guard let userState else { return }
        do {
            // §8.22 — the record is MINTED ON DEMAND (no `requireCached` gate); a video / Live / not-yet-warmed
            // still all get a record, so the write always lands or throws. AF44's `warmSidecarThenApply` is gone.
            try userState.setHiddenFromStream(id, hidden, rootExpiresAt: rootExpiry(for: id))
            refreshHiddenPhotos()
            if hidden, peekedID == id { peekedID = nil }
            Haptics.tap()
        } catch {
            flash("Couldn't save hide")
            Haptics.cutTear()
        }
    }

    func hidePhoto(_ id: BlobID) { setPhotoHidden(id, hidden: true) }
    func unhidePhoto(_ id: BlobID) { setPhotoHidden(id, hidden: false) }

    // MARK: Display aspect (true-aspect crop-relax — on-device-only layout hint, mirrors the heart)

    /// The per-photo DISPLAY ASPECT (`width / height`), keyed by id, for the photos whose aspect has been
    /// recorded (computed from the decrypted display image at the FIRST decrypt and persisted to the encrypted
    /// sidecar). Absent ⇒ aspect not yet known (the masonry layout falls back to 1:1 for that one cell until its
    /// first decrypt lands + records it). Seeded from the on-device display-cache sidecars; `@Published` so the
    /// grid relayouts when a never-yet-cached photo's aspect first lands. ON-DEVICE ONLY — exactly like
    /// `favourites` / `viewTimes`, the aspect never leaves the device, never syncs, never enters EXIF/XMP.
    @Published private(set) var displayAspects: [BlobID: Double] = [:]

    /// Refresh `displayAspects` from the on-disk sidecars. Called on reload (alongside `refreshFavourites`) so a
    /// cached photo's aspect is known before its first paint — the masonry then renders true-aspect on the FIRST
    /// frame with NO reflow, including across relaunch.
    func refreshDisplayAspects() {
        guard let displayCache else { return }
        displayAspects = displayCache.displayAspects()
    }

    /// One photo's recorded display aspect (`width / height`), or `nil` if not yet known. The masonry layout
    /// (<=2 columns) reads this; a `nil` falls back to 1:1 for that cell until its first decrypt records it.
    func displayAspect(_ id: BlobID) -> CGFloat? { displayAspects[id].map { CGFloat($0) } }

    /// Record + persist `image`'s aspect for `id` at its FIRST decrypt — the SAME write path the heart uses
    /// (re-seal the encrypted sidecar in place; on-device only). Idempotent: a no-op if the aspect is already
    /// recorded with the same value or the image is degenerate. Republishes `displayAspects` so the 1-up peek of a
    /// never-yet-cached photo picks up its true shape the instant its decrypt lands.
    /// Fail-soft on the persist (the aspect is a layout nicety, not load-bearing): a failed sidecar write is
    /// logged, the in-memory map still updates so the live layout is correct this session.
    private func recordDisplayAspect(_ id: BlobID, from image: UIImage) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let aspect = Double(size.width / size.height)
        guard aspect.isFinite, aspect > 0, displayAspects[id] != aspect else { return }
        displayAspects[id] = aspect
        guard let displayCache else { return }
        do { try displayCache.setDisplayAspect(id, aspect) }
        catch { Self.cacheLog.error("recordDisplayAspect: display-cache re-seal failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)") }
    }

    /// One photo's explicit favourite tri-state: `true` (hearted), `false` (un-hearted), `nil` (no choice/auto).
    func favourite(_ id: BlobID) -> Bool? { favourites[id] }

    /// The EFFECTIVE hearted state for a photo (Heart Slice A): a manual choice wins; absent an explicit choice,
    /// a full auto-fill (ViewTime >= the keep threshold) counts as hearted. Pure logic in `StreamHeart`.
    func effectiveHearted(_ id: BlobID) -> Bool {
        StreamHeart.effectiveHearted(favourite: favourites[id], viewTimeSeconds: viewTimeSeconds(id))
    }

    /// The heart's bottom-to-top dark-red fill fraction (0...1) for a photo — a linear progress-to-kept gauge
    /// over the unified keep threshold. Drives the per-photo heart fill. ON-DEVICE ONLY.
    func heartFillFraction(_ id: BlobID) -> Double {
        StreamHeart.fillFraction(viewTimeSeconds: viewTimeSeconds(id))
    }

    /// Whether the visible heart should show the slow "earning love" pulse. This is true only while the sampler
    /// has actually accrued seconds for this id on a live tick, and never once the photo is already loved.
    func isAutoLoveAccumulating(_ id: BlobID) -> Bool {
        viewTimeAccumulatingIDs.contains(id) && !effectiveHearted(id)
    }

    /// TOGGLE the heart for a photo (Heart Slice A). Tapping an empty heart explicitly loves it. Tapping a
    /// filled heart clears the explicit choice AND resets that photo's ViewTime so it becomes empty now and can
    /// earn automatic love again from fresh attention. Persists to the encrypted sidecar (re-seal in place) and
    /// republishes `favourites` / `viewTimes`. ON-DEVICE ONLY — never a server write, never synced, never a
    /// receipt. Fail-loud (a status flash) on a persist error.
    func toggleFavourite(_ id: BlobID) {
        // INERT when the durable store is dead: the heart rendered visibly dead and should not have accepted the
        // tap; refuse it rather than silently no-op.
        guard let userState else { return }
        let wasFilled = effectiveHearted(id)
        let expiry = rootExpiry(for: id)
        do {
            if wasFilled {
                try userState.setFavourite(id, nil, rootExpiresAt: expiry)
                try userState.resetViewTime(id)
                viewTimeSampler?.clearAccumulator(for: id)
            } else {
                // §8.22 — MINTED ON DEMAND (no `requireCached`, no warm-then-apply): a video / Live / not-yet-warmed
                // still all persist their love here, keyed by the publication rather than the display copy.
                try userState.setFavourite(id, true, rootExpiresAt: expiry)
            }
            refreshFavourites()
            refreshViewTimes()
            if wasFilled { Haptics.tap() }
        } catch {
            flash("Couldn't save the heart")
            Haptics.cutTear()
        }
    }

    /// Explicitly love a photo without toggling an already-loved one back off. Used by the one-up triage swipe so
    /// a rightward "Love" verdict is idempotent and shares the same persisted favourite sidecar as a heart tap.
    func lovePhoto(_ id: BlobID) {
        guard !effectiveHearted(id) else { return }
        // INERT when the durable store is dead.
        guard let userState else { return }
        do {
            // §8.22 — minted on demand; a video / Live / not-yet-warmed still all persist their love here.
            try userState.setFavourite(id, true, rootExpiresAt: rootExpiry(for: id))
            refreshFavourites()
            refreshViewTimes()
        } catch {
            flash("Couldn't save the heart")
            Haptics.cutTear()
        }
    }

    /// Refresh `viewTimes` from the on-disk sidecars merged with the live in-memory accumulator. Called on
    /// reload and after a flush so the heatmap reflects both persisted and freshly-accrued attention.
    func refreshViewTimes() {
        guard let userState else { return }
        var merged = userState.viewTimes()
        if let pending = viewTimeSampler?.accumulator {
            for (id, secs) in pending { merged[id, default: 0] += secs }
        }
        viewTimes = merged
    }

    /// DEV-ONLY (Item 4 — secret double-tap reset on the scrubber thumb): zero ALL ViewTime so the heatmap can
    /// be re-tested from black repeatedly. Order matters: (1) ZERO the on-disk sidecars, (2) DROP the sampler's
    /// in-memory accumulator WITHOUT flushing (so a pending flush can't re-add the seconds we just discarded),
    /// (3) clear the published `viewTimes` so the Spine goes black and every per-photo label reads `0.0s`
    /// immediately. ON-DEVICE ONLY. A no-op (returns 0) when there is no display cache (the mock path).
    /// Fail-loud: a failed disk zero propagates so the caller can surface it (no silent fallbacks).
    @discardableResult
    func resetAllViewTimes() throws -> Int {
        guard let userState else { return 0 }
        let zeroed = try userState.resetAllViewTimes()
        viewTimeSampler?.clearAccumulator()
        viewTimes = [:]
        return zeroed
    }

    /// The stream's PEAK ViewTime — the single most-viewed photo's seconds (ADR-0022 §2.3 relative scale).
    /// The heatmap maps this to full blue and scales every other photo against it. `0` when nothing has been
    /// viewed yet (the whole strip is then black, which is correct).
    var viewTimePeak: Double { viewTimes.values.max() ?? 0 }

    /// One photo's CURRENT ViewTime in seconds — the SAME number the Spine projects: the persisted seconds
    /// plus the live in-memory accumulator (because `refreshViewTimes` folds the accumulator into `viewTimes`
    /// every tick, Item 1). Drives the per-photo live readout label (Item 2). `0` for a never-viewed photo.
    /// ON-DEVICE ONLY — `viewTimes` never leaves the device (ADR-0022 §3).
    func viewTimeSeconds(_ id: BlobID) -> Double { viewTimes[id] ?? 0 }

    /// The per-photo ViewTime readout (Item 2): one decimal + an `s` suffix, e.g. `12.4s`. Increments live
    /// while you dwell (it reads `viewTimeSeconds`, which the ~1 Hz live repaint keeps current).
    func viewTimeLabel(_ id: BlobID) -> String {
        String(format: "%.1fs", viewTimeSeconds(id))
    }

    /// One mark on the Timeline Spine: an entry (or the FIRST entry of a zoomed-out bucket) plus the ViewTime
    /// the heatmap should render for it. At the feed level that ViewTime is the photo's own; at a zoomed-out
    /// level it is the MAX (hottest member's) ViewTime of the photos the row covers (build 1023 — so a single
    /// hot photo glows full red rather than being washed out by the average).
    struct SpineMark: Identifiable {
        let id: BlobID
        let entry: StreamEntry
        let viewTime: Double
        /// How many photos this mark covers (Item 8) — 1 at the Feed level, the bucket size when zoomed out.
        /// The spine sizes each mark proportionally to this so a taller wrapped block gets a taller mark and
        /// the heatmap lines up vertically with what's on screen.
        let memberCount: Int
    }

    /// The EFFECTIVE heat seconds the Spine heatmap should render for a photo (AF13). The spine is a LOVE map,
    /// not a raw-dwell map: an effectively-LOVED photo — an explicit heart TAP (`favourites[id] == true`) OR a
    /// dwell past the keep threshold — projects FULLY HOT, pinned to `StreamSettings.keepThresholdSeconds` (the
    /// heatmap's saturation point, where `ViewTimeHeatmap.intensity ≈ 0.9`). Without this a photo loved by an
    /// explicit tap has ~zero dwell and read DIM on the spine despite the full red heart. Everything NOT loved
    /// scales by its raw dwell exactly as before (and a not-loved photo is always below the threshold, so the
    /// else branch never exceeds it). The cap means extra dwell above "loved" is irrelevant — one hotness for
    /// loved, matching the founder's model. DISPLAY-COLOUR only: reads `favourites` / `viewTimes`, mutates
    /// nothing; the stored ViewTime, the accrual split, and the EXIF/XMP are UNCHANGED (ON-DEVICE, ADR-0022 §3).
    func effectiveHeat(_ id: BlobID) -> Double {
        effectiveHearted(id) ? StreamSettings.keepThresholdSeconds : (viewTimes[id] ?? 0)
    }

    /// The marks the Timeline Spine projects (ADR-0022 §2.4). At the feed level, one mark per visible photo
    /// carrying its own effective heat. Zoomed out, ONE MARK PER RENDERED GRID ROW carrying the AVERAGE of that
    /// row's effective heat. Newest first (top of the Spine = Now, §2.1).
    ///
    /// AF59 — the marks now RE-FLOW with the pinch, and that reverses the old "buckets stay stable as you zoom"
    /// behaviour deliberately. They were one mark per DAY-PERIOD BUCKET — a grouping decoupled from zoom — coloured
    /// by the bucket's hottest member. That made the love heatmap dead above the feed level: a "Tue 14 · Morning"
    /// bucket of 14 photos was ONE mark at its MAX, so unhearting 2 of the 14 left the max, and therefore the
    /// pixel, unchanged. A ROW is what the eye actually pairs a mark with, and an AVERAGE moves whenever any
    /// member's heat moves, so every heart lands on screen. The row partition is closed-form from
    /// `StreamLayoutEstimate.itemsPerRow` — the flow-in layout's own wrap rule, NOT `columns(...)`, which counts
    /// only the thumbs fitting wholly inside the width and so stops matching the rows mid-pinch.
    ///
    /// At 1-up a row IS one photo, so the feed branch below is this same model with `itemsPerRow == 1`; it is kept
    /// explicit because the feed level also carries its own true-aspect row heights (AF48).
    /// DISPLAY-COLOUR only — per-photo ViewTime accrual is unchanged.
    func spineMarks(feedWidth: CGFloat) -> [SpineMark] {
        if isFeedLevel {
            // AF13 — a mark's heat is the EFFECTIVE heat (love ⇒ fully hot), not raw dwell, so a photo loved by
            // an explicit heart tap glows hot despite ~zero dwell.
            return visible.map { SpineMark(id: $0.id, entry: $0, viewTime: effectiveHeat($0.id),
                                           memberCount: 1) }
        }
        // `visible` re-filters + re-sorts on every access and this runs twice per Spine body — read it ONCE.
        let items = visible
        let perRow = StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: visibleRungPosition)
        return stride(from: 0, to: items.count, by: perRow).compactMap { start in
            let row = items[start..<min(start + perRow, items.count)]
            guard let head = row.first else { return nil }
            // AF13 — the row averages its members' EFFECTIVE heat (love ⇒ fully hot), so a heart lights its row
            // whether the love was earned by dwell or by an explicit tap. A PARTIAL last row averages only the
            // photos actually in it: an empty slot is not a cold member, and weighting one down would make the
            // last row read colder than the very same photo does at 1-up, where every row holds one.
            let heat = ViewTimeHeatmap.bucketAverage(row.map { effectiveHeat($0.id) })
            return SpineMark(id: head.id, entry: head, viewTime: heat, memberCount: row.count)
        }
    }

    /// The peak heat ACROSS THE CURRENT SPINE MARKS (ADR-0022 §2.3, zoom-aware). At the feed level this equals
    /// `viewTimePeak`; zoomed out the marks are row AVERAGES, so this is the hottest row's average. The COLOUR
    /// mapping is pure-absolute (a mark's seconds drive its own brightness, peak ignored), so this is retained
    /// only for the call sites that still read a relative peak. `0` ⇒ all black.
    func spinePeak(feedWidth: CGFloat) -> Double {
        spineMarks(feedWidth: feedWidth).map { $0.viewTime }.max() ?? 0
    }

    /// The MEASURED rendered height (points) of each on-screen block, keyed by the block's HEAD photo id (the
    /// id `spineMarks` emits for that block). The Spine weights each mark by this so a mark's height is a true
    /// 1:1 map of what is on screen — NOT a raw-photo-count weighting, which drifts badly (must-fix 3).
    /// The keys MUST be the same partition the marks are: they are row heads zoomed out and photo ids at the feed
    /// level, filed by `StreamGridView`'s `rowBlocks` / `feedFloorBlocks` respectively. A block filed under some
    /// OTHER shape's head would hand whichever mark happened to share that id a foreign height, and that mark
    /// would swallow the track (AF59).
    /// `@Published` so the Spine re-lays-out as blocks measure / change. ON-DEVICE layout state only.
    @Published private(set) var blockHeights: [BlobID: CGFloat] = [:]

    /// Set the on-screen BLOCKS' visible-area shares for THIS tick window (Item 7b — split accrual). Each
    /// block is a feed row (Feed level, one member) or a grid row (zoomed out, up to `itemsPerRow` members). The
    /// model SPLITS each block's on-screen area share evenly across its member photos via
    /// `ViewTimeAccrual.perPhotoShares`, so a bucket's dwell divides across the photos in it and the sampler
    /// accrues per-photo exactly as at the Feed level (where N == 1 ⇒ full credit, byte-identical to before).
    /// This is what makes the heatmap glow when zoomed out. ALSO records each block's MEASURED rendered height
    /// keyed by its head id for the Spine's 1:1 mark layout (must-fix 3). A no-op for accrual when the sampler
    /// is absent (mock path), but the heights are still captured so the Spine lays out correctly everywhere.
    func setVisibleBlocks(_ blocks: [ViewTimeBlockShare]) {
        currentAreaShares = ViewTimeAccrual.perPhotoShares(
            fromBlocks: blocks.map { ($0.share, $0.members) })
        var heights: [BlobID: CGFloat] = [:]
        for b in blocks {
            guard let head = b.members.first, b.height > 0 else { continue }
            // A block's head id is its FIRST member at both levels: a feed row's single id, or a grid row's first
            // photo (the same head `spineMarks` keys its mark on). Keep the tallest report for a head (a block
            // re-measures as it scrolls; the full height is the stable maximum).
            heights[head] = max(heights[head] ?? 0, b.height)
        }
        // Only republish when the set actually changed — avoids a layout→publish→layout feedback loop.
        if heights != blockHeights { blockHeights = heights }
    }

    /// The per-mark WEIGHTS the Spine feeds `markLayout` (must-fix 3): each spine mark's block height in
    /// points. Prefers the MEASURED height (`blockHeights[mark.id]`); before a block has been measured (the
    /// first frame, or a bucket just scrolled into existence) it falls back to an ESTIMATE from the member
    /// count and the feed width, so the spine is never wildly wrong even pre-measurement. At the Feed level the
    /// measured height is the photo's OWN full-width true-aspect row (AF48), so a portrait mark is honestly
    /// taller than a landscape one; the flat `feedRowHeight` estimate only stands in until that row measures.
    func spineMarkWeights(feedWidth: CGFloat) -> [CGFloat] {
        spineMarks(feedWidth: feedWidth).map { mark in
            if let h = blockHeights[mark.id], h > 0 { return h }
            // Pre-measurement fallback reads the SAME CONTINUOUS rung position (Item 3) the rendered grid cell
            // uses, so the spine estimate tracks the live photo size across the whole pinch — not the snapped
            // rung, which would drift the marks from the blocks mid-gesture. AF59: a zoomed mark IS one rendered
            // row, and `prepareFlowIn` lays every row at the same `cellEdge`, so the row height is the whole
            // estimate — a row's member count no longer moves it.
            return isFeedLevel
                ? StreamLayoutEstimate.feedRowHeight
                : StreamLayoutEstimate.rowHeight(feedWidth: feedWidth, rungPosition: visibleRungPosition)
        }
    }

    /// C13 — refresh `currentAreaShares` from the grid's LIVE on-screen cells (the attached `gridScroller`), so
    /// ViewTime accrues to what is ACTUALLY on screen this instant rather than the frozen snapshot last filed by
    /// `setVisibleBlocks` on a scroll-settle / structural apply / zoom change. Called on EVERY ~1 Hz sampler tick
    /// (via the `areaShares` closure) and on Stream re-appear. Updates ONLY the per-photo area shares — NOT the
    /// `@Published blockHeights` — so it can run every second without triggering a layout/publish feedback loop.
    /// A no-op when no grid is attached (the mock / unit-test path), where `currentAreaShares` stays whatever
    /// `setVisibleBlocks` last set, so the existing sampler tests keep driving accrual directly.
    private func refreshOnScreenAreaSharesFromLiveGrid() {
        guard let scroller = gridScroller else { return }
        // AF42/AF43 — accrue by PER-ON-SCREEN-CELL visible area (each photo earns its own screen-area fraction),
        // NOT a block's share split evenly across all its members. The block even-split (the prior wiring) spread
        // 1/N of every second across EVERY feed photo including off-screen ones: dwelling reddened nothing (AF42)
        // and, over minutes, every photo crept past the keep threshold into an auto-loved all-red column spine
        // (AF43). Per-cell area shares give the on-screen photo ~1.0/s and an off-screen one 0 (stays black).
        // `currentOnScreenBlocks()` is still used by `setVisibleBlocks` for the spine's mark-HEIGHT weighting.
        // GRID-ATTENTION BOOST (StreamSettings.gridAttentionBoost) — credit each on-screen cell more than its raw
        // pixel-fraction so grid dwell isn't ~6x slower than a full-screen dwell; clamped to 1.0 so a full-screen
        // cell still earns at most 1.0/s. Live-grid path only; the 1-up/peek path already funnels the full 1.0.
        let boost = StreamSettings.gridAttentionBoost
        currentAreaShares = scroller.currentOnScreenPhotoShares().map {
            ViewTimeAreaShare(blobID: $0.blobID, share: min(1.0, $0.share * boost))
        }
    }

    /// Drive the ViewTime sampler's "Stream on-screen" gate (Slice B). The Stream view sets `true` on appear
    /// and `false` on disappear; the sampler pauses instantly when it drops. A no-op on the mock path.
    func setStreamOnScreen(_ on: Bool) {
        isStreamOnScreen = on
        if on {
            // C13 — RE-APPEAR: repopulate the on-screen shares LIVE from the grid so a static feed (no scroll/zoom
            // since it appeared) accrues from the very first tick, instead of sitting at the `[]` the off-screen
            // teardown left behind until the next scroll-settle republish.
            refreshOnScreenAreaSharesFromLiveGrid()
        } else {
            currentAreaShares = []   // off-screen earns nothing
        }
        viewTimeSampler?.setStreamOnScreen(on)
    }

    /// Drive the ViewTime sampler's "app active" gate (Slice B) — `scenePhase == .active`. A no-op on mock.
    func setAppActive(_ active: Bool) {
        isAppActive = active
        viewTimeSampler?.setAppActive(active)
    }

    /// Drive the ViewTime sampler's "device unlocked" gate (Slice B) — protected-data availability. A no-op
    /// on the mock path. The view seeds it from `UIApplication.isProtectedDataAvailable` and updates it on
    /// the protected-data-will-become-unavailable / did-become-available notifications.
    func setDeviceUnlocked(_ unlocked: Bool) { viewTimeSampler?.setDeviceUnlocked(unlocked) }

    private var flashTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    /// True once `load()` has completed at least once. A re-mount of the (hoisted) view then refreshes the
    /// list in place via `loadIfNeeded()` WITHOUT clearing the decrypt cache or re-listing from scratch —
    /// the persistence half of Task A's "leaving + returning reuses the same model".
    private var loadedOnce = false

    /// K37b — COLD-START CLICK-LOADING STATE. True for the window `load()`'s K37 retry loop is spinning with
    /// zero entries — i.e. the account/Click-world isn't ready yet. One half of the initial-loading signal (the
    /// other is the through-decrypt window below). Cleared the moment entries land (success) OR the retry loop
    /// gives up (final attempt exhausted) — it must never spin forever.
    @Published private(set) var isColdStartLoading = false

    /// K37b (device retest fix) — has the FIRST photo actually decrypted-and-been-rendered yet? On the live
    /// encrypted path a tile stays a dark placeholder until its bytes fetch + unlock, so entries loading is NOT
    /// the same as photos being ON SCREEN: the grid reads BLACK for the whole initial decrypt window even
    /// though `visible` is already non-empty. This flips true the first time ANY blob lands in
    /// `decryptedImages`, and the initial-loading overlay stays up until then — so the fresh-launch experience
    /// is "spinner → photos fill in", never "black grid → photos pop in". Set once, never reset (a later empty
    /// decrypt cache doesn't re-arm the cold-start spinner; a re-mount reuses the already-decrypted feed).
    @Published private(set) var hasRenderedFirstPhoto = false

    /// K37b (device retest #2) — THE unified initial-loading signal the Stream view binds to. It must be true
    /// for the ENTIRE window the Stream would otherwise show a black void on a fresh launch — from the very
    /// first frame (before `load()` has even returned entries) through the first tiles decrypting-and-painting.
    /// The retest #1 miss was covering only "entries loaded, not decrypted" (`!visible.isEmpty`), which LEFT
    /// UNCOVERED the earliest black window: the pre-entries stretch where clicks load fine (so `isColdStartLoading`
    /// never fires) but `load()` hasn't populated `entries` yet — `visible` is still empty, so the old
    /// `!visible.isEmpty` returned false and no spinner showed. Carl's "black then photos" IS that window.
    ///
    /// The single honest predicate: once the FIRST photo has painted, hand off to the grid forever; before that,
    /// on the live encrypted path, show the loading indicator UNLESS we have positively determined the surface
    /// is ready-but-empty (`loadedOnce` — `load()` finished — AND `visible` is empty ⇒ a genuinely-empty
    /// account: the entitlement-gate / heart-empty / normal empty state owns the surface, never a forever-spinner).
    /// So: not-yet-loaded ⇒ loading; loaded-with-photos-not-yet-painted ⇒ loading; loaded-and-empty ⇒ NOT loading.
    var showsInitialLoading: Bool {
        Self.showsInitialLoading(
            isColdStartLoading: isColdStartLoading,
            bytesEncrypted: bytesEncrypted,
            hasRenderedFirstPhoto: hasRenderedFirstPhoto,
            loadedOnce: loadedOnce,
            visibleIsEmpty: visible.isEmpty,
            // Retired-world is ALSO a terminal, non-painting resolution (the tile shows "no longer viewable"),
            // so it must dismiss the initial-loading cover exactly like a decrypt failure — otherwise a grid of
            // only pre-reset blobs would spin "Loading your Stream…" forever over honest tiles underneath.
            anyDisplayDecryptFailed: !displayDecryptFailed.isEmpty || !displayRetiredWorld.isEmpty)
    }

    /// The pure predicate behind `showsInitialLoading`, extracted so every exit can be unit-tested. The
    /// instance property owns no logic — it only reads the live inputs. This mapping has now been wrong
    /// twice on device (once leaving a black window uncovered, once leaving a spinner up forever), which
    /// is the argument for it being a pure function with a test per branch rather than prose in a getter.
    static func showsInitialLoading(
        isColdStartLoading: Bool,
        bytesEncrypted: Bool,
        hasRenderedFirstPhoto: Bool,
        loadedOnce: Bool,
        visibleIsEmpty: Bool,
        anyDisplayDecryptFailed: Bool
    ) -> Bool {
        if isColdStartLoading { return true }
        guard bytesEncrypted else { return false }            // mock / synthetic path paints instantly, no gap
        guard !hasRenderedFirstPhoto else { return false }    // first photo is up — hand off to the grid
        if loadedOnce && visibleIsEmpty { return false }      // ready-but-empty ⇒ normal empty state, not a spinner
        // A decrypt has RESOLVED — as a failure. The grid now has something honest to show ("Couldn't
        // decrypt — tap to retry"), so the cover has done its job and must get out of the way.
        //
        // Without this there is no exit for "loaded, entries present, every one FAILED": the two guards
        // above need a photo to paint (none ever will) and the clause above needs an EMPTY surface (it is
        // full). So it fell through to `return true` and the spinner ran forever — telling the user
        // "Loading your Stream..." about photos that had already permanently failed, while the one-up
        // view underneath showed the truth. Device-observed 2026-07-19 on a recipient whose blobs could
        // not be opened. The doc above always claimed "never a forever-spinner"; it covered only the
        // empty case, and this is the full-but-failed one.
        if anyDisplayDecryptFailed { return false }
        return true                                            // still loading, or loaded-not-yet-painted ⇒ cover the black
    }

    /// K37b (device retest #2) — emit one loading-state snapshot to the diagnostic so a device read can see,
    /// with timestamps, whether `showsInitialLoading` is true during the black window and what its inputs are.
    /// Called at every transition that can move the signal (load start, reload, first-photo render, view mount).
    func logLoadingState(_ reason: String) {
        StreamListDiagnostic.recordLoadingState(
            reason: reason,
            showsInitialLoading: showsInitialLoading,
            isColdStartLoading: isColdStartLoading,
            bytesEncrypted: bytesEncrypted,
            entriesCount: entries.count,
            visibleCount: visible.count,
            hasRenderedFirstPhoto: hasRenderedFirstPhoto)
    }

    init(api: StreamRelayApiClient, readState: ReadStateStore,
         photoSaver: PhotoSaving = PhotoLibrarySaver(),
         videoSaver: VideoSaving = PhotoLibrarySaver(),
         livePhotoSaver: LivePhotoSaving = PhotoLibrarySaver(),
         displayCache: StreamDisplayCacheStore? = nil,
         userState: StreamUserStateStore? = nil) {
        self.api = api
        self.readState = readState
        self.photoSaver = photoSaver
        self.videoSaver = videoSaver
        self.livePhotoSaver = livePhotoSaver
        self.displayCache = displayCache
        self.userState = userState
        // X71 — the protected on-disk video cache runs on the SAME live-encrypted path as the stills display
        // cache: created only when a display cache is present (the mock / preview VM passes none), so tests and
        // the mock path never touch the filesystem. Fail-soft nil when Application Support is unavailable.
        self.videoCache = displayCache != nil ? StreamVideoCacheStore.openDefault() : nil
        // Task C — seed the persisted filters BEFORE the publishers below could fire, so the first render
        // already shows the user's last direction / zoom / hidden-Click selection. Set the backing stored
        // properties directly (the `side` didSet would otherwise re-write the same value it just read).
        self.side = AppSettings.storedStreamSide()
        // Item 6: seed the CONTINUOUS scale from the persisted coarse level via the ladder bridge, so a
        // relaunch resumes near the saved granularity without persisting a raw float.
        self.zoomScale = StreamZoomScale.scale(forRung: AppSettings.storedStreamZoom().ladderRung)
        self.hiddenClicks = AppSettings.storedStreamHiddenClicks()
        // Heart Slice A — seed the persisted heart FILTER before the publisher could fire (set the backing
        // stored property directly so the `didSet` doesn't re-write the value it just read, mirroring `side`).
        self.heartFilterOn = AppSettings.storedStreamHeartFilter()
        self.showHiddenPhotos = AppSettings.storedStreamShowHiddenPhotos()
        self.unseenFilterOn = AppSettings.storedStreamUnseenFilter()
        // AF72 — seed the persisted grid-autoplay preference before the publisher could fire (set the backing stored
        // property directly so the `didSet` doesn't re-write the value it just read, mirroring `side` / `heartFilterOn`).
        self.autoplayEnabled = AppSettings.storedStreamAutoplay()
        // Re-derive the heatmap whenever a read flag flips.
        readState.objectWillChangePublisher
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // E2/E7/E10 — peek changes can arrive from many call sites (reload, select mode, hide toggle); observe
        // the id directly and sync the overlay flags on the same runloop tick (no deferred RunLoop.main assign).
        $peekedID
            .sink { [weak self] _ in self?.syncOverlayFlags() }
            .store(in: &cancellables)
        syncOverlayFlags()
        NotificationCenter.default.publisher(for: .streamPokeReceived)
            .compactMap { $0.object as? StreamPokePayload }
            .sink { [weak self] poke in
                Task { await self?.handleLivePoke(poke) }
            }
            .store(in: &cancellables)
        // Build the ViewTime sampler (Slice B) only where there's a durable USER-STATE store to flush into (the
        // live encrypted path). The flush ADDS the accumulated per-photo seconds to the §8.22 sidecars; after a
        // flush we re-read so the heatmap reflects the just-persisted attention. ON-DEVICE ONLY — the flush
        // target is the encrypted sidecar, never a server seam. Gating on `userState` (not `displayCache`) is
        // the §8.22 entailment: if the durable store is dead the mark can't persist, so AUTO-LOVE FROM DWELL
        // must also stop — we do not let the sampler fill a heart that can't be saved.
        if let userState {
            self.viewTimeSampler = ViewTimeSampler(
                areaShares: { [weak self] in
                    guard let self else { return [] }
                    // C13 — refresh the on-screen area shares LIVE from the grid's current visible cells FIRST, so
                    // this tick accrues to what is genuinely on screen right now, not a frozen scroll-settle
                    // snapshot. A no-op on the mock/test path (no grid attached), where `currentAreaShares` stays
                    // whatever `setVisibleBlocks` last set — so the sampler unit tests drive accrual exactly as before.
                    self.refreshOnScreenAreaSharesFromLiveGrid()
                    return self.effectiveAreaShares
                },
                flush: { [weak self] deltas in
                    // The flush runs on the main actor (the sampler is `@MainActor`); `addViewTime` is too.
                    // PERSIST ONLY — do NOT republish `viewTimes` here. At this point the disk already holds
                    // `deltas` but the sampler's accumulator has NOT yet been drained (the subtraction happens
                    // back in `flushNow` AFTER this closure returns), so a `refreshViewTimes()` here would read
                    // disk + accumulator = baseline + 2×deltas — a ~1 s transient double-count on the heatmap
                    // and the per-photo label (Item 1 must-fix). The sampler republishes via `onTick` AFTER it
                    // drains, which folds the corrected disk + drained-accumulator total.
                    for (id, secs) in deltas {
                        try userState.addViewTime(id, delta: secs, rootExpiresAt: self?.rootExpiry(for: id) ?? .distantFuture)
                    }
                },
                // LIVE REPAINT (Item 1): every ~1 Hz accruing tick re-merges the in-memory accumulator into
                // the published `viewTimes` so the Spine heatmap AND the per-photo ViewTime labels increment
                // live while you dwell — decoupled from the ~10 s disk flush (battery: no disk write here).
                onTick: { [weak self] in self?.refreshViewTimes() },
                onAccumulatingIDsChange: { [weak self] ids in
                    self?.viewTimeAccumulatingIDs = ids
                })
        }
    }

    /// K37 — bounded backoff schedule (seconds) for the cold-start retry below. Small and capped: this is a
    /// fallback for the rare case the readiness gap outlasts `myAccountID()`'s own 5s internal poll (see
    /// `SupabaseStreamRelayApiClient.myAccountID()`); it must never become an unbounded retry loop.
    private static let coldStartRetryDelaysNanos: [UInt64] = [500_000_000, 1_000_000_000, 2_000_000_000]

    func load() async {
        logLoadingState("load-start")
        clicks = (try? await api.subscribedClicks()) ?? []
        await reload()
        logLoadingState("load-after-first-reload")
        // K37 — COLD-START RETRY. The very first load can race the session / Click-world becoming ready (the
        // K27 diagnostic caught this on-device: the first reload ran with clickWorldCount=0 and every
        // per-Click call threw `StreamRelayError.notAMember`, yielding a PENDING empty — not a genuinely-empty
        // stream — that then sat blank until something unrelated triggered a later reload ~a minute on).
        // `subscribedClicks()` coming back empty on this FIRST load is the not-ready signal we can observe
        // directly (a real account with zero streaming Clicks is the one case this can't distinguish, but that
        // account also has nothing to show, so a few bounded retries cost nothing and self-correct once the
        // world populates). Retry up to a small capped number of times — never unbounded — re-running the
        // exact same load so a fresh launch never shows a blank/stale Stream.
        //
        // K37b — LOADING FLAG. While we're about to retry (clicks still empty AND nothing has rendered yet),
        // flip the spinner on so the view shows "loading" instead of the bare background during the retry
        // window. Guarded on `entries.isEmpty` too: if the FIRST `reload()` above already turned up entries
        // (clicks resolved fine, just genuinely had photos), there is nothing to retry and no spinner is shown.
        var attempt = 0
        while clicks.isEmpty, entries.isEmpty, attempt < Self.coldStartRetryDelaysNanos.count {
            isColdStartLoading = true
            try? await Task.sleep(nanoseconds: Self.coldStartRetryDelaysNanos[attempt])
            let before = clicks.count
            clicks = (try? await api.subscribedClicks()) ?? []
            attempt += 1
            StreamListDiagnostic.recordColdStartRetry(attempt: attempt, clickWorldCountBefore: before,
                                                      clickWorldCountAfter: clicks.count)
            await reload()
        }
        // CLEAR on both paths — success (entries or clicks landed) and final give-up (retries exhausted with
        // still nothing) — so the spinner never spins forever on a genuinely-empty account.
        isColdStartLoading = false
        loadedOnce = true
        logLoadingState("load-done")
    }

    /// PULL-TO-REFRESH (Item 3) — the same Stream pull a reload runs, driven by the feed's drag-down. Unlike
    /// the silent `reload()` (which `try?`-swallows a transient list failure during normal surface re-mounts),
    /// this surfaces a FAILED pull LOUDLY (a status flash — no silent swallow), because a deliberate
    /// pull-to-refresh that fetched nothing must tell the user, not look like a successful empty refresh. It
    /// re-resolves Clicks if they are missing (a prior failure) and then reloads the entry list + heatmap.
    /// Real-time push is the eventual replacement; this is the stop-gap manual pull (#508 follow-on).
    func refresh() async {
        do {
            if clicks.isEmpty { clicks = try await api.subscribedClicks() }
            // The list pull itself — fail loud if it throws (the deliberate-pull contract). `.both` fans into
            // the two concrete directions (the relay never takes `.both`).
            let raw = try await fetchDisplayEntries()
            entries = raw
            // Reuse the full reconcile / entitlement / heatmap-refresh path so a manual pull behaves exactly
            // like an automatic reload once the fetch succeeded.
            await reload()
            // AF5 — a DELIBERATE pull-to-refresh is one of the two re-evaluation points for the sticky unseen
            // set (the other is filter re-entry). Recompute over the freshly-loaded feed so photos worked through
            // since entry drop out and any new arrivals become the fresh sticky baseline. Runs AFTER `reload()`
            // so it snapshots the just-updated `entries`. Only while the filter is on.
            if unseenFilterOn { captureUnseenStickySet() }
            Haptics.tap()
        } catch {
            // FAIL-LOUD (no silent fallbacks): a deliberate pull that could not fetch tells the user.
            flash("Couldn't refresh — \(Self.describeDownloadError(error))")
            Haptics.cutTear()
        }
    }

    /// IDEMPOTENT entry for the view's `.task` (Task A). The FIRST mount runs the full `load()` (list +
    /// resolve Clicks). A LATER mount (returning to the Stream after leaving — the hoisted model is still
    /// alive) only `reload()`s the entry list, which NEVER touches `decryptedImages` / `displayDecrypting`,
    /// so the already-decrypted feed shows instantly with no re-fetch. Clicks are re-resolved too cheaply
    /// only if they're empty (a prior failure), never re-clearing a populated set.
    func loadIfNeeded() async {
        guard loadedOnce else { await load(); return }
        if clicks.isEmpty { clicks = (try? await api.subscribedClicks()) ?? [] }
        await reload()
    }

    /// Fetch the entries for the CURRENT display side. `.both` (item 5 — the merged feed) is a CLIENT display
    /// state only: it is NEVER passed to the relay (`listAllStreams` only knows `.inbound` / `.outbound`). For
    /// `.both` we fetch the two concrete directions separately and merge them, newest-first; each entry keeps its
    /// own concrete `StreamEntry.side` (so per-photo Retract stays outbound-only in the merged view).
    private func fetchDisplayEntries() async throws -> [StreamEntry] {
        switch side {
        case .inbound, .outbound:
            return try await api.listAllStreams(side: side)
        case .both:
            let inbound = try await api.listAllStreams(side: .inbound)
            let outbound = try await api.listAllStreams(side: .outbound)
            return (inbound + outbound).sorted { $0.uploadedAt > $1.uploadedAt }
        }
    }

    func reload() async {
        // AS5 — distinguish an OFFLINE / errored FIRST load from a genuinely-empty one. The established
        // re-mount path (`loadedOnce`) keeps its historic silent swallow (a transient list failure while
        // returning to the surface must not flip the empty↔offline state); but the FIRST load uses do/catch so a
        // throw is captured into `initialLoadFailed` — an empty grid then reads as "couldn't load", not
        // "nothing shared". Any success clears the flag.
        let raw: [StreamEntry]
        do {
            raw = try await fetchDisplayEntries()
            initialLoadFailed = false
        } catch {
            if !loadedOnce { initialLoadFailed = true }
            raw = []
        }
        entries = raw
        // AF95b — ADMIT ARRIVALS HERE, at the instant the feed changes, NOT at the tail. This is the single
        // funnel every arrival path flows through (`load`, `loadIfNeeded`, `refresh`, `handleLivePoke`,
        // `injectArrival` all reach the feed only via this line), and it is the only point at which a just-
        // published photo is guaranteed to still be fresh: from the very next await onwards the ~1 Hz ViewTime
        // sampler can flip it seen out from under us. See `admitUnseenArrivals`.
        admitUnseenArrivals()
        for id in Array(decryptedVideoURLs.keys) {
            guard let entry = raw.first(where: { $0.id == id }) else {
                discardVideo(id)
                continue
            }
            if decryptedVideoVersions[id] != entry.version {
                discardVideo(id)
            }
        }
        logLoadingState("reload-entries-set")
        // K27 INSTRUMENT — summarise this reload's aggregate shape (total, per-side split, oldest day, and the
        // Click-world fan-out size) so a device read can cross-check it against `StreamListDiagnostic`'s
        // per-Click lines (e.g. "reload saw 40 entries but the fan-out covered 6 Clicks" invites checking
        // which Click's per-Click line shows a swallowed error). Instrumentation only — no behaviour change.
        StreamListDiagnostic.recordReloadSummary(
            totalCount: entries.count,
            inboundCount: entries.filter { $0.side == .inbound }.count,
            outboundCount: entries.filter { $0.side == .outbound }.count,
            oldestUploadedAt: entries.map { $0.uploadedAt }.min(),
            clickWorldCount: clicks.count,
            clickWorldIDs: clicks.map { $0.id })
        // PEEK INVALIDATION (single-source-of-truth) — a receiver learns of a remote retract / expiry / re-blur
        // by the peeked blob vanishing from the freshly-listed live set. A peek is always raised on a photo in
        // the currently-shown `visible` (a select-OFF tap on a thumb), so the just-replaced `entries` IS the
        // authoritative live set for it. If the peeked id is no longer present, nil the peek: otherwise the
        // overlay (driven off `model.peekedID`) would sit over a vanished photo and the ViewTime sampler would
        // keep funnelling the whole eligible second to a dead id (effectiveAreaShares returns [share 1.0] for
        // it). The view observes `model.peekedID`, so nilling it here unmounts the overlay and accrual falls
        // back to the live layout.
        if let peeked = peekedID, !entries.contains(where: { $0.id == peeked }) {
            peekedID = nil
        }
        if side == .inbound || side == .both {
            // Surface the entitlement-gated count-only state when every Click came back gated. The merged feed
            // (`.both`) probes the inbound entitlement too — outbound (your own publishes) is never gated.
            let pages = await gatedProbe()
            entitlementGated = pages.gated
            waitingCount = pages.count
        } else {
            entitlementGated = false
            waitingCount = entries.count
        }
        // Reconcile local seen flags onto the in-memory entries (so the spine reads them).
        for i in entries.indices {
            entries[i].seen = readState.isSeen(entries[i].id)
            entries[i].downloaded = readState.isDownloaded(entries[i].id)
        }
        // RECEIVER-SIDE INVALIDATION (must-fix 1) — the PRIMARY retract/expiry path for a receiver. The
        // owner's `retract` is OUTBOUND-only; a receiver only learns of a retract / expiry / re-blur by a
        // blob vanishing from (or changing version in) the freshly-listed live set. So crypto-shred every
        // cached BlobID NOT in the just-listed live set, OR past its expiry, OR version-stale (must-fix 4).
        // Enumerate the CACHE vs the live set (NOT the wholesale-replaced in-memory `entries`, which would
        // miss a blob never listed this session). A failed shred is logged loudly (must-fix 2) and retried
        // on the next reload — never reported as a successful drop.
        if displayCache != nil || userState != nil {
            // Both stores hold entries from BOTH directions (your own OUTBOUND publishes AND the INBOUND receive
            // feed). The absent-shred treats anything NOT in the live set as retracted, so it MUST reconcile
            // against the COMPLETE live set across BOTH sides. listStream returns the whole live window per side
            // (no paging), so two listings are the complete set. CRUCIALLY: only absent-shred against a
            // TRUSTWORTHY live set — BOTH listings succeeded AND the combined set is NON-EMPTY. An empty (or nil)
            // set is an INCOMPLETE/not-yet-loaded view, so pass `nil` (launch-style: expiry sweeps only, NO
            // absent-shred) — the same guard the user-state store needs so a cold-launch empty listing does not
            // erase every mark the viewer has ever made (§8.22).
            let inbound = try? await api.listAllStreams(side: .inbound)
            let outbound = try? await api.listAllStreams(side: .outbound)
            let allLive = (inbound ?? []) + (outbound ?? [])
            let trustworthy = inbound != nil && outbound != nil && !allLive.isEmpty
            let liveIDs: Set<BlobID>? = trustworthy ? Set(allLive.map { $0.id }) : nil
            if let displayCache {
                do {
                    if let liveIDs {
                        try displayCache.reconcile(
                            liveBlobIDs: liveIDs,
                            now: Date(),
                            liveVersions: Dictionary(allLive.map { ($0.id, $0.version) }, uniquingKeysWith: { a, _ in a }))
                    } else {
                        try displayCache.reconcile(liveBlobIDs: nil, now: Date())
                    }
                } catch {
                    Self.cacheLog.error("display-cache reconcile shred incomplete (retried next reload): \(String(describing: error), privacy: .public)")
                }
            }
            // §8.22 — the user-state store's OWN reconcile, run at the SAME trustworthy-listing site: shred a
            // mark only when its PUBLICATION is gone (absent from a trustworthy listing OR past its unfolded
            // root expiry), never for a merely-local display-copy drop. Same nil-on-untrusted guard.
            if let userState {
                do { try userState.reconcile(livePublicationIDs: liveIDs, now: Date()) }
                catch { Self.cacheLog.error("user-state reconcile shred incomplete (retried next reload): \(String(describing: error), privacy: .public)") }
            }
        }
        // Refresh the on-device ViewTime heatmap source after the cache settled (ADR-0022 Slice B/D). Reads
        // the persisted per-photo seconds (plus any live, not-yet-flushed accumulator) so the Spine's
        // black-to-blue attention map reflects the latest attention. ON-DEVICE ONLY.
        refreshViewTimes()
        // Refresh the on-device heart state too (Heart Slice A) — the explicit-favourite tri-state from the
        // SAME encrypted sidecars, so the per-photo heart + the heart filter reflect the persisted choices.
        refreshFavourites()
        refreshHiddenPhotos()
        // Refresh the on-device DISPLAY ASPECTS too (true-aspect crop-relax) — the per-photo width/height from
        // the SAME encrypted sidecars, so the masonry (<=2 cols) paints true-aspect on the FIRST frame after a
        // relaunch (a cached photo's aspect is known before its first decrypt). ON-DEVICE ONLY.
        refreshDisplayAspects()
        if let priority = priorityDisplayBlobID {
            ensureDecryptedForDisplay(priority, priority: .userInitiated)
            priorityDisplayBlobID = nil
        }
        // AF95 — GROW (union) the sticky unseen set with whatever is currently unseen after this reload. This is
        // the return-to-Stream and live-poke path (`handleLivePoke` → `reload`), so a photo published AFTER the
        // filter was entered is admitted while it is still unseen and then STAYS put once ViewTime marks it seen,
        // until an explicit pull-to-refresh (`refresh` still fully REPLACES the baseline). Runs after the seen
        // flags / ViewTimes were refreshed above so `isUnseen` reads the just-settled state. No-op unless the
        // filter is on and a real snapshot already exists (fail-closed nil contract preserved).
        growUnseenStickySet()
    }

    /// FULL-FEED WARMING (Stream-speed): decrypt + cache EVERY listed entry (bounded by the limiter, at
    /// `.utility` priority) so the WHOLE feed — not just the rows scrolled past — lands on disk, and the next
    /// cold relaunch renders entirely from cache with no network. Cache-first + de-duped, so an
    /// already-cached entry is cheap (a read, no fetch); the first open warms everything, later opens hit.
    /// Called by the view AFTER the feed is shown (NOT from `reload`, so the visible rows render first at
    /// `.userInitiated` and the per-scroll prefetch window stays observable). Server-side thumbnails (part c)
    /// are the scalable replacement for very large feeds; this warms the full current side for now.
    ///
    /// INCREMENTAL (ADR-0021 Slice 1 — smart pocket persistence): with the cache now keeping photos for their
    /// full relay life, a re-open only warms the NEW delta. Skip any entry the on-disk cache already holds at
    /// a MATCHING version via the cheap `has(_:version:)` probe (no shred, no recency mutation) — so warming
    /// the whole feed every open doesn't re-decrypt photos already on disk. A version-changed entry (a re-blur
    /// supersede) is NOT skipped: its stored version no longer matches, so it re-warms. Bounded / `.utility` /
    /// de-duped exactly as before (`ensureDecryptedForDisplay` keeps the per-blob de-dupe).
    func warmEntireFeed() {
        for e in entries {
            if let displayCache, displayCache.has(e.id, version: e.version) { continue }
            ensureDecryptedForDisplay(e.id, priority: .utility)
        }
        // TAIL trim (ADR-0021 Slice 1): a cold start over-cap trims before warming continues. LOUD on a failed
        // shred (must-fix 2) — match the reconcile log pattern; never `try?`-swallowed silently.
        if let displayCache {
            do { try displayCache.enforceSizeCap() }
            catch { Self.cacheLog.error("warmEntireFeed: display-cache size-cap shred incomplete (retried next pass): \(String(describing: error), privacy: .public)") }
        }
    }

    #if DEBUG
    /// DEV-ONLY (true-aspect crop-relax sim harness): seed every visible mock entry with a real, MIXED
    /// portrait/landscape decrypted image + its recorded display aspect, so the camera-less simulator can
    /// VISUALLY verify the masonry crop-relax (the mock relay otherwise renders aspect-less placeholders, so
    /// there'd be nothing varied to lay out). Alternates portrait (3:4) and landscape (3:2) by index. This is a
    /// PURE on-device render seed — it touches no relay, no Supabase, no persistence; it only fills the
    /// in-memory `decryptedImages` + publishes `displayAspects`, exactly what a real decrypt would. Never
    /// compiled into a release build (`#if DEBUG`) and only ever called by `StreamViewHosting` under the
    /// `-StreamingUIGridAspectSeed` launch arg.
    func seedMixedAspectImagesForSim() {
        // The newest entries are clustered into one tight bucket by the mock relay (under the same launch arg),
        // so at a fine (rung-1) granularity they form ONE multi-photo masonry section — the 2-up stagger is
        // visible there. Here we only fill the in-memory render state (images + aspects) for every entry.
        var images: [BlobID: UIImage] = decryptedImages
        var aspects: [BlobID: Double] = displayAspects
        // Companion seed for the 1-up provenance info pill: a representative in-file stamp per entry so the
        // camera-less sim can VISUALLY verify the pill (collapsed "ⓘ" -> expanded "Taken by …"). Pure on-device
        // render seed — no relay, no persistence, DEBUG-only — exactly what a real decrypt's `ProvenanceReader`
        // read would populate. The photographer email is an obvious sim value.
        var stamps: [BlobID: ProvenanceStamp] = provenanceStamps
        for (i, entry) in entries.enumerated() {
            // Alternate shapes so the masonry visibly staggers: portrait 3:4 (w/h 0.75), landscape 3:2 (1.5),
            // plus a tall 9:16 (0.5625) and a wide 16:9 (1.7778) in the rotation for variety.
            let shapes: [(w: Int, h: Int)] = [(120, 160), (180, 120), (90, 160), (160, 90)]
            let shape = shapes[i % shapes.count]
            if let img = Self.solidSimImage(w: shape.w, h: shape.h, seed: entry.renderSeed) {
                images[entry.id] = img
                aspects[entry.id] = Double(shape.w) / Double(shape.h)
            }
            stamps[entry.id] = ProvenanceStamp(
                mode: .capture, style: "mosaic.hex", clickIDs: [entry.clickID],
                kept: entry.faceCount, obscured: i % 3, timestamp: entry.uploadedAt,
                appVersion: Self.developAppVersion, removed: i % 2,
                photographerEmail: "photographer@greenfield.test")
        }
        decryptedImages = images
        displayAspects = aspects
        provenanceStamps = stamps
    }

    /// The provenance `appVersion` string for the sim-seeded stamp — the SAME `build · environment` format the
    /// real capture/import develop path stamps (`EncryptedPocketStore`). DEBUG-only: on the Download path the
    /// recipient now bakes the photographer's SEALED stamp verbatim and never re-derives an app version
    /// (ADR-0040 §2.4), so this helper survives solely to give the sim seed a realistic value for the info pill.
    private static var developAppVersion: String { "\(BuildInfo.number) · \(SupabaseConfig.environmentName)" }

    /// A flat-coloured `w` x `h` UIImage for the sim aspect seed — a distinct hue per `seed` so the staggered
    /// tiles are individually legible in a screenshot. DEBUG sim harness only.
    private static func solidSimImage(w: Int, h: Int, seed: Int) -> UIImage? {
        let size = CGSize(width: w, height: h)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let hue = CGFloat((seed * 37) % 360) / 360.0
            UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // A thin frame so adjacent tiles are distinguishable even when hues are close.
            UIColor.white.withAlphaComponent(0.5).setStroke()
            let path = UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
            path.lineWidth = 3
            path.stroke()
        }
    }
    #endif

    /// Logger for the display-cache fail-loud paths (must-fix 2 — a swallowed shred must still be VISIBLE).
    private static let cacheLog = Logger(subsystem: "camera.myclick", category: "stream-display-cache")

    private func gatedProbe() async -> (gated: Bool, count: Int) {
        var anyEntries = false
        var count = 0
        for c in clicks {
            if let page = try? await api.listStream(clickID: c.id, side: .inbound, cursor: nil) {
                if !page.entries.isEmpty { anyEntries = true }
                if page.entitlementGated { count += page.waitingCount }
            }
        }
        return (!anyEntries && count > 0, count)
    }

    // MARK: Display-filtered visible set (the pills + the active side)

    var visible: [StreamEntry] {
        displayFiltered(heart: heartFilterOn, unseen: unseenFilterOn, showHidden: showHiddenPhotos)
            .sorted { $0.uploadedAt > $1.uploadedAt }
    }

    /// The display-filter pipeline over the current side's loaded `entries`, PARAMETERISED by the three optional
    /// toggles so BOTH the live `visible` set and each filter chip's preview count (X50) read ONE definition —
    /// a chip's count can never disagree with the grid its filter produces. The always-on scope — the Click pills
    /// (`hiddenClicks`) and the transient Live-Activity arrivals filter — is applied UNCONDITIONALLY; only Heart /
    /// Unseen / Show Hidden vary. Unsorted (callers that need order sort; the counts don't).
    private func displayFiltered(heart: Bool, unseen: Bool, showHidden: Bool) -> [StreamEntry] {
        entries
            .filter { !hiddenClicks.contains($0.clickID) }
            .filter { showHidden || !isPhotoHidden($0.id) }
            // HEART FILTER (Heart Slice A)
            .filter { !heart || effectiveHearted($0.id) }
            // UNSEEN FILTER (notification accumulation #51) + AF5 STICKY MEMBERSHIP. A photo shows if it is
            // CURRENTLY unseen (so newly-arrived unseen photos always surface) OR it was in the sticky set
            // captured at filter entry / last refresh (so a photo you just saw or downloaded stays put instead
            // of vanishing under your finger). FAIL-CLOSED: a nil sticky set contributes `false`, collapsing this
            // to the prior `isUnseen`-only behaviour.
            .filter { !unseen || isUnseen($0.id) || (unseenStickySet?.contains($0.id) ?? false) }
            // TRANSIENT ARRIVALS FILTER (Live Activity Tap-to-View) — only the announced arrivals.
            .filter { arrivalsFilter?.contains($0.id) ?? true }
    }

    /// The shared "freshly unviewed" test. Seen now resolves the SAME WAY for every photo (R4 founder decision —
    /// the earlier C13 own-outbound accrual exemption is dropped):
    ///
    ///   • ANY side — an explicit VERDICT (love or hide) always resolves a photo as seen.
    ///   • ANY side — a DELIBERATE 1-up open records `readState.seen` (via `markSeen`, which `peek` now calls); that
    ///     is a deliberate re-view and marks the photo seen.
    ///   • ANY side — GENUINE grid-watching counts: any accrued ViewTime marks it seen (the sampler accrues from the
    ///     live on-screen set), for INBOUND and your OWN OUTBOUND publishes alike. Seen = ViewTime > 0.
    private func isFreshlyUnviewed(_ id: BlobID) -> Bool {
        if isPhotoHidden(id) || effectiveHearted(id) { return false }
        if readState.isSeen(id) { return false }
        return viewTimeSeconds(id) == 0     // Seen = ViewTime > 0, both inbound and own-outbound
    }

    /// Whether a photo counts as UNSEEN for the Unseen FILTER (see `isFreshlyUnviewed` for the exact rule).
    ///
    /// TWO populations count (AF17):
    ///   • INBOUND photos from others — the inbox of what someone else sent you, unseen until you GRID-WATCH (accrue
    ///     ViewTime on) / keep / hide / deliberately open them;
    ///   • your OWN OUTBOUND just-published photos — so "publish, then find them under the Unseen filter" works, on
    ///     the SAME rule as inbound (R4 — the earlier C13 own-outbound accrual exemption is dropped): a publish is
    ///     unseen until you grid-watch it (ViewTime > 0), deliberately re-view it (a 1-up open), or resolve it with
    ///     love / hide.
    ///
    /// This REVERSES the earlier AF5 "inbound-only" rule for the FILTER (publishing your own photo now DOES make it
    /// appear under the Unseen filter, until it is seen). The app-icon / peanut BADGE, however, stays INBOUND-ONLY —
    /// see `inboundUnseenCount` / `isInboundUnseen` — so you are never badged for your own publishes even though they
    /// surface under the filter. AF5 stickiness is unaffected (`captureUnseenStickySet` and `displayFiltered` both
    /// flow through this predicate).
    func isUnseen(_ id: BlobID) -> Bool {
        guard entries.contains(where: { $0.id == id }) else { return false }
        return isFreshlyUnviewed(id)
    }

    /// INBOUND-only unseen — the app-icon / peanut BADGE predicate. The badge counts ONLY what OTHERS sent you; an
    /// own outbound just-published photo is unseen for the FILTER (AF17) but must never badge you.
    private func isInboundUnseen(_ id: BlobID) -> Bool {
        guard let entry = entries.first(where: { $0.id == id }), entry.side == .inbound else { return false }
        return isFreshlyUnviewed(id)
    }

    /// All inbound unseen photos in the loaded feed (including under hidden Clicks). Drives Stream peanuts
    /// and the app-icon badge rollup — destination count, not the filtered visible set. INBOUND-ONLY by design
    /// (AF17): own outbound publishes appear under the Unseen FILTER but do not badge.
    var inboundUnseenCount: Int {
        entries.filter { isInboundUnseen($0.id) }.count
    }

    // MARK: Filter-chip preview counts (X50)
    //
    // Each Stream toolbar filter chip carries a badge PREVIEWING how many photos it would surface, so the user
    // knows what to expect BEFORE tapping. Every count runs through the SAME `displayFiltered` pipeline `visible`
    // uses, over the always-on scope (Click pills + arrivals), with ONLY that one filter engaged — so a chip's
    // number can never disagree with the grid its filter produces, AND each chip's number is stable regardless of
    // which OTHER toggles happen to be on. A zero count HIDES the badge (`PillNode` renders only when `> 0`).

    /// How many photos the HEART filter would surface: hearted photos in scope (hidden photos excluded, matching
    /// the default Show-Hidden-off view). Equals `visible.count` when Heart is the only optional toggle on.
    var heartFilterPreviewCount: Int {
        displayFiltered(heart: true, unseen: false, showHidden: false).count
    }

    /// How many photos the UNSEEN filter would surface: in-scope inbound unseen photos. FIX (X50): the chip badge
    /// previously read `inboundUnseenCount`, which counts unseen across ALL Clicks (its job is the app-icon /
    /// peanut rollup) and so OVER-COUNTED versus what the filter actually shows — the filter still honours the
    /// hidden-Click pills. This scoped count equals `visible.count` when Unseen is the only optional toggle on.
    var unseenFilterPreviewCount: Int {
        displayFiltered(heart: false, unseen: true, showHidden: false).count
    }

    /// How many photos the SHOW HIDDEN filter would surface: the in-scope HIDDEN photos it would reveal. Show
    /// Hidden REVEALS rather than narrows, so its preview is the count it ADDS (the hidden ones), which is exactly
    /// `visible`(showHidden on) − `visible`(showHidden off). Counted directly here (one pass) over the same
    /// always-on scope; a zero count hides the badge, so an unhidden feed shows no Show-Hidden badge.
    var showHiddenFilterPreviewCount: Int {
        entries
            .filter { !hiddenClicks.contains($0.clickID) }
            .filter { isPhotoHidden($0.id) }
            .filter { arrivalsFilter?.contains($0.id) ?? true }
            .count
    }

    /// DIRECTION-filter preview counts (AF6 badges). How many loaded feed entries each Direction L3 option —
    /// In / Out / Both — represents, so the Direction picker previews the split BEFORE the user picks one.
    /// Counts the already-listed `entries` by the SAME per-entry `side` predicate the reload summary uses
    /// (`$0.side == .inbound` / `.outbound`); `.both` is the whole loaded feed. On-device only, no fetch.
    ///
    /// SCOPE (honest): `entries` holds the CURRENTLY-LOADED side(s) — the fetch is side-scoped (`.both` fetches
    /// both, a single side fetches only that side). On the default `.both` feed — the home state where
    /// Filters → Direction is normally opened — all three counts are exact. When the feed is already narrowed to
    /// one side, `entries` holds only that side, so the opposite-direction and Both counts reflect just the
    /// loaded side until the user picks Both again (which re-fetches both). We never fetch here (no server call),
    /// matching the sibling Heart / Unseen / Show-Hidden preview counts which also read the loaded `entries`.
    func directionCount(_ dir: StreamSide) -> Int {
        switch dir {
        case .both:     return entries.count
        case .inbound:  return entries.filter { $0.side == .inbound }.count
        case .outbound: return entries.filter { $0.side == .outbound }.count
        }
    }

    /// PER-CLICK preview count (AF49 badges). How many loaded feed photos are attributed to one Click — the badge
    /// on that Click's tile in the Filters → Clicks grid, so the split across Clicks reads at a glance before the
    /// user toggles one off. `StreamEntry.clickID` IS the attribution (the single Click a photo was published
    /// under — the same field `displayFiltered`'s `hiddenClicks` scope filters on), so this is a straight count:
    /// nothing derived, nothing fetched.
    ///
    /// DELIBERATELY NOT `displayFiltered` (unlike the Heart / Unseen / Show-Hidden chips above): that pipeline
    /// applies `hiddenClicks` UNCONDITIONALLY, so a Click toggled OFF would badge 0 — hiding the very number the
    /// user needs to decide whether to switch it back on. This follows `directionCount` instead, which likewise
    /// counts each option's OWN split independent of the current pick, so the picker previews the split BEFORE
    /// picking. It inherits `directionCount`'s honest scope caveat too: `entries` holds the currently-LOADED
    /// side(s), so on a side-narrowed feed a Click's count reflects only that side until Both is picked again.
    func clickCount(_ id: ClickID) -> Int {
        entries.filter { $0.clickID == id }.count
    }

    /// Whether the heart filter is ON but NOTHING is effectively hearted in the *visible* feed — drives the
    /// honest empty state ("No hearts yet") instead of a blank grid. Uses the same click + hide filters as
    /// `visible` (minus the heart filter) so hearted-but-hidden photos with showHidden off count as empty.
    var heartFilterEmpty: Bool {
        guard heartFilterOn else { return false }
        let preHeartFilter = entries
            .filter { !hiddenClicks.contains($0.clickID) }
            .filter { showHiddenPhotos || !isPhotoHidden($0.id) }
        return !preHeartFilter.contains { effectiveHearted($0.id) }
    }

    /// X20 — count of ON toggles among Heart + Unseen + Show Hidden (max 3).
    var activeFilterToggleCount: Int {
        var n = 0
        if heartFilterOn { n += 1 }
        if unseenFilterOn { n += 1 }
        if showHiddenPhotos { n += 1 }
        return min(n, 3)
    }

    /// X20 — excluded Click count (Clicks L2 constrained badge).
    var excludedClickCount: Int {
        guard !clicks.isEmpty else { return 0 }
        return clicks.filter { hiddenClicks.contains($0.id) }.count
    }

    /// X20 — any Filters or Clicks constraint live (Tools capsule Filtered tag).
    var streamViewConstrained: Bool {
        activeFilterToggleCount > 0 || excludedClickCount > 0
    }

    /// X20 Option D — constraints hide all photos, but this is NOT the Heart-only empty (kept separate).
    var constraintFilterEmpty: Bool {
        guard visible.isEmpty, !entries.isEmpty, streamViewConstrained else { return false }
        // Heart-only empty keeps existing "No hearts yet".
        if heartFilterEmpty && activeFilterToggleCount == 1 && heartFilterOn && excludedClickCount == 0 {
            return false
        }
        return true
    }

    /// AS5 — the surface is loaded, un-gated, and truly holds nothing (no photos have ever been shared your
    /// way) AND the load actually SUCCEEDED (not an offline/error empty — that is `genuinelyOffline`). Drives
    /// the narrative "nothing shared with you yet" empty state. `loadedOnce` distinguishes "still loading" from
    /// "loaded and empty"; `!initialLoadFailed` keeps an offline first load out of this state.
    var genuinelyEmpty: Bool {
        Self.genuinelyEmpty(loadedOnce: loadedOnce, entriesEmpty: entries.isEmpty,
                            entitlementGated: entitlementGated, initialLoadFailed: initialLoadFailed)
    }

    /// AS5 — loaded and empty, but because the FIRST fetch FAILED (offline / list error), not because nothing
    /// was shared. Drives the offline empty state (distinct copy + pull-to-refresh), never the narrative one.
    var genuinelyOffline: Bool {
        Self.genuinelyOffline(loadedOnce: loadedOnce, entriesEmpty: entries.isEmpty,
                             entitlementGated: entitlementGated, initialLoadFailed: initialLoadFailed)
    }

    /// AS5 — the pure predicate behind `genuinelyEmpty`, extracted (like `showsInitialLoading`) so every input
    /// combination is unit-testable with no model, no relay, no async. Genuinely empty is: the load FINISHED
    /// (`loadedOnce` — not still loading), the feed is empty, the surface is NOT entitlement-gated, AND the
    /// initial load did NOT fail (an offline/errored empty is `genuinelyOffline`, not this). Dropping the
    /// `!initialLoadFailed` term would let an offline first load masquerade as "nothing shared" — the exact
    /// dishonesty AS5 exists to prevent, and what the paired test pins.
    static func genuinelyEmpty(loadedOnce: Bool, entriesEmpty: Bool,
                               entitlementGated: Bool, initialLoadFailed: Bool) -> Bool {
        loadedOnce && entriesEmpty && !entitlementGated && !initialLoadFailed
    }

    /// AS5 — the pure predicate behind `genuinelyOffline`: loaded, empty, un-gated, but the first fetch FAILED.
    /// The offline twin of `genuinelyEmpty` — exactly one of the two can be true for a given input.
    static func genuinelyOffline(loadedOnce: Bool, entriesEmpty: Bool,
                                 entitlementGated: Bool, initialLoadFailed: Bool) -> Bool {
        loadedOnce && entriesEmpty && !entitlementGated && initialLoadFailed
    }

    /// Plain-English cause line for the constraint empty state (X20 Option D).
    var constraintEmptySummary: String {
        let filters = activeFilterToggleCount
        let hidden = excludedClickCount
        switch (filters, hidden) {
        case (0, 1): return "1 hidden Click"
        case (0, let h) where h > 1: return "\(h) hidden Clicks"
        case (1, 0) where unseenFilterOn: return "Nothing unseen"
        case (1, 0) where showHiddenPhotos: return "Nothing matches Show Hidden"
        case (1, 0): return "1 filter is hiding photos"
        case (let f, 0) where f > 1: return "\(f) filters are hiding photos"
        case (let f, let h) where f > 0 && h > 0:
            let fWord = f == 1 ? "1 filter" : "\(f) filters"
            let hWord = h == 1 ? "1 hidden Click" : "\(h) hidden Clicks"
            return "\(fWord) and \(hWord)"
        default: return "Filters are hiding photos"
        }
    }

    /// Reset all Stream display constraints (X20 Show everything).
    func clearAllStreamConstraints() {
        heartFilterOn = false
        unseenFilterOn = false
        showHiddenPhotos = false
        for click in clicks where hiddenClicks.contains(click.id) {
            toggleHidden(click.id)
        }
    }

    /// AF23 — reset EVERY active Stream filter to its default, driven by the "Clear all filters" control at
    /// the top-left of the Filters L2 menu: the display-filter toggles (Heart / Unseen / Show Hidden), the
    /// per-Click display filters (`hiddenClicks`), AND Direction (`side` → `.both`, the merged feed).
    /// DISTINCT from `clearAllStreamConstraints` (the empty-state "Show everything"), which deliberately
    /// leaves Direction untouched; here Direction is part of "all filters" and is reset too.
    func clearAllFilters() {
        heartFilterOn = false
        unseenFilterOn = false
        showHiddenPhotos = false
        if !hiddenClicks.isEmpty {
            hiddenClicks = []
            AppSettings.storeStreamHiddenClicks(hiddenClicks)   // hiddenClicks has no didSet — persist here.
        }
        side = .both   // Direction back to the merged feed (its didSet reloads only if it actually changed).
    }

    var unseenVisibleCount: Int { visible.filter { isUnseen($0.id) }.count }

    /// "All caught up here — N more under hidden Clicks" honesty (data-model §9.2 / streaming §15.3).
    var hiddenUnseenCount: Int {
        entries.filter { hiddenClicks.contains($0.clickID) && isUnseen($0.id) }.count
    }

    // MARK: Filters / selection / seen

    func toggleHidden(_ click: ClickID) {
        if hiddenClicks.contains(click) { hiddenClicks.remove(click) } else { hiddenClicks.insert(click) }
        AppSettings.storeStreamHiddenClicks(hiddenClicks)   // Task C — persist the display filter
    }

    func isHidden(_ click: ClickID) -> Bool { hiddenClicks.contains(click) }

    /// SINGLE-SELECT a photo — the select-OFF single tap. TOGGLES: a tap on an unselected photo lights its border,
    /// a tap on the already-lit one clears the selection. The lit border means "last TAPPED"; opening the 1-up is
    /// the DOUBLE tap's job (`peek`), never this verb's.
    ///
    /// COHERENCE (the `selectMode` didSet's twin): the grid selection never moves while the 1-up is up. `peek()`
    /// owns `selectedID` for as long as it is open — it force-sets the id directly, bypassing this guard — so a tap
    /// arriving mid-peek must not clear the very photo the 1-up is showing. That guard is also what makes a double
    /// tap resolve correctly when UIKit delivers the double-tap action BEFORE tap-2's single-tap action: tap-2's
    /// toggle bails here. `silent` covers the opposite delivery order — see the Coordinator's `routeSingleTap`.
    func select(_ id: BlobID, silent: Bool = false) {
        guard peekedID == nil else { return }
        selectedID = (selectedID == id) ? nil : id
        if !silent { Haptics.tap() }
    }

    // MARK: Direction cycle (item 5 — the tri-state button)

    /// Advance the direction button one step in its `Both -> In -> Out -> Both` cycle (item 5). Clears the
    /// single selection (the selected photo may no longer be visible on the new side) and reloads via the
    /// `side` didSet. Pure cycle order lives on `StreamSide.nextInCycle`.
    func cycleSide() {
        side = side.nextInCycle
        selectedID = nil
        // COHERENCE (polish b): changing direction drops any open peek — the peeked photo may not even be on the
        // new side, so a lingering overlay over a photo the new side filters out is incoherent. The reload the
        // `side` didSet kicks would catch a now-absent peek anyway, but nil it eagerly so the overlay drops at the
        // tap, not a reload tick later.
        peekedID = nil
        // COHERENCE (same reason): also clear the MULTI-SELECTION set. Its members may not be on the new side, so
        // a populated selection you can no longer see is incoherent — matching the eager drop-peek / clear-
        // selectedID above. The `selectMode` toggle stays on; only the picked set resets.
        selection.removeAll()
    }

    // MARK: Multi-selection (item 5 — batch select)

    /// Toggle SELECT MODE (item 5 — the toolbar toggle). The `selectMode` didSet clears the multi-selection when
    /// it turns off.
    func setSelectMode(_ on: Bool) { selectMode = on }

    /// Toggle one photo's membership in the multi-selection set (item 5). The select-ON single-tap path.
    /// Selecting alone does not clear unseen — that requires ViewTime, hide, or love.
    func toggleSelection(_ id: BlobID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        Haptics.tap()
    }

    func isSelected(_ id: BlobID) -> Bool { selection.contains(id) }

    /// Clear the whole multi-selection (after a batch action fires, or on an explicit clear).
    func clearSelection() { selection.removeAll() }

    // MARK: Paint multi-select (the Apple-Photos drag-to-select sweep)
    //
    // In select mode, dragging a finger across the grid paints selection onto every cell the finger crosses. The
    // START cell sets the whole sweep's polarity: begin on an UNSELECTED photo ⇒ the sweep SELECTS each cell it
    // touches; begin on an already-SELECTED photo ⇒ the sweep DESELECTS. The view hit-tests the cell under the
    // finger on every drag tick and calls `applyPaint` with the held mode; the pure mode-from-start-cell rule and
    // the per-cell apply both live here so they are unit-testable away from the gesture.

    /// The polarity of a paint sweep — decided once from the START cell and held for the whole gesture.
    enum PaintMode { case selecting, deselecting }

    /// Decide the sweep polarity from the cell the drag BEGAN on: an already-selected start cell DESELECTS, an
    /// unselected start cell SELECTS. Pure (no mutation) so the start-cell rule is unit-testable.
    func paintMode(startedOn id: BlobID) -> PaintMode {
        selection.contains(id) ? .deselecting : .selecting
    }

    /// Apply a paint sweep's polarity to ONE cell the finger is over. Idempotent — a no-op when the cell is
    /// already in the target state (so re-crossing a cell mid-sweep neither thrashes the set nor re-buzzes).
    /// Returns true ONLY when the membership actually changed, so the view can fire a light haptic per newly
    /// painted cell (not on every drag tick). Selecting alone does not clear unseen.
    @discardableResult
    func applyPaint(to id: BlobID, mode: PaintMode) -> Bool {
        switch mode {
        case .selecting:
            guard !selection.contains(id) else { return false }
            selection.insert(id)
            return true
        case .deselecting:
            guard selection.contains(id) else { return false }
            selection.remove(id)
            return true
        }
    }

    // MARK: Peek (item 4)

    /// PEEK a photo (item 4 — the select-OFF single tap). Pops it to feed-size over the hazy grid, decrypts it
    /// for display, and accrues ViewTime to it EXCLUSIVELY while peeking. Unseen clears when ViewTime accrues
    /// (or on hide/love) — peek alone does not flip a binary seen flag. Does NOT touch the multi-selection or
    /// the zoom scale (so a tap-out lands back on the same zoomed-out grid).
    func peek(_ id: BlobID) {
        peekedID = id
        selectedID = id          // keep the card's one-photo target + the focus anchor in step with the peek
        // C13 — a 1-up open is a DELIBERATE re-view: record it as seen. This is the event that finally clears an own
        // just-published photo out of Unseen (it is exempt from passive grid accrual until you deliberately look at
        // it). Idempotent + local; for inbound it is redundant with the ViewTime the peek then funnels 100% to it.
        markSeen(id)
        ensureDecryptedForDisplay(id)
        Haptics.navTap()
        syncOverlayFlags()
    }

    /// Tap-out of peek (item 4) — back to the zoomed-out grid at the SAME zoom level (untouched here).
    func endPeek() {
        peekedID = nil
        syncOverlayFlags()
    }

    /// Swap the peeked photo to its neighbour while staying in peek (item 4 — swipe up/down flips through the
    /// grid). `direction` walks the live `visible` order (newest-first); a nil neighbour (an end) leaves the
    /// peek where it is. Returns true if it moved.
    @discardableResult
    func peekNeighbour(_ direction: FocusBrowse.BrowseDirection) -> Bool {
        guard let current = peekedID else { return false }
        let order = visible.map(\.id)
        guard let next = FocusBrowse.neighbour(of: current, in: order, direction: direction) else { return false }
        peek(next)
        return true
    }

    /// Mark a photo seen — the dwell rule (≥50% in viewport for ~400ms) or an open. Idempotent, local.
    func markSeen(_ id: BlobID) {
        readState.markSeen(id)
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].seen = true }
    }

    func selectedEntry() -> StreamEntry? { entries.first { $0.id == selectedID } }

    /// Resolve a Click's display name from the locally-held roster (same as `PublishViewModel.name`),
    /// not from the relay — the relay never sees a name (it is group-key-sealed roster state).
    func clickName(_ id: ClickID) -> String { clicks.first { $0.id == id }?.name ?? "Click" }

    // MARK: Zoom — the CONTINUOUS scale + the friendly-unit ladder (Item 6)

    /// The nearest integer ladder step for the current continuous scale — used ONLY for the two places that must
    /// land on a whole step: the persisted-default bridge (`StreamZoom.nearestLevel(forRung:)`, so a relaunch
    /// resumes near the resting size) and the deliberate integer jumps `setRung` / `stepZoom`. NOT a user-visible
    /// "zoom level" anymore: the size axis is the CONTINUOUS `visibleRungPosition` (truly-continuous zoom,
    /// 2026-06-30 — the card zoom segment + the discrete size-word readout were removed). Nothing renders off this.
    var visibleRung: Int { StreamZoomScale.visibleRung(forScale: zoomScale) }

    /// The CONTINUOUS rung POSITION for the current scale (Item 3 — the single size axis). Unlike `visibleRung`
    /// (which rounds to a whole rung for the time-grouping), this is the smooth Double position the PHOTO SIZE
    /// rides: the rendered `ClusterBlock` cell, its column count, and the spine's pre-measure height estimate all
    /// read THIS so the photos grow / shrink continuously across the whole pinch with no per-rung size cliff,
    /// while the grouping period coarsens at the rung the same axis snaps to. Big photos (low position, toward
    /// the Feed floor) ⇄ fine minute buckets; small photos (high position) ⇄ coarse hour/day/week buckets —
    /// size and grouping move together off this one value.
    var visibleRungPosition: CGFloat { StreamZoomScale.rungPosition(forScale: zoomScale) }

    /// True when the continuous size axis is sitting in the Feed-floor zone (1-up big photos) rather than the
    /// wrapped grid. Keyed DIRECTLY off the CONTINUOUS `visibleRungPosition` (truly-continuous zoom, 2026-06-30) —
    /// the feed zone is `position < 1` (`StreamLayoutEstimate`'s own boundary: the 1-up feed-approach segment), so
    /// this is the structural feed-vs-grid selector with NO discrete-rung rounding in the path. The threshold is
    /// the midpoint of the feed-approach zone (`< 0.5`) so the feed↔grid flip happens cleanly mid-pinch, matching
    /// the previous `visibleRung == 0` behaviour byte-for-byte (rung 0 ⇔ position rounds to 0 ⇔ position < 0.5)
    /// while no longer routing through the rounded rung. Drives the section shape (`clusters()` vs `model.visible`)
    /// and the cell chrome (1-up vs thumb).
    var isFeedLevel: Bool { visibleRungPosition < 0.5 }

    /// LIVE pinch (Item 6) — apply a `MagnificationGesture` factor continuously to the scale. The granularity
    /// auto-follows via `visibleRung`. No animation here: the scale tracks the finger; the feed/spine recompute
    /// reactively. NO zoom haptic fires (Carl, 2026-06-30: no buzz on a pinch) and NO status flash mid-gesture
    /// (that would be jumpy UI on a fast pinch); the label + persistence land on `settleZoomToNearestRung` at
    /// lift-off. Returns nothing — `@Published zoomScale` drives the views.
    func applyPinch(factor: CGFloat) {
        zoomScale = StreamZoomScale.applyPinch(base: zoomScale, factor: factor)
        // NO zoom haptic: Carl asked for no buzz on a pinch (2026-06-30). The per-rung-crossing detent click is
        // removed here, so a pinch never buzzes on either grid. The Feed<->Focus GATE crossing
        // (`Haptics.boundaryGate()` in StreamView) is a DIFFERENT, wanted signal and is untouched.
    }

    /// Gesture-start anchored grid pinch. `baseScale` is sampled once at finger-down; `magnification` is the
    /// recognizer's cumulative value. This keeps zoom proportional to finger distance rather than to the number of
    /// gesture frames the hot device happened to deliver.
    func applyCumulativePinch(baseScale: CGFloat, magnification: CGFloat) {
        zoomScale = StreamZoomScale.applyCumulativePinch(base: baseScale, magnification: magnification)
    }

    // NOTE (F10, 2026-07-03): there is deliberately NO settle that re-applies the `.onEnded` magnification.
    // `settleCumulativePinch(baseScale:magnification:feedWidth:)` did that and was removed: the ended value
    // includes the fingers' lift-off roll (~2–7% of travel), which exceeds the ~4%-wide 3-column band, so a
    // held 3-column release kept kicking into 4. Release is SCREEN TRUTH — the last `.onChanged` tick already
    // wrote the scale the user is looking at; lift-off calls `settleZoomNoSnap` only (persist + flash).

    /// Clamp/set during a live grid pinch without snapping to a rung. Used for the guarded Feed-floor hard stop.
    func setZoomScaleDuringPinch(_ scale: CGFloat) {
        zoomScale = StreamZoomScale.clampScale(scale)
    }

    func beginGridPinch() {
        guard !gridPinchActive else { return }
        gridPinchActive = true
    }

    func endGridPinch() {
        guard gridPinchActive else { return }
        gridPinchActive = false
    }

    /// Settle the scale onto the NEAREST rung when a pinch ends (Item 6) — a gentle animated snap so the feed
    /// rests exactly on a friendly unit, never between two — and persist the nearest coarse level + flash the
    /// resting granularity (once, at lift-off, not mid-gesture). Always persists/flashes even if the scale was
    /// already exactly on a rung (so a pinch that lands cleanly still records + announces where it rested).
    func settleZoomToNearestRung() {
        let rung = visibleRung
        let target = StreamZoomScale.scale(forRung: rung)
        if abs(target - zoomScale) > 0.0001 {
            withAnimation(.easeInOut(duration: 0.18)) { zoomScale = target }
        }
        AppSettings.storeStreamZoom(StreamZoom.nearestLevel(forRung: rung))   // Task C — persist the granularity
        // AS7 — the legacy eager-path snap rests on a whole rung (a coarse size); forget any exact pinch column
        // count so the width-aware seed resumes from this coarse rung, not a stale finer count.
        AppSettings.clearStreamColumns()
        // HONEST size readout, not a fake bucket-duration (continuous zoom + gap clustering 2026-06-30): the rung
        // is a SIZE, and grouping is gap-based, so "Grouped by 10m" would lie. (This is the eager-path settle.)
        flash(rung == 0 ? "Feed — the actual photos" : "\(BucketLadder.sizeLabel(forRung: rung)) photos")
    }

    /// CONTINUOUS-ZOOM settle (Carl 2026-06-30 — kill the snap). Unlike `settleZoomToNearestRung`, this leaves
    /// `zoomScale` EXACTLY where the pinch left it — no animation back to an integer rung, so the photos stay the
    /// size your fingers left them ("they collapse on release" was the snap; this removes it). It still persists
    /// the nearest coarse level (so a relaunch resumes near the resting size) and flashes an HONEST readout for a
    /// continuous size axis — the column count, NOT a fake bucket-duration (the old "Grouped by 10m" was
    /// misleading once buckets are gap-based, not clock windows). The NEW grid path calls this on pinch lift-off.
    func settleZoomNoSnap(feedWidth: CGFloat) {
        // Persist the nearest coarse level so a relaunch resumes near the resting size (a coarse bridge value —
        // the live scale itself stays continuous and is not persisted as a raw float, per the Item-6 design).
        AppSettings.storeStreamZoom(StreamZoom.nearestLevel(forRung: visibleRung))
        // AS7 — persist the EXACT column count the grid rests on (the pinch's true density) so a relaunch resumes
        // at exactly this many photos across, not merely the nearest coarse bucket. This is the ACTIVE persist
        // path (the grid pinch lift-off); the seed prefers this exact count over the coarse `storeStreamZoom`.
        AppSettings.storeStreamColumns(renderedColumns(feedWidth: feedWidth))
        flash(zoomReadout(feedWidth: feedWidth))
    }

    /// The HONEST continuous-zoom readout (Carl 2026-06-30) — describes the SIZE axis truthfully, never a fake
    /// bucket-duration. At the Feed floor it is the photos themselves; zoomed it is the live column count (how
    /// many photos sit across a row at the current size). A column count is a true property of the continuous
    /// size; a "10m" duration was a vestige of the removed fixed time-windows.
    func zoomReadout(feedWidth: CGFloat) -> String {
        if isFeedLevel { return "Feed — the actual photos" }
        let cols = renderedColumns(feedWidth: feedWidth)
        return cols <= 1 ? "1 across" : "\(cols) across"
    }

    /// The column count the zoom readout reports (#607 — the readout must describe the rendered grid, not a
    /// formula the renderer doesn't use). Reads the flow-in layout's OWN wrap rule, so the pill cannot report a
    /// number the rows don't show. This is AF59's rule ("anything that partitions the RENDERED ROWS must read
    /// `itemsPerRow`, not `columns`") applied to the readout — the last reader that was still violating it.
    ///
    /// AF66 — WHY IT WAS REPOINTED (the note that stood here was wrong, and its wrongness is why the bug
    /// survived). It modelled the PRE-X59 layout: `max(3, round(continuousColumns))` for the old justified square
    /// zone, the raw floor for the old <=2-column masonry. X59 deleted both blocks for one flow-in that wraps at
    /// `itemsPerRow`, and the note then framed the leftover divergence as MID-PINCH-ONLY — i.e. as invisible, and
    /// so not worth repointing. It was neither. The mid-pinch overshoot is never DISPLAYED: `endPinch` snaps to a
    /// whole column before it settles, and `settleZoom` → `settleZoomNoSnap` → `flash(zoomReadout(...))` is the
    /// only path that ever prints "N across" (there is no mid-pinch flash, by design). The readout was wrong AT
    /// REST, on a settled whole-column grid — the one state it is actually read in.
    ///
    /// The at-rest bug was a float-floor error. `rungPosition(forColumns:)` → scale → `rungPosition(forScale:)`
    /// round-trips a whole-column stop a hair BELOW the integer (`continuousColumns` == 1.9999999999999998 at a
    /// 2-across rest), so `floor` dropped to k-1 — and the old `guard floorCols >= 3 else { return floorCols }`
    /// handed that raw floor straight out for exactly the k=2 / k=3 stops. k>=4 was accidentally rescued by the
    /// `round()` in the other branch, which is how it hid. It was WIDTH-DEPENDENT, which is how it survived a
    /// device check: a 373pt feed (iPhone 15/16) read "2" at its 3-across stop and a 370pt feed (iPhone 14) read
    /// "1" at its 2-across stop, while a 382pt feed (iPhone 16/17 Pro — the dev rig) is clean at EVERY stop.
    /// `itemsPerRow` is robust where `columns` is a knife edge: its `ceil((feedWidth - 0.5) / pitch)` sits ~1.5%
    /// below k at a stop, so it absorbs the very error the `floor` tripped on. Pinned by the stop sweep in
    /// `StreamViewModelViewTimeTests` — readout == itemsPerRow == the snapped k, at every stop, at four widths.
    func renderedColumns(feedWidth: CGFloat) -> Int {
        StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: visibleRungPosition)
    }

    // MARK: - AS7 — first-run 2-across default + exact-column-count seed

    /// AS7 — has the width-aware zoom seed run yet this model's lifetime? The persisted EXACT column count can
    /// only be converted to a continuous scale once the real feed width is known (the grid's first layout), so
    /// the seed is deferred there; this guards it to run ONCE — a surface re-mount must not re-seed over the
    /// user's current zoom.
    private var didSeedZoomForWidth = false

    /// AS7 — the continuous `zoomScale` that renders `storedColumns` photos across at `feedWidth` (default 2
    /// across when nothing is stored — saved columns always win). Pure + static so the seed is unit-testable
    /// with no model, grid, or UserDefaults. The count is clamped to the width's reachable range first, then
    /// inverted through the log-linear size ramp (`rungPosition(forColumns:feedWidth:)`) and mapped to a scale.
    static func seededZoomScale(storedColumns: Int?, feedWidth: CGFloat) -> CGFloat {
        let target = storedColumns ?? 2      // first-run / no-preference fallback: 2 across
        let clamped = clampSeedColumns(target, feedWidth: feedWidth)
        let pos = StreamLayoutEstimate.rungPosition(forColumns: clamped, feedWidth: feedWidth)
        return StreamZoomScale.scale(forRungPosition: pos)
    }

    /// AS7 — clamp a column count to the range actually reachable at `feedWidth`: 1 (the Feed floor / 1-up) up to
    /// the count at the coarsest rung (the smallest cell). A count carried over from a wider device could exceed
    /// this device's maximum; clamping keeps the seed on a reachable rung.
    static func clampSeedColumns(_ columns: Int, feedWidth: CGFloat) -> Int {
        let coarsest = CGFloat(max(1, BucketLadder.count - 1))
        let maxK = max(1, StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: coarsest))
        return max(1, min(columns, maxK))
    }

    /// AS7 — seed `zoomScale` from the persisted EXACT column count once the grid's first layout supplies a real
    /// `feedWidth` (the column→scale conversion is width-dependent). Precedence: a saved exact column count wins;
    /// on a fresh first run (no columns AND no coarse zoom ever persisted) seed the 2-across default; otherwise a
    /// coarse/rung zoom (the pill segment tap / legacy snap) was the last intent — leave the init seed (which read
    /// that coarse bridge) untouched. Runs once per model, so a surface re-mount never re-seeds.
    func seedZoomForFeedWidth(_ feedWidth: CGFloat, defaults: UserDefaults = .standard) {
        guard !didSeedZoomForWidth, feedWidth > 0 else { return }
        didSeedZoomForWidth = true
        if let cols = AppSettings.storedStreamColumns(defaults: defaults) {
            zoomScale = Self.seededZoomScale(storedColumns: cols, feedWidth: feedWidth)
        } else if !AppSettings.hasStoredStreamZoom(defaults: defaults) {
            zoomScale = Self.seededZoomScale(storedColumns: nil, feedWidth: feedWidth)   // first run → 2 across
        }
        // else: a coarse zoom (pill tap / legacy snap) is the fresher intent — keep the init seed.
    }

    /// Step one rung along the ladder (the pill's +/- and the cluster overflow tap). Inward = finer (toward
    /// Feed); outward = coarser. Snaps the continuous scale exactly onto the neighbouring rung.
    func stepZoom(inward: Bool) {
        let next = max(0, min(BucketLadder.count - 1, visibleRung + (inward ? -1 : 1)))
        guard next != visibleRung else { return }
        setRung(next)
        flash(next == 0 ? "Feed — the actual photos" : "\(BucketLadder.sizeLabel(forRung: next)) photos")
        Haptics.tap()
    }

    /// LEGACY bridge (pre-Item-6): jump to a coarse `StreamZoom` level by snapping the continuous scale onto
    /// that level's nearest ladder rung. Kept so older call sites + tests that speak in `.feed`/`.day` still
    /// work against the continuous model; new code uses `setRung` / the pinch.
    func setZoom(_ level: StreamZoom) {
        setRung(level.ladderRung)
    }

    /// Jump the continuous scale exactly onto a ladder RUNG (the pill segment tap + step). Animated snap;
    /// persists the nearest coarse level.
    func setRung(_ rung: Int) {
        let clamped = max(0, min(BucketLadder.count - 1, rung))
        let target = StreamZoomScale.scale(forRung: clamped)
        guard abs(target - zoomScale) > 0.0001 else { return }
        withAnimation(.easeInOut(duration: 0.2)) { zoomScale = target }
        AppSettings.storeStreamZoom(StreamZoom.nearestLevel(forRung: clamped))
        // AS7 — a rung jump (the pill segment tap / step) sets a COARSE size; forget any exact pinch column count
        // so the width-aware seed resumes from this coarse rung, not a stale finer count.
        AppSettings.clearStreamColumns()
    }

    #if DEBUG
    /// DEV-ONLY (true-aspect crop-relax sim harness): set the CONTINUOUS scale to land exactly on a fractional
    /// `rungPosition` — the only way to reach the 2-up masonry zone (a position in [0.5, 1.0), where the cell has
    /// grown past the finest grid cell so only 2 columns fit), which `setRung` (integer rungs only) can't reach.
    /// The simulator cannot drive a pinch gesture (synthetic swipes emit no intermediate move events), so this
    /// is how the bench parks the view at 2-up for a screenshot. Pure on-device geometry; no persistence write.
    func setScaleForSimRungPosition(_ pos: CGFloat) {
        let clamped = max(0, min(CGFloat(BucketLadder.count - 1), pos))
        // Invert rungPosition -> scale: scale = minScale * 2^(pos * doublingsPerRung).
        zoomScale = StreamZoomScale.clampScale(
            StreamZoomScale.minScale * pow(2, clamped * StreamZoomScale.doublingsPerRung))
    }
    #endif

    /// The clustered groups: bucket key → entries (earliest-left within a bucket). Empty at the Feed floor (the
    /// feed renders per-photo there). Newest bucket first (the spine + feed are top=Now).
    ///
    /// DAY-PERIOD BUCKETING (replaces the adaptive gap clustering). Each photo maps to an "activity day" + one of
    /// three periods — Morning [05:00,12:00) / Afternoon [12:00,17:00) / Evening [17:00, 05:00 next day) — in the
    /// device's LOCAL calendar, and a bucket = (activityDay, period). A whole morning of bursts is ONE "Morning"
    /// bucket; the evening spans naturally into the small hours (a 01:30 photo is the PREVIOUS night's Evening).
    /// A parent catching up thinks in "morning / afternoon / evening", not timestamp bursts (`StreamDayPeriodBucket`
    /// over `StreamPeriodBucketTuning`). DECOUPLED FROM ZOOM: it reads ONLY the timestamps + the period cut-offs,
    /// NOT `bucketSeconds` / `rungPosition`, so the buckets are STABLE as you pinch (zoom changes photo size, not
    /// grouping). The tuple shape `(key, entries)` is unchanged so the renderers + `BucketScrollID` are untouched;
    /// the `key` is the head's stable index in the newest-first order.
    func clusters() -> [(key: Int, entries: [StreamEntry])] {
        // The spine + scrub label read GROUPING only when zoomed out; at the Feed floor there is no bucketing
        // to draw, so `clusters()` keeps its long-standing empty-at-feed contract. The underlying grouping is
        // itself zoom-INDEPENDENT (`dayPeriodGroups()`) and is the single partition every bucket reader walks,
        // so they agree about where a bucket STARTS. Agreeing on which bucket is CURRENT additionally requires
        // arriving with the same item index — see the note on `refreshCurrentTopGroup`.
        guard !isFeedLevel else { return [] }
        return dayPeriodGroups()
    }

    /// The day-period grouping over the visible feed — INDEPENDENT of zoom (unlike `clusters()`, which returns
    /// [] at the Feed floor). The single home for the Morning / Afternoon / Evening partition that the spine +
    /// scrub label (`clusters()`) and the current-group spotlight (`refreshCurrentTopGroup`) both read, so the
    /// partition itself can never drift between them.
    ///
    /// MEMOIZED on the visible id ORDER (#608). This grouping is read on every SwiftUI render of the spine
    /// (`spineMarks`, twice per body), every `updateUIView` section rebuild, AND every visible grid cell's info
    /// bar — during a scroll that is several bucketings per frame over an unchanged feed. Bucketing depends ONLY
    /// on the visible entries + their (immutable per-id) `uploadedAt`s, so the id array IS the complete cache
    /// key: any arrival / retract / filter flip / side switch changes the ids and recomputes; a pure scroll or
    /// zoom tick hits the cache. (Zoom is already decoupled from grouping — day-period bucketing, 2026-07-12.)
    private func dayPeriodGroups() -> [(key: Int, entries: [StreamEntry])] {
        dayPeriodGrouping().groups
    }

    /// The day-period grouping AND its flat id → bucket-key map, computed together and memoized as ONE unit so the
    /// current-group spotlight's per-cell membership lookup can never disagree with the spine's bucketing. Same
    /// cache key as the old `dayPeriodGroups()` (the visible id ORDER, #608): any arrival / retract / filter flip
    /// changes the ids and recomputes; a pure scroll or zoom tick hits the cache. Building the id→key map here (one
    /// pass over the buckets) is what lets `spotlightBucketKey(of:)` stay O(1) per cell — it reads the memoized map
    /// off `dayPeriodGroupsCache`, never re-buckets and never re-derives `visible`.
    private func dayPeriodGrouping()
        -> (groups: [(key: Int, entries: [StreamEntry])], keyByID: [BlobID: Int]) {
        let vis = visible
        let ids = vis.map { $0.id }
        if let cached = dayPeriodGroupsCache, cached.ids == ids { return (cached.groups, cached.keyByID) }
        let clustered = StreamDayPeriodBucket.bucket(vis, time: { $0.uploadedAt })
        let groups = clustered.map { (key: $0.key, entries: $0.elements) }
        var keyByID: [BlobID: Int] = [:]
        keyByID.reserveCapacity(vis.count)
        for cluster in clustered {
            for entry in cluster.elements { keyByID[entry.id] = cluster.key }
        }
        dayPeriodGroupsCache = (ids, groups, keyByID)
        return (groups, keyByID)
    }

    /// The `dayPeriodGrouping()` memo (#608) — the last computed grouping AND its flat id→bucket-key map, keyed by
    /// the exact visible id order it was computed from. Pure cache; never read directly except by
    /// `spotlightBucketKey(of:)`, which reads the map for an O(1) per-cell membership lookup.
    private var dayPeriodGroupsCache: (ids: [BlobID],
                                       groups: [(key: Int, entries: [StreamEntry])],
                                       keyByID: [BlobID: Int])?

    // MARK: - Current-group spotlight (the seamless grid's in-grid group cue — replaces the "# / total" badge)
    //
    // AN-T5 / OCD48: the grid spotlights the bucket with the MOST VISIBLE PIXEL AREA in the viewport (not the
    // bucket owning the top-most cell). Its cells stay fully lit while every other cell RECEDES (dim +
    // desaturate — never colour, never blur; the numbers live in `StreamGroupSpotlight`). Hysteresis in
    // `StreamBucketAreaDominance` keeps the current bucket until a challenger clearly leads (~10% area) and
    // must-visits intervening buckets so a small middle period is never A→C-skipped. `currentTopGroupKey` is the STABLE head-index key of that bucket,
    // recomputed from live per-cell area shares on each scroll tick (`refreshCurrentTopGroup` off the grid's
    // FEED→THUMB publish) and re-seeded on feed change. It changes ONLY when the active bucket changes
    // (guarded assignment), so a pure scroll that does not cross the hysteresis bar does not invalidate the
    // grid — the spotlight glides only when it actually moves. The scrub caption reads the SAME key so label
    // and highlight stay locked.
    //
    // FAIL-CLOSED: nil = the active bucket is indeterminate (empty feed / not yet measured). Every cell then
    // reads as in-group (full), so an unknown bucket lights EVERYTHING rather than dimming everything.

    /// Fail-loud channel for the current-group spotlight (an indeterminate top bucket must be VISIBLE in the log,
    /// not silently swallowed).
    private static let spotlightLog = Logger(subsystem: "camera.myclick", category: "stream-spotlight")

    /// The stable bucket key of the current area-dominant group, or nil when indeterminate (fail-closed ⇒ every
    /// cell renders FULL). `@Published`, but assigned only on a REAL change (`setCurrentTopGroupKey`), so it
    /// invalidates the grid on a dominance crossing rather than on every coalesced scroll tick.
    @Published private(set) var currentTopGroupKey: Int?

    /// Recompute `currentTopGroupKey` from the on-screen geometry (AN-T8 centred-past). The lit bucket is the
    /// day-period bucket owning the photo at the viewport's vertical CENTRE, committed with one-index-per-tick
    /// hysteresis (`StreamBucketCentredPast`) so a far bucket can never pull the key through neighbours and the
    /// key only advances when the centre genuinely flips to a neighbour. Stickiness is GEOMETRIC — a 1–2 photo
    /// bucket stays lit exactly as long as a large one — which is the fix for the area-dominance model's
    /// chronic fragility on small buckets (they could never lead a big neighbour by 10% while it was on screen).
    ///
    /// When `centreRowBucketKeys` is empty (centre in a gap / under-filled feed) the spotlight holds its current.
    /// When it is unavailable entirely (first layout / tests without a collection view), falls back to the
    /// legacy area-dominance path (`StreamBucketAreaDominance`) via `visibleShares`, then to the index-axis
    /// top-item mapping via `fallbackFraction`.
    ///
    /// Refreshes the memoized id→key map as a shared side effect (one `dayPeriodGrouping()` call) so cell
    /// membership stays coherent with the key it computes. FAIL-CLOSED + LOUD: an empty feed or empty grouping
    /// resolves to nil (all cells full) and, when there ARE items but no grouping, logs rather than dimming
    /// silently.
    func refreshCurrentTopGroup(visibleShares: [ViewTimeAreaShare],
                                centreRowBucketKeys: Set<Int> = [],
                                scrollDirection: Int = 0,
                                feedWidth: CGFloat,
                                viewportHeight: CGFloat,
                                fallbackFraction: CGFloat) {
        let grouping = dayPeriodGrouping()
        let itemCount = grouping.keyByID.count
        guard !grouping.groups.isEmpty else {
            if itemCount > 0 {
                Self.spotlightLog.error(
                    "current top group indeterminate over \(itemCount, privacy: .public) items — spotlight fails open (all cells lit)")
            }
            setCurrentTopGroupKey(nil)
            return
        }

        // AN-T8 centred-past path (live scroll): commit to the bucket(s) owning cells on the centre row.
        // Resolve the centre-row bucket KEYS to bucket INDICES (the rule speaks indices, so it can advance one
        // step at a time and walk through co-row buckets in feed order).
        if !centreRowBucketKeys.isEmpty {
            let centreIndices = centreRowBucketKeys.compactMap { key in
                grouping.groups.firstIndex(where: { $0.key == key })
            }.sorted()
            let currentIndex = currentTopGroupKey.flatMap { key in
                grouping.groups.firstIndex(where: { $0.key == key })
            }
            if let selected = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: centreIndices,
                                                                   currentBucketIndex: currentIndex,
                                                                   scrollDirection: scrollDirection) {
                setCurrentTopGroupKey(grouping.groups[selected].key)
            } else {
                setCurrentTopGroupKey(nil)
            }
            return
        }

        // Legacy area-dominance fallback — only when no centre blob is available (pre-measurement / share-less
        // tests). Kept so the existing `StreamBucketAreaDominanceTests` continue to exercise the pure rule.
        if !visibleShares.isEmpty {
            var areasByBucket: [Int: Double] = [:]
            for share in visibleShares where share.share > 0 {
                guard let key = grouping.keyByID[share.blobID],
                      let bucketIndex = grouping.groups.firstIndex(where: { $0.key == key }) else { continue }
                areasByBucket[bucketIndex, default: 0] += share.share
            }
            var photoCountsByBucket: [Int: Int] = [:]
            for (bucketIndex, group) in grouping.groups.enumerated() {
                photoCountsByBucket[bucketIndex] = group.entries.count
            }
            let rowHeight = StreamLayoutEstimate.rowHeight(feedWidth: max(feedWidth, 1),
                                                           rungPosition: visibleRungPosition)
            let rowEq = StreamBucketAreaDominance.rowEquivalentArea(viewportHeight: viewportHeight,
                                                                    rowHeight: rowHeight)
            let currentIndex = currentTopGroupKey.flatMap { key in
                grouping.groups.firstIndex(where: { $0.key == key })
            }
            if let selected = StreamBucketAreaDominance.selectBucket(areasByBucket: areasByBucket,
                                                                     currentBucketIndex: currentIndex,
                                                                     rowEquivalentArea: rowEq,
                                                                     photoCountsByBucket: photoCountsByBucket) {
                setCurrentTopGroupKey(grouping.groups[selected].key)
            } else {
                setCurrentTopGroupKey(nil)
            }
            return
        }

        // Fallback — top-of-viewport item (pre-measurement / share-less tests).
        refreshCurrentTopGroup(forFraction: fallbackFraction)
    }

    /// Fallback / test seam: map an INDEX-axis fraction → top item → bucket. Prefer
    /// `refreshCurrentTopGroup(visibleShares:feedWidth:fallbackFraction:)` on the live scroll path.
    func refreshCurrentTopGroup(forFraction fraction: CGFloat) {
        let grouping = dayPeriodGrouping()
        let itemCount = grouping.keyByID.count
        guard let topItem = TimelineSpineGeometry.index(forFraction: fraction, count: itemCount),
              !grouping.groups.isEmpty else {
            if itemCount > 0 {
                Self.spotlightLog.error(
                    "current top group indeterminate over \(itemCount, privacy: .public) items — spotlight fails open (all cells lit)")
            }
            setCurrentTopGroupKey(nil)
            return
        }
        let counts = grouping.groups.map { $0.entries.count }
        let bucketIndex = StreamBucketBoundaries.bucketIndex(forItem: topItem, clusterCounts: counts)
        setCurrentTopGroupKey(grouping.groups[bucketIndex].key)
    }

    /// Assign `currentTopGroupKey` only on a real change so `objectWillChange` — and the whole-grid re-render it
    /// drives — fires on a boundary crossing, not on every scroll tick between boundaries.
    private func setCurrentTopGroupKey(_ key: Int?) {
        guard currentTopGroupKey != key else { return }
        currentTopGroupKey = key
    }

    /// The stable bucket key owning `id` in the current grouping, or nil if `id` isn't grouped yet. O(1): reads the
    /// memoized id→key map on `dayPeriodGroupsCache` — no per-cell `visible` recompute, no re-bucketing. The cache
    /// is kept warm by the spine's per-render `clusters()` read and the scroll/seed `refreshCurrentTopGroup` calls.
    func spotlightBucketKey(of id: BlobID) -> Int? {
        dayPeriodGroupsCache?.keyByID[id]
    }

    /// Whether `id` belongs to the current top-of-viewport group. FAIL-CLOSED: an indeterminate current group
    /// (`currentTopGroupKey == nil`) or an ungrouped id resolves to TRUE (in-group ⇒ full), so the spotlight never
    /// dims everything and never dims a cell it can't place.
    func isInCurrentSpotlightGroup(_ id: BlobID) -> Bool {
        guard let current = currentTopGroupKey else { return true }
        guard let key = spotlightBucketKey(of: id) else { return true }
        return key == current
    }

    /// The per-cell spotlight treatment (opacity MULTIPLIER + saturation) each Stream grid cell applies.
    /// `StreamGroupSpotlight` is the single home for the constants + the pure lit/recede decision; this binds it to
    /// live top-group membership. The caller MULTIPLIES `opacity` onto its existing per-cell opacity so the two
    /// never fight, and keys its transition animation on `currentTopGroupKey`. No scale channel (AF20): the lit
    /// group reads by brightness + colour alone, so highlighted cells never enlarge into their neighbours.
    func spotlightTreatment(for id: BlobID) -> (opacity: Double, saturation: Double) {
        StreamGroupSpotlight.treatment(isInCurrentGroup: isInCurrentSpotlightGroup(id))
    }

    /// The header label for a day-period bucket — its relative day + period + count, e.g. "Today · Morning ·
    /// 3 photos", "Yesterday · Evening · 12 photos", or an older "Mon 6 · Afternoon · 3 photos" (with the year
    /// appended when the day is in a different year). Single-line, no emoji. The day + period are derived from the
    /// bucket's OWN representative instant, respecting the pre-05:00 → previous-day-Evening rule so the label's day
    /// always matches the bucket. Singular "1 photo" vs plural "N photos". A single feed-row photo (Feed floor)
    /// reads its own photo's period; a zoomed bucket reads the whole bucket. Delegates to the single-home pure
    /// `StreamDayPeriodBucket.label` so the label can never drift from the bucketing.
    func bucketLabel(_ entries: [StreamEntry]) -> String {
        guard let first = entries.first else { return "" }
        return StreamDayPeriodBucket.label(for: first.uploadedAt, count: entries.count)
    }

    /// X21 — the time label under the spine thumb at scroll `fraction` (Option C scrub strip).
    /// AN-T5 / OCD48: when zoomed out, the caption LOCKS to `currentTopGroupKey` — the same area-dominant
    /// bucket the spotlight lights — so label and highlight cannot disagree mid-scroll. `fraction` is still
    /// accepted for call-site compatibility and for the Feed-floor path (no bucket caption: name the single
    /// top-of-viewport photo). Empty feed / empty grouping ⇒ empty string, the placeholder the strip already
    /// handles.
    func scrubBucketLabel(forFraction frac: CGFloat) -> String {
        let items = visible
        guard !items.isEmpty else { return "" }
        if isFeedLevel {
            guard let topItem = TimelineSpineGeometry.index(forFraction: frac, count: items.count) else { return "" }
            return bucketLabel([items[topItem]])
        }
        let groups = clusters()
        guard !groups.isEmpty else { return "" }   // no silent fallback — empty grouping shows the placeholder
        if let key = currentTopGroupKey,
           let group = groups.first(where: { $0.key == key }) {
            return bucketLabel(group.entries)
        }
        // Pre-spotlight seed: fall back to the top-item mapping until the first area-dominance refresh lands.
        guard let topItem = TimelineSpineGeometry.index(forFraction: frac, count: items.count) else { return "" }
        let clusterCounts = groups.map { $0.entries.count }
        let bucket = StreamBucketBoundaries.bucketIndex(forItem: topItem, clusterCounts: clusterCounts)
        return bucketLabel(groups[bucket].entries)
    }

    /// AF12 — the ACTIVE display filters as compact MONOCHROME glyphs, for the scrub bucket cue. Empty when no
    /// filter is engaged (the cue then shows only the bucket, as before). Reuses the existing filter-state
    /// accessors — `heartFilterOn` / `unseenFilterOn` / `showHiddenPhotos` / `excludedClickCount` / `side` — so
    /// the cue can never disagree with the toolbar, and the SF Symbols mirror the toolbar filter chips 1:1
    /// (`heart.fill`, `circle.dotted`, `eye`, the Clicks funnel, the direction arrow) so one filter reads the
    /// same everywhere. Direction contributes only when NOT the default `.both`. ON-DEVICE display state only.
    var scrubActiveFilterGlyphs: [StreamScrubFilterGlyph] {
        var out: [StreamScrubFilterGlyph] = []
        if heartFilterOn { out.append(.init(symbol: "heart.fill", label: "Hearts")) }
        if unseenFilterOn { out.append(.init(symbol: "circle.dotted", label: "Unseen")) }
        if showHiddenPhotos { out.append(.init(symbol: "eye", label: "Hidden shown")) }
        if excludedClickCount > 0 {
            out.append(.init(symbol: "line.3.horizontal.decrease.circle", label: "Clicks filtered"))
        }
        if side != .both { out.append(.init(symbol: side.directionGlyph, label: side.directionWord)) }
        return out
    }

    /// Does the visible feed span more than one calendar day? Drives whether a sub-day bucket header is prefixed
    /// with its day token (a single-day feed is unambiguous, so it isn't). Computed over `visible` upload dates.
    var feedSpansMultipleDays: Bool { Self.spansMultipleDays(visible.map(\.uploadedAt)) }

    /// PURE: do these dates fall on more than one calendar day (current calendar)? Empty / single ⇒ false.
    static func spansMultipleDays(_ dates: [Date], calendar: Calendar = .current) -> Bool {
        guard let first = dates.first else { return false }
        return dates.contains { !calendar.isDate($0, inSameDayAs: first) }
    }

    /// PURE: compose a sub-day bucket header. With a single-day feed (`spansMultipleDays == false`) the time
    /// `range` is returned unchanged. With a multi-day feed it is prefixed with the bucket's day token
    /// ("Today" / "Yesterday" / short "Mon 23") and a middot separator, e.g. "Yesterday · 8:52am–8:59am".
    static func subDayLabel(range: String, bucketDate: Date, spansMultipleDays: Bool,
                            now: Date = Date(), calendar: Calendar = .current) -> String {
        guard spansMultipleDays else { return range }
        return "\(dayToken(bucketDate, now: now, calendar: calendar)) · \(range)"
    }

    /// PURE: the SHORT day token that prefixes a sub-day bucket header on a multi-day feed — "Today",
    /// "Yesterday", or a short "EEE d" ("Mon 23") once older than yesterday. (Distinct from `dayLabel`'s longer
    /// "EEE d MMM" used as a day-grain bucket's whole header.)
    static func dayToken(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(d, inSameDayAs: yesterday) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEE d"
        return f.string(from: d)
    }

    // MARK: Actions (Download / Retract) through the relay seam

    /// BATCH DOWNLOAD (item 5) — develop every selected photo to Apple Photos. This is the LEAK BOUNDARY:
    /// developing to Apple Photos syncs to iCloud and is irreversible / unrevokable, so the toolbar two-tap
    /// arm-confirms ("Save N photos to your library?") BEFORE calling this (same arm-confirm gate as the
    /// single-photo Download). Each photo runs the SAME per-photo `download` path (fetch -> decrypt ->
    /// provenance-stamped Photos write -> mark downloaded), so the sealed-stamp inheritance (ADR-0040 §2.4 —
    /// bake the PHOTOGRAPHER's sealed stamp verbatim, never the recipient's) + the fail-loud posture are identical.
    ///
    /// DESELECT-ON-DOWNLOAD (polish 3) — the selection is NOT cleared synchronously up front. Each id is removed
    /// from `selection` as THAT photo's develop COMPLETES, so the lit/checked affordances visibly DRAIN as the
    /// batch progresses (the selection set IS the progress feedback). A photo whose develop fails stays selected
    /// (its leak never happened), so a retry re-arms only the still-pending photos.
    func batchDownloadSelected() {
        let ids = visible.map(\.id).filter { selection.contains($0) }   // stable newest-first order
        guard !ids.isEmpty else { return }
        for id in ids {
            download(id) { [weak self] succeeded in
                guard succeeded else { return }   // a failed develop stays selected (no leak, retryable)
                self?.selection.remove(id)
            }
        }
    }

    /// The count the batch-confirm hint states ("Save N photos…") — the in-selection photos still visible.
    var batchDownloadCount: Int { visible.reduce(0) { $0 + (selection.contains($1.id) ? 1 : 0) } }

    /// Develop one photo to Apple Photos (the leak-boundary act). `onComplete` (when supplied — the batch path)
    /// fires on the main actor with `true` iff a copy was actually written to the library, `false` on any
    /// failure (no plaintext, undecryptable blob, Photos-write error, lapsed entitlement). The batch uses it for
    /// deselect-on-download progress; the single-photo call site passes nil.
    func download(_ id: BlobID, onComplete: (@MainActor (Bool) -> Void)? = nil) {
        Task {
            do {
                let ref = try await api.fetchStreamBlobCiphertext(
                    blobID: id, knownClickID: entries.first(where: { $0.id == id })?.clickID)
                // §11.2.3 LIVE aggregate — reconstitute BOTH delivered obscured halves into a genuine Apple Live
                // Photo (one `.photo` + one `.pairedVideo`, shared content id, still-image-time marker) and save
                // it, baking the ONE sealed provenance token into BOTH halves. Both-or-nothing: any missing half
                // / pairing / stamp failure aborts with nothing written — never a flattened still or a plain
                // video. The photographer's stamp travelled sealed inside the payload (ADR-0040 §2.4) and is
                // baked VERBATIM; a legacy/stub blob with no token develops WITHOUT a stamp (never re-attributed
                // to the recipient).
                if let live = ref.live {
                    let sealedStamp = ref.provenanceToken.flatMap { ProvenanceStamp(token: $0) }
                    try await Self.saveReceivedLivePhoto(live: live, stamp: sealedStamp,
                                                         saver: livePhotoSaver, blobID: id)
                    if let img = UIImage(data: live.stillJPEG) { decryptedImages[id] = img }
                    readState.markDownloaded(id)
                    if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].downloaded = true }
                    flash("Saved Live Photo to your Photos")
                    Haptics.keepLanded()
                    onComplete?(true)
                    return
                }
                // REAL decrypt (PROTOCOL.md §11.3): the client unsealed the ciphertext on-device → plaintext.
                // X61 CLASSIFIES `plaintext` downstream (video-component CBOR / still JPEG / legacy MOV), so a
                // received VIDEO develops via the VideoSaving spine instead of failing `UIImage(data:)`.
                guard let plaintext = ref.decryptedJPEG else {
                    // No plaintext returned: the Mock path, or the live byte plane had no object to sign.
                    // Nothing to SAVE — never claim a Photos write, and do NOT mark downloaded (no copy persisted).
                    flash(bytesEncrypted
                          ? "Fetched encrypted bytes — no plaintext returned (stub / missing object)"
                          : "Fetched — no image to save")
                    Haptics.cutTear()
                    onComplete?(false)   // no copy persisted — stays selected, retryable
                    return
                }
                // DOWNLOAD is the receive-side verb (data-model §4.4): write the developed shared copy to
                // Apple Photos. This is the gated leak-boundary act — the FloatingToolPill's Stream card two-tap
                // arm-confirms it before we get here. The copy carries the accountable PHOTOGRAPHER's provenance
                // stamp that was sealed INSIDE the E2EE stream payload at PUBLISH and travelled here verbatim
                // (ADR-0040 §2.4): bake THAT stamp unchanged. The recipient NEVER re-stamps with their own
                // identity on the stream path — deriving `photographer` from the signed-in account here would
                // name the recipient, the wrong (non-accountable) party. A blob sealed before this field
                // (legacy / stub / mock) carries no token: develop WITHOUT a stamp rather than synthesise the
                // recipient's email — gracefully absent, never re-attributed (the stamp is a marker, not
                // court-proof; ADR-0040 §5 / alternative 7).
                let sealedStamp = ref.provenanceToken.flatMap { ProvenanceStamp(token: $0) }
                // X61 — CLASSIFY the opened bytes exactly as the DISPLAY path does (§11.2.1 video-component CBOR
                // → MOV; else JPEG still; else legacy raw MOV). A received VIDEO cannot go through
                // `UIImage(data:)` (that was the bug — it failed and flashed "no image to save"): develop it via
                // the `VideoSaving` spine, which bakes the same sealed stamp into the movie's QuickTime metadata.
                if let componentMovie = try? StreamVideoWire.decodeVideoComponentMovie(plaintext) {
                    try await developVideoToPhotos(componentMovie, id: id, stamp: sealedStamp)
                } else if let img = UIImage(data: plaintext), let cg = img.cgImage {
                    decryptedImages[id] = img   // cache the UIImage so the feed renders the real photo
                    try await photoSaver.save(cg, stamp: sealedStamp)
                } else {
                    // Neither a video component nor a decodable still — the legacy raw-MOV form. `extractMoviePlaintext`
                    // throws if the bytes are genuinely neither, routing to the loud "Download failed" catch below.
                    let movie = try StreamVideoWire.extractMoviePlaintext(plaintext)
                    try await developVideoToPhotos(movie, id: id, stamp: sealedStamp)
                }
                readState.markDownloaded(id)
                if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].downloaded = true }
                flash("Saved to your Photos")
                Haptics.keepLanded()
                onComplete?(true)   // a copy landed in Photos — drain this id from the selection
            } catch StreamRelayError.noEntitlement {
                flash("Subscribe to download — you can only see a waiting count")
                Haptics.cutTear()
                onComplete?(false)
            } catch {
                // Fail-CLOSED + LOUD: an undecryptable blob OR a Photos-write failure — explicit, never a
                // silent or LYING "saved". Not marked downloaded (no copy persisted).
                flash("Download failed — \(Self.describeDownloadError(error))")
                Haptics.cutTear()
                onComplete?(false)
            }
        }
    }

    /// X61 — develop a received MOVIE to Apple Photos. Materialize the decrypted (already-obscured) movie bytes
    /// into a protected temp MOV, hand it to the `VideoSaving` spine (which bakes the sealed provenance stamp
    /// into the QuickTime metadata and FAILS LOUD if that write fails), then shred the temp. This is a one-shot
    /// develop, so it uses a transient temp rather than the persistent display video cache. A throw propagates to
    /// `download`'s loud "Download failed" catch — never a silent or lying "saved".
    private func developVideoToPhotos(_ movie: Data, id: BlobID, stamp: ProvenanceStamp?) async throws {
        // The audio answer is irrelevant on the develop path — the movie is written to Photos verbatim, sound
        // and all (PROTOCOL §8.18: pass-through, never re-encoded). Only the URL is used here.
        let url = try await Self.materializeValidatedMovie(movie, blobID: id).url
        defer { try? FileManager.default.removeItem(at: url) }
        try await videoSaver.save(videoAt: url, stamp: stamp)
    }

    /// Reconstitute a received §11.2.3 Live aggregate into a genuine Apple Live Photo and save it (both-or-
    /// nothing). Reuses the SAME local develop pairing (`LivePhotoPairing`) — never a second bespoke writer:
    /// writes the obscured still as an HEIC carrying `{MakerApple}[17]` + the provenance stamp, remuxes the
    /// obscured movie with the shared `quickTimeMetadataContentIdentifier` + the ONE still-image-time marker +
    /// the provenance stamp items, then the saver adds both as `.photo` + `.pairedVideo` in one atomic Photos
    /// change. The heavy semaphore-blocking pairing runs OFF the main actor (LivePhotoPairing must never run on
    /// a UI path). A missing half, a pairing failure, or a stamp-build failure throws before anything reaches
    /// Photos, and the temp files are always cleaned up.
    private static func saveReceivedLivePhoto(live: StreamBlobCiphertextRef.LivePayload,
                                              stamp: ProvenanceStamp?,
                                              saver: LivePhotoSaving,
                                              blobID: BlobID) async throws {
        let contentID = live.contentIdentifier.uuidString.lowercased()   // lowercase UUIDv4 (§11.2.3)
        let keyTime = CMTime(value: CMTimeValue(live.stillImageTimeValue),
                             timescale: CMTimeScale(live.stillImageTimescale == 0 ? 600 : live.stillImageTimescale))
        // Off-main: decode the still, write both temp files with pairing + provenance baked into BOTH halves.
        let (stillURL, movieURL) = try await Task.detached(priority: .userInitiated) { () -> (URL, URL) in
            let stillImage = try ImageCodec.decode(live.stillJPEG)
            let tmp = FileManager.default.temporaryDirectory
            let uniq = UUID().uuidString
            let stillURL = tmp.appendingPathComponent("stream-live-\(blobID.uuidString)-\(uniq).heic")
            let rawMovieURL = tmp.appendingPathComponent("stream-live-\(blobID.uuidString)-\(uniq)-raw.mov")
            let pairedMovieURL = tmp.appendingPathComponent("stream-live-\(blobID.uuidString)-\(uniq).mov")
            try live.movie.write(to: rawMovieURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: rawMovieURL) }
            // The ONE provenance token, baked into BOTH halves — a stamp-build failure in EITHER aborts the save.
            let movieStampItems = try stamp.map { try ProvenanceVideoWriter.metadataItems(for: $0) } ?? []
            try LivePhotoPairing.writePairedStill(stillImage, contentIdentifier: contentID,
                                                  provenance: stamp, to: stillURL)
            try LivePhotoPairing.writePairedMovie(from: rawMovieURL, contentIdentifier: contentID,
                                                  keyPhotoTime: keyTime, to: pairedMovieURL,
                                                  extraMetadata: movieStampItems)
            return (stillURL, pairedMovieURL)
        }.value
        defer {
            try? FileManager.default.removeItem(at: stillURL)
            try? FileManager.default.removeItem(at: movieURL)
        }
        try await saver.saveLivePhoto(stillAt: stillURL, pairedVideoAt: movieURL, stamp: stamp)
    }

    /// Honest, founder-voice one-liner for a download/refresh failure. `nonisolated static` + internal so the
    /// copy is unit testable (the pure error → sentence mapping) without a main-actor hop or a live view model.
    nonisolated static func describeDownloadError(_ error: Error) -> String {
        switch error {
        case StreamRelayError.notLive: return "this photo is no longer on the relay"
        case StreamRelayError.cannotDecrypt: return "couldn't decrypt this photo — wrong or missing key"
        // Retired-world content (sealed before a world reset): a gentle, accurate line — it is not a key
        // problem and cannot be recovered, so the copy neither accuses nor invites a pointless retry.
        case StreamRelayError.retiredWorld: return "from before a reset — no longer viewable"
        case StreamRelayError.malformedResponse: return "the relay sent an unexpected response"
        case StreamRelayError.notAMember: return "not a member of this Click"
        default: return "try again"
        }
    }

    func retract(_ id: BlobID) {
        guard let entry = entries.first(where: { $0.id == id }), entry.side == .outbound else {
            flash("Retract is outbound-only")
            return
        }
        Task {
            do {
                try await api.retractStreamBlob(blobID: id, expectedVersion: entry.version)
                entries.removeAll { $0.id == id }
                if selectedID == id { selectedID = nil }
                // Drop the peek too if THIS is the peeked photo — same single-source-of-truth invalidation as
                // reload(): the view observes `model.peekedID`, so nilling it unmounts the peek overlay rather
                // than leaving it over a just-retracted blob (and stops ViewTime accruing to a dead id).
                if peekedID == id { peekedID = nil }
                readState.purgeSeen(id)
                decryptedImages.removeValue(forKey: id)
                provenanceStamps.removeValue(forKey: id)
                discardVideo(id)
                // Crypto-shred the on-disk cache copy of a retracted blob — LOUD, never `try?` (must-fix 2:
                // every shred path fails loud). A failed shred surfaces in the dev log and is retried by the
                // next reconcile (it is still in the cache, no longer in the live set, so the receiver-side
                // sweep catches it). The owner's own copy is gone from the cache the moment the retract lands.
                do { try displayCache?.shred(id) }
                catch { Self.cacheLog.error("retract: display-cache shred incomplete for \(id, privacy: .public): \(String(describing: error), privacy: .public)") }
                // §8.22 — a retract IS the publication's death, so crypto-shred its user-state mark (love / hide /
                // dwell) too. LOUD, never `try?` — a failed shred is retried by the next reconcile.
                do { try userState?.shred(id) }
                catch { Self.cacheLog.error("retract: user-state shred incomplete for \(id, privacy: .public): \(String(describing: error), privacy: .public)") }
                // X71 — same LOUD shred for the protected on-disk VIDEO cache (mirrors the stills shred): remove
                // every cached version of the retracted movie. A failed shred logs and is retried by the size-cap
                // sweep. `discardVideo` above only dropped the in-memory map entry (it deliberately leaves cache
                // files in place on a plain exit), so this is what actually reclaims the retracted movie.
                do { try videoCache?.shred(id) }
                catch { Self.cacheLog.error("retract: video-cache shred incomplete for \(id, privacy: .public): \(String(describing: error), privacy: .public)") }
                // ViewTime is crypto-shredded WITH the sidecar (ADR-0022 §4) — drop the in-memory projection
                // so the Spine stops glowing for a photo that no longer exists on device.
                viewTimes.removeValue(forKey: id)
                flash("Retracted your \(clickName(entry.clickID)) photo")
                Haptics.tap()
            } catch StreamRelayError.versionConflict {
                await reload()
                flash("That photo changed — re-checked, try again")
                Haptics.cutTear()
            } catch {
                flash("Retract failed")
                Haptics.cutTear()
            }
        }
    }

    // MARK: New arrival (anchor-preserving — the view keeps its scroll position)

    /// Flavor B (ADR-0029): a Stream poke arrived while this surface is open — reload the feed so the new
    /// photo slides in at the top without pull-to-refresh. No-op when the Stream is off-screen, backgrounded,
    /// or the poke is for a Click this device does not subscribe to.
    func handleLivePoke(_ poke: StreamPokePayload) async {
        guard isStreamOnScreen, isAppActive, loadedOnce else { return }
        guard clicks.contains(where: { $0.id == poke.clickID }) else { return }
        if hiddenClicks.contains(poke.clickID) {
            hiddenClicks.remove(poke.clickID)
            AppSettings.storeStreamHiddenClicks(hiddenClicks)
        }
        if side == .outbound {
            side = .inbound
        }
        priorityDisplayBlobID = poke.blobID
        await reload()
    }

    func injectArrival() {
        // Dev-only: a synthetic arrival, available solely when the bound client is the Mock.
        guard let sim = api as? StreamArrivalSimulating else { return }
        let entry = sim.injectArrival()
        Task {
            await reload()
            side = .inbound
            flash("New \(clickName(entry.clickID)) photo — top of the feed, unseen")
        }
    }

    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { self?.status = nil }
        }
    }

    // MARK: Formatting

    static func fmt(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"; f.pmSymbol = "pm"
        return f.string(from: d).lowercased()
    }

    static func dayLabel(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"
        return f.string(from: d)
    }
}
