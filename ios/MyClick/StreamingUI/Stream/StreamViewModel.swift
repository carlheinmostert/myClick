import SwiftUI
import Combine
import ImageIO
import UniformTypeIdentifiers

// MARK: - StreamViewModel — all receive-side Stream logic (no business logic in the view)
//
// Owns: the merged inbound/outbound feed, the per-Click display filter pills, the pinch zoom-out
// ladder (feed → 5-min → 30-min → day), per-photo seen-state (via the local-only `ReadStateStore`),
// the coverage-heatmap projection, anchor-preserving new arrivals, and Download / Retract through the
// relay seam. Talks to the relay ONLY through `StreamRelayApiClient`; reads/writes seen+downloaded
// ONLY through `ReadStateStoring` (never the relay — that would be a read-receipt).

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
}

@MainActor
final class StreamViewModel: ObservableObject {

    private let api: StreamRelayApiClient
    let readState: ReadStateStore
    /// Writes a developed copy to Apple Photos on Download (the receive-side verb). Injectable for tests;
    /// the real path goes through `PHPhotoLibrary` add-only authorization + `performChanges`.
    private let photoSaver: PhotoSaving

    /// True when the bound client supports the dev-only synthetic-arrival affordance (the Mock). The
    /// live `SupabaseStreamRelayApiClient` does not conform, so the `+` "new arrival" button is hidden
    /// against the live relay — arrivals there come from real publishes by other members.
    var supportsArrivalSimulation: Bool { api is StreamArrivalSimulating }

    /// True when the photo BYTES are encrypted-and-undecryptable on this path — i.e. the live relay,
    /// whose control plane is wired but whose device-side decrypt (the crypto pipeline) is NOT built.
    /// The feed then renders the honest "Encrypted — decryption pending" placeholder instead of a scene.
    var bytesEncrypted: Bool { api is SupabaseStreamRelayApiClient }

    @Published private(set) var clicks: [StreamClick] = []
    /// The raw entries for the current side, newest-first (the relay's delivered set).
    @Published private(set) var entries: [StreamEntry] = []

    @Published var side: StreamSide = .inbound {
        didSet {
            guard oldValue != side else { return }
            AppSettings.storeStreamSide(side)   // Task C — persist the direction across full relaunch
            Task { await reload() }
        }
    }
    @Published var zoom: StreamZoom = .feed
    /// Clicks whose pills are OFF (a pure display filter — never changes what is received).
    @Published var hiddenClicks: Set<ClickID> = []
    @Published var selectedID: BlobID?
    @Published var status: String?

    /// In-memory cache of DECRYPTED photos (PROTOCOL.md §11.3): blob id → the opened UIImage, populated when
    /// the real client downloads + decrypts a blob's ciphertext on Download. The view renders `Image(uiImage:)`
    /// for any blob present here instead of the "Encrypted" placeholder. Memory-only DISPLAY cache; the
    /// Download act ALSO develops the copy to Apple Photos (the gated leak-boundary write — see `download`).
    /// Cleared with the view model.
    @Published private(set) var decryptedImages: [BlobID: UIImage] = [:]

    func decryptedImage(_ id: BlobID) -> UIImage? { decryptedImages[id] }

    /// Blobs whose DISPLAY-decrypt is in flight. `@Published` so a row can show a spinner while it fetches +
    /// unlocks (the feed reads `displayDecrypting.contains(id)`); also guards against a re-appearing row kicking
    /// a duplicate fetch.
    @Published private(set) var displayDecrypting: Set<BlobID> = []

    /// Decrypt a blob's bytes FOR DISPLAY ONLY — cache the UIImage so the feed renders the real photo instead
    /// of the "Encrypted" placeholder. NO save to Apple Photos and NO downloaded mark (that is the gated
    /// leak-boundary `download(_:)` act). Lazy: the view calls this as a row appears, so only on-screen blobs
    /// are fetched. Fail-soft: on any error the encrypted placeholder simply stays (a tap-Download still
    /// surfaces the loud error). Only meaningful on the live encrypted path; a no-op for the mock.
    func ensureDecryptedForDisplay(_ id: BlobID) {
        guard bytesEncrypted, decryptedImages[id] == nil, !displayDecrypting.contains(id) else { return }
        displayDecrypting.insert(id)
        Task { @MainActor in
            defer { displayDecrypting.remove(id) }
            guard let ref = try? await api.fetchStreamBlobCiphertext(blobID: id),
                  let jpeg = ref.decryptedJPEG else { return }
            // Task B — DISPLAY downsample: decode-time downsampling client-side (no backend change) caps the
            // cached + shown image at a sensible on-screen size. The feed's big rows are ~full-width and the
            // cluster thumbs are 34-104pt, so a longest-side ~1024px cap is ample for the feed yet far
            // cheaper to decode + hold than a multi-MB full-res frame. This is the DISPLAY cache only —
            // `download(_:)` decodes the SAME ciphertext at FULL resolution for the Apple Photos write
            // (`UIImage(data: jpeg)` there, never this thumbnail). The decode itself runs off the main actor.
            let img = await Self.downsampledImage(jpeg: jpeg, maxPixel: Self.displayMaxPixel)
            guard let img else { return }
            decryptedImages[id] = img
        }
    }

    /// The longest-side pixel cap for the DISPLAY decrypt cache (Task B). The feed never shows more than a
    /// full-width row, so this is generous; it keeps decode time + memory down vs the full-res original,
    /// which only the gated `download(_:)` path needs.
    private static let displayMaxPixel: CGFloat = 1024

    /// Decode-time downsample (Task B): build a thumbnail UIImage from JPEG bytes capped at `maxPixel` on its
    /// longest side, using ImageIO's `createThumbnailFromImageAlways` so the full-res image is never fully
    /// decoded into memory. Runs in a detached task off the main actor (decode is the CPU cost). Returns the
    /// original-data decode as a fallback if thumbnailing fails (never a blank when bytes are valid).
    nonisolated private static func downsampledImage(jpeg: Data, maxPixel: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithData(jpeg as CFData, srcOpts as CFDictionary) else {
                return UIImage(data: jpeg)
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
                return UIImage(data: jpeg)
            }
            return UIImage(cgImage: cg)
        }.value
    }
    /// `true` when the inbound side is entitlement-gated (a lapsed member) — show a count-only state.
    @Published private(set) var entitlementGated: Bool = false
    @Published private(set) var waitingCount: Int = 0

    private var flashTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    /// True once `load()` has completed at least once. A re-mount of the (hoisted) view then refreshes the
    /// list in place via `loadIfNeeded()` WITHOUT clearing the decrypt cache or re-listing from scratch —
    /// the persistence half of Task A's "leaving + returning reuses the same model".
    private var loadedOnce = false

    init(api: StreamRelayApiClient, readState: ReadStateStore,
         photoSaver: PhotoSaving = PhotoLibrarySaver()) {
        self.api = api
        self.readState = readState
        self.photoSaver = photoSaver
        // Task C — seed the persisted filters BEFORE the publishers below could fire, so the first render
        // already shows the user's last direction / zoom / hidden-Click selection. Set the backing stored
        // properties directly (the `side` didSet would otherwise re-write the same value it just read).
        self.side = AppSettings.storedStreamSide()
        self.zoom = AppSettings.storedStreamZoom()
        self.hiddenClicks = AppSettings.storedStreamHiddenClicks()
        // Re-derive the heatmap whenever a read flag flips.
        readState.objectWillChangePublisher
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func load() async {
        clicks = (try? await api.subscribedClicks()) ?? []
        await reload()
        loadedOnce = true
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

    func reload() async {
        let raw = (try? await api.listAllStreams(side: side)) ?? []
        entries = raw
        if side == .inbound {
            // Surface the entitlement-gated count-only state when every Click came back gated.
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
    }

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
        entries
            .filter { !hiddenClicks.contains($0.clickID) }
            .sorted { $0.uploadedAt > $1.uploadedAt }
    }

    var unseenVisibleCount: Int { visible.filter { !readState.isSeen($0.id) }.count }

    /// "All caught up here — N more under hidden Clicks" honesty (data-model §9.2 / streaming §15.3).
    var hiddenUnseenCount: Int {
        entries.filter { hiddenClicks.contains($0.clickID) && !readState.isSeen($0.id) }.count
    }

    // MARK: Filters / selection / seen

    func toggleHidden(_ click: ClickID) {
        if hiddenClicks.contains(click) { hiddenClicks.remove(click) } else { hiddenClicks.insert(click) }
        AppSettings.storeStreamHiddenClicks(hiddenClicks)   // Task C — persist the display filter
    }

    func isHidden(_ click: ClickID) -> Bool { hiddenClicks.contains(click) }

    func select(_ id: BlobID) {
        selectedID = id
        markSeen(id)
        Haptics.tap()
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

    // MARK: Zoom ladder

    func stepZoom(inward: Bool) {
        let next = zoom.rawValue + (inward ? -1 : 1)
        guard let z = StreamZoom(rawValue: max(0, min(3, next))), z != zoom else { return }
        withAnimation(.easeInOut(duration: 0.22)) { zoom = z }
        AppSettings.storeStreamZoom(z)   // Task C — persist the zoom level
        flash(z == .feed ? "Feed — the actual photos" : "Zoomed out · grouped by \(z.label)")
        Haptics.tap()
    }

    func setZoom(_ z: StreamZoom) {
        guard z != zoom else { return }
        withAnimation(.easeInOut(duration: 0.2)) { zoom = z }
        AppSettings.storeStreamZoom(z)   // Task C — persist the zoom level
    }

    /// The clustered groups for a zoomed-out level: bucket key → entries (earliest-left within a bucket).
    func clusters() -> [(key: Int, entries: [StreamEntry])] {
        let secs = zoom.bucketSeconds
        guard secs > 0 else { return [] }
        let grouped = Dictionary(grouping: visible) { Int($0.uploadedAt.timeIntervalSince1970 / secs) }
        return grouped.keys.sorted(by: >).map { k in
            (k, (grouped[k] ?? []).sorted { $0.uploadedAt < $1.uploadedAt })
        }
    }

    // MARK: Actions (Download / Retract) through the relay seam

    func download(_ id: BlobID) {
        Task {
            do {
                let ref = try await api.fetchStreamBlobCiphertext(blobID: id)
                // REAL decrypt (PROTOCOL.md §11.3): the client unsealed the ciphertext on-device → plaintext
                // JPEG. Cache the UIImage so the feed renders the real photo, then DEVELOP it to Apple Photos.
                guard let jpeg = ref.decryptedJPEG, let img = UIImage(data: jpeg), let cg = img.cgImage else {
                    // No plaintext returned: the Mock path, or the live byte plane had no object to sign.
                    // Nothing to SAVE — never claim a Photos write, and do NOT mark downloaded (no copy persisted).
                    flash(bytesEncrypted
                          ? "Fetched encrypted bytes — no plaintext returned (stub / missing object)"
                          : "Fetched — no image to save")
                    Haptics.cutTear()
                    return
                }
                decryptedImages[id] = img
                // DOWNLOAD is the receive-side verb (data-model §4.4): write the developed shared copy to
                // Apple Photos. This is the gated leak-boundary act — the FloatingToolPill's Stream card two-tap arm-confirms
                // it before we get here. The copy carries the ADR-0014 provenance stamp recomputed for THIS
                // recipient: the single target Click this copy was published to, develop time = now. (kept =
                // the entry's clear-face count; a precise obscured split from the face-region sidecar is a
                // documented follow-up — the stamp is a marker, never court-proof, and degrades gracefully.)
                let entry = entries.first(where: { $0.id == id })
                let stamp = ProvenanceStamp(
                    mode: .capture,
                    clickIDs: entry.map { [$0.clickID] } ?? [],
                    kept: entry?.faceCount ?? 0,
                    obscured: 0,
                    timestamp: Date(),
                    appVersion: Self.developAppVersion)
                try await photoSaver.save(cg, stamp: stamp)
                readState.markDownloaded(id)
                if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].downloaded = true }
                flash("Saved to your Photos")
                Haptics.keepLanded()
            } catch StreamRelayError.noEntitlement {
                flash("Subscribe to download — you can only see a waiting count")
                Haptics.cutTear()
            } catch {
                // Fail-CLOSED + LOUD: an undecryptable blob OR a Photos-write failure — explicit, never a
                // silent or LYING "saved". Not marked downloaded (no copy persisted).
                flash("Download failed — \(describeDownloadError(error))")
                Haptics.cutTear()
            }
        }
    }

    /// The provenance `appVersion` string for a developed copy — the SAME format the capture/import develop
    /// path stamps (`EncryptedPocketStore`): the build number + environment.
    private static var developAppVersion: String { "\(BuildInfo.number) · \(SupabaseConfig.environmentName)" }

    private func describeDownloadError(_ error: Error) -> String {
        switch error {
        case StreamRelayError.notLive: return "this photo is no longer on the relay"
        case StreamRelayError.cannotDecrypt: return "couldn't decrypt this photo — wrong or missing key"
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
                readState.purgeSeen(id)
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
