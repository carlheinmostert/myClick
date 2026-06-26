import SwiftUI
import Combine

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

    @Published var side: StreamSide = .inbound { didSet { if oldValue != side { Task { await reload() } } } }
    @Published var zoom: StreamZoom = .feed
    /// Clicks whose pills are OFF (a pure display filter — never changes what is received).
    @Published var hiddenClicks: Set<ClickID> = []
    @Published var selectedID: BlobID?
    @Published var status: String?

    /// In-memory cache of DECRYPTED photos (PROTOCOL.md §11.3): blob id → the opened UIImage, populated when
    /// the real client downloads + decrypts a blob's ciphertext on Download. The view renders `Image(uiImage:)`
    /// for any blob present here instead of the "Encrypted" placeholder. Memory-only — never written to
    /// Photos here (develop is a separate, gated act); cleared with the view model.
    @Published private(set) var decryptedImages: [BlobID: UIImage] = [:]

    func decryptedImage(_ id: BlobID) -> UIImage? { decryptedImages[id] }
    /// `true` when the inbound side is entitlement-gated (a lapsed member) — show a count-only state.
    @Published private(set) var entitlementGated: Bool = false
    @Published private(set) var waitingCount: Int = 0

    private var flashTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(api: StreamRelayApiClient, readState: ReadStateStore) {
        self.api = api
        self.readState = readState
        // Re-derive the heatmap whenever a read flag flips.
        readState.objectWillChangePublisher
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func load() async {
        clicks = (try? await api.subscribedClicks()) ?? []
        await reload()
    }

    func reload() async {
        // The relay seam only knows `.inbound` / `.outbound` — `.all` is a VIEW-ONLY direction (item 2a). For
        // `.all` we fetch BOTH halves separately and merge; the seam never receives `.all`.
        let raw: [StreamEntry]
        if side == .all {
            let inb = (try? await api.listAllStreams(side: .inbound)) ?? []
            let outb = (try? await api.listAllStreams(side: .outbound)) ?? []
            raw = inb + outb
        } else {
            raw = (try? await api.listAllStreams(side: side)) ?? []
        }
        entries = raw
        if side == .inbound {
            // Surface the entitlement-gated count-only state when every Click came back gated.
            let pages = await gatedProbe()
            entitlementGated = pages.gated
            waitingCount = pages.count
        } else {
            // Outbound and All never gate (your own publishes / the merged view always render).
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
    }

    func isHidden(_ click: ClickID) -> Bool { hiddenClicks.contains(click) }

    // MARK: Direction control (item 2a — the pill's 3-state multi-toggle: Inbound / Outbound / All)

    /// The ordered direction cycle the pill's multi-state DIRECTION toggle steps through. Down-arrow = Inbound,
    /// up-arrow = Outbound, up-down-arrow = All. The pill reads `directionIndex` (the current state) and calls
    /// `cycleDirection()` on tap to advance, wrapping back to Inbound after All.
    static let directionCycle: [StreamSide] = [.inbound, .outbound, .all]

    /// The current direction's index into `directionCycle` — what the pill's multi-toggle draws (its glyph +
    /// meaning resolve from this). Falls back to Inbound's index for a value not in the cycle (defensive).
    var directionIndex: Int { Self.directionCycle.firstIndex(of: side) ?? 0 }

    /// Advance the direction control one step (item 2a): Inbound → Outbound → All → Inbound. Clears the selection
    /// (a selected photo from the old direction may not exist in the new one). Setting `side` triggers `reload()`
    /// via its `didSet`, so the feed re-fetches for the new direction.
    func cycleDirection() {
        let next = Self.directionCycle[(directionIndex + 1) % Self.directionCycle.count]
        selectedID = nil
        side = next
        Haptics.tap()
    }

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
        flash(z == .feed ? "Feed — the actual photos" : "Zoomed out · grouped by \(z.label)")
        Haptics.tap()
    }

    func setZoom(_ z: StreamZoom) {
        guard z != zoom else { return }
        withAnimation(.easeInOut(duration: 0.2)) { zoom = z }
    }

    /// CYCLE the zoom one step (item 4 — the pill's 4-state ZOOM multi-toggle): Feed → 5-min → 30-min → Day →
    /// Feed. Wraps via the raw-value modulo so a tap on Day returns to Feed. The pinch gesture still drives the
    /// same ladder through `stepZoom`; this is the tap-to-cycle entry point the pill calls.
    func cycleZoom() {
        let count = StreamZoom.allCases.count
        let next = StreamZoom(rawValue: (zoom.rawValue + 1) % count) ?? .feed
        withAnimation(.easeInOut(duration: 0.2)) { zoom = next }
        flash(next == .feed ? "Feed — the actual photos" : "Zoomed out · grouped by \(next.label)")
        Haptics.tap()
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
                readState.markDownloaded(id)
                if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].downloaded = true }
                // REAL decrypt (PROTOCOL.md §11.3): if the client downloaded + decrypted the ciphertext on
                // device, it hands back the plaintext JPEG — cache the UIImage so the feed renders the real
                // photo instead of the "Encrypted" placeholder. The bytes are memory-only; we do NOT write
                // to Photos here (develop is a separate, gated act — the leak boundary).
                if let jpeg = ref.decryptedJPEG, let img = UIImage(data: jpeg) {
                    decryptedImages[id] = img
                    flash("Decrypted on device — showing the real photo")
                } else {
                    // No plaintext returned: the mock path, or the live byte plane had no object to sign.
                    flash(bytesEncrypted
                          ? "Fetched encrypted bytes — no plaintext returned (stub / missing object)"
                          : "Downloaded to Photos")
                }
                Haptics.keepLanded()
            } catch StreamRelayError.noEntitlement {
                flash("Subscribe to download — you can only see a waiting count")
                Haptics.cutTear()
            } catch {
                // Fail-CLOSED + LOUD (e.g. an undecryptable blob): explicit failure, never a blank-but-fine.
                flash("Download failed — \(describeDownloadError(error))")
                Haptics.cutTear()
            }
        }
    }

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
