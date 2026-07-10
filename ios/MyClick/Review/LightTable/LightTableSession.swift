import SwiftUI
import RecognitionKit
import AVFoundation
import CoreMedia

/// The Light Table's model: a persistent, pocket-backed session. No camera, no
/// view chrome. Power on/off is view presentation; this owns the frames + decisions.
@MainActor
final class LightTableSession: ObservableObject {
    @Published private(set) var frames: [LightTableFrame] = []
    /// The inspected/centred negative's index in the strip. Moving it slides the HYDRATION WINDOW
    /// (wave-lazy-render): on every change the session hydrates frames entering `currentIndex ±
    /// hydrationWindowRadius` (loads their full render from the pocket, async) and dehydrates those leaving it
    /// (drops the in-memory full render — the disk pocket still holds it). So in-memory full renders are O(window)
    /// ≈ 11, regardless of whether the table holds 28 or 800 photos.
    @Published var currentIndex: Int = 0 {
        didSet {
            if currentIndex != oldValue {
                reconcileHydrationWindow()
                // Film-strip (and loupe) focus: restart the ≥1s dwell→auto-ack timer on the new centre.
                scheduleAttentionDwellAck()
            }
        }
    }

    /// How many frames either side of `currentIndex` keep a HYDRATED full render in memory (wave-lazy-render).
    /// The inspected frame plus this many either side = up to `2·radius + 1` full renders held at once (≈ 11 at
    /// radius 5). Pre-hydrating ±radius means scrolling WITHIN the window is instant (no disk stall); memory stays
    /// bounded because frames beyond it are dehydrated. A named constant so the memory/latency trade is tunable.
    static let hydrationWindowRadius = 5

    /// The set of in-flight async hydration loads, keyed by frame id, so a frame that leaves the window before
    /// its load finishes can be skipped on completion (and a re-entry doesn't double-load).
    private var hydrating: Set<UUID> = []

    /// Whether the Light Table SURFACE is on screen (wave-lazy-render). Hydration only runs while it is — so a
    /// rapid CAPTURE burst, with the user on the viewfinder (surface inactive), hydrates NOTHING: captured frames
    /// land thumbnail-only and burst memory stays flat. The view sets this true when it warms up and false when it
    /// powers down; powering down dehydrates every frame (drops all in-memory full renders). Default false so a
    /// freshly-constructed session (the camera's, alive for the whole app lifetime) holds no full renders until
    /// the table is actually opened.
    private var surfaceActive = false

    /// Mark the Light Table surface active / inactive (wave-lazy-render). Activating hydrates the window around
    /// the current index; deactivating dehydrates EVERY frame so closing the table releases all full renders back
    /// to O(0). Called by `LightTableView` on warm-up / power-down (and on disappear, belt-and-braces).
    func setSurfaceActive(_ active: Bool) {
        guard active != surfaceActive else { return }
        surfaceActive = active
        if active {
            reconcileHydrationWindow()
            // Opening the table with a badged frame already centred starts the dwell clock (film-strip mode).
            scheduleAttentionDwellAck()
        } else {
            cancelAttentionDwellAck()
            dehydrateAll()
            // AH11 — Blur (manual obscure) and Face Markers now PERSIST across table-close AND app-kill, so we
            // no longer reset Blur to OFF on close: the user's last toggle state is remembered (seeded in init,
            // written on every change). Carl: "if I kill the app it must remember my settings."
        }
    }
    /// A user-facing message for the most recent failed action; nil when there's nothing to surface.
    /// The view shows it as a banner and clears it (tap or auto-dismiss).
    @Published var lastError: String?
    /// Monotonic render generations for completed video renders. A correction re-renders into the
    /// same frame id, so the loupe needs this explicit identity-changing signal to replace its cached
    /// `AVPlayerItem` instead of continuing to play the previous sealed render movie.
    @Published private(set) var videoRenderRevisions: [UUID: Int] = [:]
    /// A video correction is a render transaction, not an optimistic pixel toggle. Both
    /// embedded surfaces block interaction until its corrected movie is committed.
    @Published private(set) var pendingVideoCorrections: Set<UUID> = []

    /// Light Table "manual obscure mode" — the floating tool pill's MANUAL OBSCURE toggle. SHARED across the
    /// strip and the loupe (one mode for the whole Light Table, NOT one per surface), which is why it lives
    /// on the session both surfaces already hold rather than as view `@State` (the loupe is `.id`-reminted on
    /// every page/open). While ON, an empty-image touch PLACES a manual obscure mask; while OFF it just
    /// browses / pans / zooms. The mode GATE is the fix for the existing bug where a manual mask drops
    /// accidentally while browsing zoomed (placement used to have no mode and competed with pan). Read LIVE by
    /// the pill toggle (never cached). Defaults OFF (browsing is the common case); reset to OFF whenever the
    /// surface deactivates so reopening the table never starts in placement mode.
    @Published var manualObscureMode: Bool = false {
        didSet { AppSettings.storeManualObscureMode(manualObscureMode, defaults: settingsDefaults) }   // AH11
    }

    /// Light Table "markers visible" — the floating tool pill's MARKERS toggle. SHARED across strip + loupe.
    /// Shows the obscuring FOOTPRINT (the marker stroke around where a face was caught) only; it NEVER reveals
    /// the face underneath (fail-closed, and distinct from the per-face "Show anyway" reveal). It gates the
    /// stroke's visibility, never a face's `isHidden`, so hiding markers can't un-obscure anyone. Read LIVE by
    /// the pill toggle. Defaults ON (the footprint is informative and privacy-safe).
    @Published var showMarkers: Bool = true {
        didSet { AppSettings.storeShowMarkers(showMarkers, defaults: settingsDefaults) }   // AH11
    }

    /// PER-PHOTO obscure style (spec section 5 layer 4 — the Light Table override). Seeded from each
    /// frame's persisted sidecar token on `load()`, written by the style rack via `setStyleOverride`.
    /// A photo listed here is PINNED to that style (its render was produced in it); a photo absent
    /// here renders in the stored app default. Pre-develop only by construction: develop removes the
    /// frame from the table, and the persisted render IS what develops — nothing re-renders after.
    @Published private(set) var styleOverrides: [UUID: ObscureStyle] = [:]

    private var pendingShred: Set<UUID> = []
    private let store: EncryptedPocketStore
    /// Where the AH11 toggle persistence reads/writes — `.standard` in production, an injected throwaway suite
    /// in the toggle tests so their default assertions stay isolated from one another.
    private let settingsDefaults: UserDefaults

    /// The "Who is this?" teach collaborator (item 52, PROTOCOL §4.7) — the SAME `FaceCorrecting` the
    /// in-memory review tray drives, threaded here so the LIVE review surface (`LightTableInspectEditor`)
    /// can identify-and-teach a wrongly-obscured face against the pocket frame's decrypted original, not
    /// only the degraded `ReviewView` fallback. nil disables identify entirely (the inspect editor then
    /// keeps the plain reveal toggle, and `rosterMembers` is empty) — so existing constructions and tests
    /// that don't wire it are unchanged. When present it teaches the named member's profile from a corrected
    /// crop via the d1 core, exactly as `ReviewQueue` does.
    private let correction: (any FaceCorrecting)?
    /// Live snapshot of the roster members (id + name) for the inspect editor's "Who is this?" picker — only
    /// EXISTING people, so the picker can never offer "add a new person" (the never-mint guarantee, §4.7
    /// step 1). Returns [] when no correction collaborator is wired.
    private let rosterMembersProvider: () -> [(id: UUID, name: String)]

    /// The obscurer + reverse-detector used by STRIP single-tap manual placement (Fix 3) — the SAME pair the
    /// loupe's `LightTableInspectEditor` and the review tray use, so a strip-placed mask is byte-identical to one
    /// placed in the loupe (and so the loupe, on a later open, just edits the same persisted region). Injectable
    /// for tests; the production defaults are the real Segmentation obscurer + the real tiered face capture.
    private let obscurer: any ImageObscuring
    private let manualCapture: ManualFaceCapture

    /// Still-fidelity recogniser for PROTOCOL §8.16 auto re-render on roster change. Late-bound (same
    /// pattern as `liveRosterProvider`) so the owner can capture `self` after `init`. Nil disables
    /// still auto re-render (tests that don't wire it keep the prior badge-only behaviour).
    private var stillRecognizer: (any StillRecognizing)?

    /// Live roster for the #668 develop-time hard re-check (PROTOCOL §8.16). Returns nil when the
    /// roster is uncertain (offline / decrypt failed) so the gate fail-closes. Late-bound via
    /// `setLiveRosterProvider` when the owner needs to capture `self` (same pattern as the video
    /// worker's `setRosterProvider`). Default empty-known roster keeps headless tests deterministic.
    private var liveRosterProvider: () -> (roster: [EnrolledPerson], known: Bool)

    /// In-flight film-strip dwell→auto-ack task (#668). Cancelled when the centre changes, the
    /// surface deactivates, or a brief glance pages away before `AttentionDwellAck.dwellNanoseconds`.
    private var attentionDwellTask: Task<Void, Never>?

    /// Optional background video re-render hook (#669 Show-anyway / track correction). When set, a loupe
    /// editorial reveal enqueues a Pass-2 re-render that REUSES the corrected sidecar timeline (never
    /// re-runs Pass 1 — that would wipe editorialReveal). Nil in headless tests / stills-only sessions.
    private var videoReRender: ((UUID) -> Void)?

    init(store: EncryptedPocketStore,
         correction: (any FaceCorrecting)? = nil,
         rosterMembers: @escaping () -> [(id: UUID, name: String)] = { [] },
         obscurer: any ImageObscuring = SegmentationObscurer(),
         manualCapture: ManualFaceCapture = ManualFaceCapture(),
         defaults: UserDefaults = .standard,
         liveRoster: @escaping () -> (roster: [EnrolledPerson], known: Bool) = { ([], true) },
         stillRecognizer: (any StillRecognizing)? = nil) {
        self.store = store
        self.correction = correction
        self.rosterMembersProvider = rosterMembers
        self.obscurer = obscurer
        self.manualCapture = manualCapture
        self.settingsDefaults = defaults
        self.liveRosterProvider = liveRoster
        self.stillRecognizer = stillRecognizer
        // AH11 — seed the persisted toggle state so a relaunch restores what the user last left.
        self.manualObscureMode = AppSettings.storedManualObscureMode(defaults: defaults)
        self.showMarkers = AppSettings.storedShowMarkers(defaults: defaults)
    }

    /// Late-bind the live roster provider after the owner finishes `init` (captures `self` safely).
    func setLiveRosterProvider(_ provider: @escaping () -> (roster: [EnrolledPerson], known: Bool)) {
        liveRosterProvider = provider
    }

    /// Late-bind the still recogniser used by auto pixel re-render on roster change.
    func setStillRecognizer(_ recognizer: (any StillRecognizing)?) {
        stillRecognizer = recognizer
    }

    /// Count of frames needing the attention badge (#668) — rolls up to the Light Table entry and app icon.
    var attentionCount: Int { frames.filter(\.needsAttention).count }

    /// Frames currently carrying an attention badge (excludes `.rendering`).
    var attentionFrames: [LightTableFrame] { frames.filter(\.needsAttention) }

    /// Live roster stamp for one frame's frozen clickRefs (PROTOCOL §8.16).
    private func liveStamp(for frame: LightTableFrame) -> (stamp: String?, known: Bool) {
        let live = liveRosterProvider()
        guard live.known else { return (nil, false) }
        return (RosterVersionStamp.make(roster: live.roster, clickRefs: frame.contributingClickIDs), true)
    }

    /// Late-bind the video re-render enqueue (ViewfinderModel captures `self` after init — same pattern as
    /// `VideoRenderWorker.setOnRendered`). Idempotent; replacing is fine.
    func setVideoReRender(_ handler: @escaping (UUID) -> Void) {
        videoReRender = handler
    }

    /// Completed render generation for a video frame. Zero means the in-memory session has not yet
    /// received a render-complete callback since it was loaded.
    func videoRenderRevision(for id: UUID) -> Int {
        videoRenderRevisions[id, default: 0]
    }

    func isVideoCorrectionPending(_ id: UUID) -> Bool {
        pendingVideoCorrections.contains(id)
    }

    func failVideoCorrection(_ id: UUID) {
        guard pendingVideoCorrections.remove(id) != nil else { return }
        lastError = "Couldn't update the protected video. The previous protected version is still in place."
    }

    /// Frames the surface should show — excludes those mid-undo-window. This is the WHOLE table (undecided
    /// + kept), the count the home pill on the viewfinder reads; its semantics are load-bearing for tests
    /// and UI and must not change. The darkroom split below derives from it.
    var visibleFrames: [LightTableFrame] { frames.filter { !pendingShred.contains($0.id) } }
    var keeperCount: Int { visibleFrames.filter { $0.isKept }.count }

    /// The frames STILL ON THE TABLE, in CAPTURE ORDER (wave-lt-count). This is exactly `visibleFrames`
    /// (undecided + kept, excluding the mid-undo-window shreds) — `frames` is kept sorted by `displayOrder`
    /// (= capture order) by load / append / splice, so this preserves that order. A frame leaves this set
    /// only when it is shredded (`confirmShred`) or developed (`develop` removes the stamped frames); a keep
    /// leaves it here (it just moves to the drying line). `onTableCount` is the persistent half of the shared
    /// on-table total the viewfinder badge and the Light Table `/ total` both read; `onTableIndex1Based(of:)`
    /// gives a frame's plain capture-order position within it for the `index / total` label.
    var onTableFrames: [LightTableFrame] { visibleFrames }
    var onTableCount: Int { visibleFrames.count }

    /// This frame's 1-based position in capture order among the photos still on the table, or nil if it is
    /// not on the table (shredded / developed / mid-undo). Used for the `index / total` numbering label.
    func onTableIndex1Based(of id: UUID) -> Int? {
        onTableFrames.firstIndex(where: { $0.id == id }).map { $0 + 1 }
    }

    /// The plain `index / total` numbering string the Light Table plate / loupe chip shows (wave-lt-count).
    /// Pure and testable, separate from the SwiftUI view that renders it: `index` is the frame's 1-based
    /// capture-order position on the table, `total` the SHARED on-table count (persistent + still-processing).
    static func onTableLabel(index: Int, total: Int) -> String { "\(index) / \(total)" }

    /// The NEGATIVES strip: undecided frames PLUS in-flight `.rendering` video placeholders (mirroring
    /// `visibleFrames`'s pendingShred exclusion), IN STRIP ORDER. `currentIndex` pages THIS array — a kept
    /// print has left the strip, so it can't be the centred negative. A `.rendering` tile shows immediately
    /// when a video is sealed (honest "still finishing" feedback) and is non-interactive until the worker
    /// flips it to `.undecided`. Shrinks on a keep, grows on a take-back / append; `clampIndex()` keeps the
    /// index in range. The order is `frames`' order, which `load`/`appendPersisted`/`unkeepSplice` keep
    /// sorted by `displayOrder` (issue #153 item 2), so the strip reads the same after a reopen.
    var negativeFrames: [LightTableFrame] {
        frames.filter {
            ($0.state == .undecided || $0.state == .rendering) && !pendingShred.contains($0.id)
        }
    }

    /// The DRYING LINE: kept (stamped) frames, hanging as pegged prints (again excluding pendingShred), in the
    /// same strip order. The clothesline scrubs through these; the deliberate, gated Develop action develops them
    /// to Photos and clears the line (leaving the table no longer develops — develop is its own explicit action).
    var keptFrames: [LightTableFrame] {
        frames.filter { $0.state == .stamped && !pendingShred.contains($0.id) }
    }

    func load() throws {
        frames = try store.loadAll().map(LightTableFrame.init).sorted { $0.displayOrder < $1.displayOrder }
        // Seed the per-photo style map from the persisted sidecar tokens, so an override (and the
        // exact style every existing render is in) survives a relaunch. Legacy/nil tokens stay out
        // of the map and read as the app default.
        styleOverrides = Dictionary(uniqueKeysWithValues: frames.compactMap { frame in
            frame.styleToken.flatMap(ObscureStyle.init(token:)).map { (frame.id, $0) }
        })
        // `clampIndex()` re-reconciles the hydration window: frames load thumbnail-only above (no full renders
        // decoded on load, even for an 800-photo table); when the surface is active the window then hydrates a
        // bounded ±radius set around the current index asynchronously.
        clampIndex()
    }

    /// Append ONE just-persisted capture to the in-memory `frames` without re-reading the disk. The
    /// store write (`putUndecided`) is the source of truth on disk; this keeps the open surface's
    /// in-memory view in sync cheaply. Mirrors the in-place-patch discipline below — a single new
    /// capture must NOT trigger a full `load()` (which re-decrypts + re-decodes the WHOLE pocket on the
    /// main actor, O(table size); that heavy reload on the capture hot path is exactly the shutter
    /// regression this method exists to avoid). The render passed is the obscured image the store
    /// already wrote — never the raw original. `createdAt` orders the frame in the strip; on the next
    /// real `load()` it reconciles to the store's exact value, so a best-effort capture-time stamp is
    /// acceptable here. `state` is `.undecided` for a fresh capture (it lands in the negatives strip).
    /// Re-clamps `currentIndex` against the grown strip. @MainActor: it mutates the @Published `frames`.
    ///
    /// `displayOrder` (issue #153 item 2) lands the new frame at the END of the strip order. When the caller
    /// knows the store-assigned value it passes it; otherwise (the default) we mint an end-of-order key one
    /// stride past the current in-memory maximum so the append lands last in the strip, exactly as the store's
    /// own end-of-order assignment will on the next real `load()` (which reconciles to the store's exact value).
    ///
    /// THUMBNAIL-ONLY ON APPEND (wave-lazy-render — the burst-crash fix). The full obscured `render` the caller
    /// produced is downscaled to a thumbnail and the frame lands holding ONLY that — its full render is NOT kept
    /// in memory. During a rapid CAPTURE burst the Light Table is not being scrolled (the user is on the
    /// viewfinder), so no hydration runs and the captured frames pile up as thumbnails only — bounded memory,
    /// no accumulation of 48 MB full renders. The full render is already persisted to the pocket by the store
    /// write that preceded this call, so opening + scrolling the table hydrates it on demand from disk.
    func appendPersisted(id: UUID, render: CGImage, state: PocketState = .undecided,
                         createdAt: Date = Date(), faces: [FaceRecord] = [],
                         displayOrder: Double? = nil, styleToken: String? = nil) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, thumbnail: EncryptedPocketStore.thumbnail(of: render), state: state,
                              createdAt: createdAt, faces: faces, displayOrder: order,
                              styleToken: styleToken)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        // `clampIndex()` re-reconciles the window. A fresh append can shift which frames fall inside it if the
        // table is OPEN (e.g. a capture while inspecting); during a burst on the viewfinder the surface is
        // inactive so this hydrates NOTHING — the burst frames stay thumbnail-only and memory stays flat.
        clampIndex()
    }

    // MARK: - Video items (video / Live-Photo spine, Stage B)

    /// Any video whose obscured render movie is still being produced in the background (`.rendering`). The view
    /// shows a "finishing video" placeholder affordance while this is non-empty; the background worker flips each
    /// item to `.undecided` (a normal reviewable obscured poster) as its render completes.
    var renderingVideoFrames: [LightTableFrame] {
        frames.filter { $0.state == .rendering && !pendingShred.contains($0.id) }
    }
    var hasRenderingVideos: Bool { renderingVideoFrames.isEmpty == false }

    /// Whether a frame is a playable video (a video whose render is already produced — `.rendering` items are not
    /// yet playable). Drives the in-loupe play affordance.
    func isPlayableVideo(_ id: UUID) -> Bool {
        frames.first(where: { $0.id == id }).map { $0.isVideo && !$0.isRendering } ?? false
    }

    /// Append a just-captured VIDEO as a `.rendering` placeholder frame (the store already sealed its original
    /// movie via `putRenderingVideo`). It lands IMMEDIATELY in `negativeFrames` as a content-free placeholder
    /// tile with honest "rendering" chrome — visible on the strip the moment the clip is sealed — but keep /
    /// develop / publish / play stay gated off until the background render worker produces its obscured poster
    /// and calls `applyVideoRender` to flip it to `.undecided`. Counted in `onTableCount` (`visibleFrames`) the
    /// instant it lands, so the badge reflects the in-flight video. Mirrors `appendPersisted`'s thumbnail-only,
    /// no-reload discipline.
    func appendRenderingVideo(id: UUID, placeholder: CGImage, createdAt: Date = Date(),
                              displayOrder: Double? = nil, clickRefs: [UUID] = [],
                              isLivePhoto: Bool = false) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, thumbnail: EncryptedPocketStore.thumbnail(of: placeholder),
                              state: .rendering, createdAt: createdAt, faces: [], displayOrder: order,
                              clickRefs: clickRefs, styleToken: nil, isVideo: true,
                              isLivePhoto: isLivePhoto)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }

    /// Flip a `.rendering` video frame to `.undecided` once the background worker has produced its obscured render
    /// (the store is already updated by `setVideoRender`). The frame adopts the obscured POSTER's thumbnail + the
    /// face set and enters the reviewable negatives strip; its full render + render movie are fetched on demand
    /// from the pocket. A no-op if the frame is gone (shredded while rendering). @MainActor: mutates `frames`.
    func applyVideoRender(id: UUID, poster: CGImage, faces: [FaceRecord],
                          rosterVersionStamp: String? = nil,
                          attentionReasons: [AttentionReason] = [.awaitingReview],
                          timeline: VideoTrackTimeline? = nil) {
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: poster)
        frames[i].faces = faces
        frames[i].state = .undecided
        frames[i].render = nil   // the full render + render movie hydrate on demand from the pocket
        frames[i].renderProgress = nil
        frames[i].rosterVersionStamp = rosterVersionStamp
        frames[i].attentionReasons = attentionReasons
        frames[i].attentionAcknowledgedAt = nil
        if let timeline { frames[i].videoTracks = timeline }
        videoRenderRevisions[id, default: 0] += 1
        pendingVideoCorrections.remove(id)
        clampIndex()
    }

/// Patch in-flight Pass 1/2 progress onto a `.rendering` strip placeholder (overlay UI only).
    /// A no-op if the frame is gone or no longer rendering.
    func updateVideoRenderProgress(id: UUID, progress: VideoRenderProgress) {
        guard let i = frames.firstIndex(where: { $0.id == id }), frames[i].isRendering else { return }
        frames[i].renderProgress = progress
    }

    /// Roster / worker re-render failed: restore the prior obscured render when still sealed, so the
    /// strip keeps a reviewable movie (consentChanged stays raised). Returns true when restored.
    /// Does NOT shred — destroying the sealed original on a transient re-render failure was the
    /// StoreError-1 / empty-spinner failure mode on device.
    @discardableResult
    func restoreVideoAfterFailedRerender(_ id: UUID) -> Bool {
        do {
            guard try store.restoreVideoAfterFailedRerender(id) else { return false }
            guard let i = frames.firstIndex(where: { $0.id == id }) else { return true }
            frames[i].state = .undecided
            frames[i].renderProgress = nil
            if !frames[i].attentionReasons.contains(.consentChanged) {
                frames[i].attentionReasons.append(.consentChanged)
            }
            if !frames[i].attentionReasons.contains(.awaitingReview) {
                frames[i].attentionReasons.insert(.awaitingReview, at: 0)
            }
            frames[i].attentionAcknowledgedAt = nil
            // Rehydrate poster from the preserved render blob when possible.
            if let poster = try? store.decryptRender(id) {
                frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: poster)
                frames[i].render = poster
            }
            clampIndex()
            return true
        } catch {
            print("[LightTable] restore after failed re-render failed for \(id): \(error)")
            return false
        }
    }

    // MARK: - Attention badge + develop gate (#668)

    /// Consent-change evaluation BEFORE the OK sheet (design note §5): raise `.consentChanged` and
    /// clear acknowledgement when the live roster no longer matches the cached stamp. Call this
    /// when opening the attention sheet so the photographer reviews the correct re-consented render.
    @discardableResult
    func evaluateConsentBeforeOK(_ id: UUID) throws -> [AttentionReason] {
        guard let frame = frames.first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let live = liveStamp(for: frame)
        let reasons = try store.evaluateConsent(
            id, liveRosterStamp: live.stamp, rosterKnown: live.known)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].attentionReasons = reasons
            // Mirror store: acknowledgement cleared when consent moved.
            if reasons.contains(.consentChanged) {
                frames[i].attentionAcknowledgedAt = nil
            }
        }
        return reasons
    }

    /// Tap→read→OK — clears the attention badge so develop may proceed (D11). Does not develop.
    /// Also the persistence path for film-strip dwell auto-ack (same store write; no sheet required).
    /// Publishes so the LT peanut-handle rollup / app-icon attention half recompute immediately
    /// (in-place `frames[i]` mutation alone is not always enough for nested `ObservableObject` forwards).
    func acknowledgeAttention(_ id: UUID) throws {
        try store.acknowledgeAttention(id)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].attentionAcknowledgedAt = Date()
        }
        objectWillChange.send()
        // Badge gone — stop any in-flight dwell for this (or another) centre.
        if centredNegativeFrame?.id == id {
            cancelAttentionDwellAck()
        }
    }

    /// The negatives-strip frame currently front-and-centre (`currentIndex`), or nil when the strip is empty.
    /// Film-strip focus detection for dwell→auto-ack.
    var centredNegativeFrame: LightTableFrame? {
        let negs = negativeFrames
        guard negs.indices.contains(currentIndex) else { return nil }
        return negs[currentIndex]
    }

    /// Restart the ≥1s front-and-centre dwell timer for the current strip centre.
    /// Brief glances cancel via `currentIndex` changes; surface-off cancels entirely.
    func scheduleAttentionDwellAck() {
        cancelAttentionDwellAck()
        guard AttentionDwellAck.shouldSchedule(
            surfaceActive: surfaceActive,
            centred: centredNegativeFrame
        ), let id = centredNegativeFrame?.id else { return }

        let nanos = AttentionDwellAck.dwellNanoseconds
        attentionDwellTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled else { return }
            // Still the same front-and-centre frame, still needs attention, table still open.
            guard self.surfaceActive,
                  self.centredNegativeFrame?.id == id,
                  self.centredNegativeFrame?.needsAttention == true else { return }
            try? self.acknowledgeAttention(id)
        }
    }

    /// Cancel an in-flight dwell (page away, surface off, or explicit OK).
    func cancelAttentionDwellAck() {
        attentionDwellTask?.cancel()
        attentionDwellTask = nil
    }

    /// Whether develop is currently allowed for this frame (UI gate on the My Photos band).
    func canDevelop(_ id: UUID) -> Bool {
        guard let frame = frames.first(where: { $0.id == id }) else { return false }
        let live = liveStamp(for: frame)
        let permission = AttentionGate.canDevelop(
            state: frame.state,
            reasons: frame.attentionReasons,
            acknowledgedAt: frame.attentionAcknowledgedAt,
            cachedRosterStamp: frame.rosterVersionStamp,
            liveRosterStamp: live.stamp,
            rosterKnown: live.known)
        return permission == .allowed
    }

    /// Loupe key-photo pick for a Live Photo (#669 / D15). Scrubs the OBSCURED clip — never the original.
    /// `timeSeconds == nil` restores the default full-res shutter still when one exists. Updates the
    /// in-memory frame + pocket sidecar; the next develop uses the new key still (movie-res when picked).
    ///
    /// Does NOT overwrite the pocket `renderBlob` (full-res obscured shutter / poster) — develop extracts
    /// a movie-res frame when `keyPhotoTimeSeconds` is set, so restoring the shutter default stays cheap.
    @discardableResult
    func setKeyPhoto(id: UUID, timeSeconds: Double?) -> Bool {
        guard let i = frames.firstIndex(where: { $0.id == id }), frames[i].isLivePhoto else { return false }
        do {
            try store.setKeyPhoto(id: id, timeSeconds: timeSeconds)
            frames[i].keyPhotoTimeSeconds = timeSeconds
            frames[i].keyPhotoIsFullResShutter = (timeSeconds == nil)
            // Preview only: show the scrubbed movie frame (or clear back to pocket poster on shutter restore).
            if let timeSeconds {
                if let still = try? keyStillFromRenderMovie(id: id, at: timeSeconds) {
                    frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: still)
                    frames[i].render = still
                }
            } else {
                // Restore loupe preview from the preserved full-res render blob.
                frames[i].render = nil
                if let poster = try? store.decryptRender(id) {
                    frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: poster)
                    frames[i].render = poster
                }
            }
            return true
        } catch {
            lastError = "Couldn't set the key photo. Nothing was changed."
            print("[LightTable] setKeyPhoto failed for \(id): \(error)")
            return false
        }
    }

    /// Show-anyway = A on a video track (#669): editorial whole-clip reveal for develop-to-Photos (stills
    /// parity). Does NOT assert roster identity — Stream publish re-obscures (Layer-2 consent hard).
    /// Persists the updated timeline and re-enqueues a re-render from the sealed original when a worker
    /// is available; otherwise updates the poster faces only (tests / headless).
    ///
    /// `reveal: false` re-blurs the track (AH33 parity — drops editorialReveal + identity).
    @discardableResult
    func showAnywayTrack(id: UUID, trackID: UUID, reveal: Bool = true,
                         reRender: ((UUID) -> Void)? = nil) -> Bool {
        guard let i = frames.firstIndex(where: { $0.id == id }),
              var timeline = frames[i].videoTracks else { return false }
        timeline = reveal
            ? timeline.applyingEditorialReveal(trackID: trackID)
            : timeline.applyingEditorialObscure(trackID: trackID)
        do {
            try store.setVideoTracks(id: id, timeline: timeline)
            frames[i].videoTracks = timeline
            // Rebuild poster faces from the corrected timeline so the loupe reflects reveal / re-blur
            // immediately (re-render will replace with Pass-2 poster when the worker finishes).
            let trackFaces = timeline.tracks.compactMap { track -> FaceRecord? in
                let first = track.observations.min(by: { $0.frameIndex < $1.frameIndex })
                guard let obs = first else { return nil }
                let editorial = track.editorialReveal == true
                let kept = track.verdict == .keep || editorial
                return FaceRecord(id: track.id, rect: obs.rect,
                                  isMatch: !editorial && track.verdict == .keep,
                                  isHidden: !kept, source: "detected", shape: "rect",
                                  name: editorial ? nil : track.personName,
                                  personID: editorial ? nil : track.personID,
                                  editorialReveal: editorial ? true : nil)
            }
            let trackIDs = Set(trackFaces.compactMap(\.id))
            // Keep any non-track faces (e.g. future manual masks); replace track-backed ones.
            let extras = frames[i].faces.filter { face in
                guard let id = face.id else { return true }
                return !trackIDs.contains(id)
            }
            frames[i].faces = trackFaces + extras
            // Prefer an explicit reRender (tests), else the late-bound worker hook.
            let kick = reRender ?? videoReRender
            pendingVideoCorrections.insert(id)
            kick?(id)
            return true
        } catch {
            lastError = "Couldn't apply Show anyway on that clip. Nothing was changed."
            print("[LightTable] showAnywayTrack failed for \(id): \(error)")
            return false
        }
    }

    /// Upright still from the OBSCURED render movie at `timeSeconds` — used by Live Photo key-photo
    /// scrub and by video Show-anyway mid-clip scrub (#679). Never the sealed original.
    func scrubFrameImage(id: UUID, at timeSeconds: Double) -> CGImage? {
        try? keyStillFromRenderMovie(id: id, at: timeSeconds)
    }

    /// Extract an upright still from the OBSCURED render movie at `timeSeconds` (key-photo scrub).
    private func keyStillFromRenderMovie(id: UUID, at timeSeconds: Double) throws -> CGImage {
        let data = try store.decryptRenderVideo(id)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("key-\(id).mov")
        try data.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: tmp))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let time = CMTime(seconds: timeSeconds, preferredTimescale: 600)
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CGImage, Error>!
        generator.generateCGImageAsynchronously(for: time) { image, _, error in
            if let image { outcome = .success(image) }
            else { outcome = .failure(error ?? StoreError.codec) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }


    // MARK: - Auto pixel re-render on roster change (PROTOCOL §8.16 / #668 stub)

    /// Result of scanning the table for items whose cached render no longer matches the live roster.
    struct RosterRerenderPlan: Equatable {
        /// Still ids that need an immediate in-process re-obscure.
        var stillIDs: [UUID] = []
        /// Video ids that must be reset to `.rendering` and re-enqueued on the video worker.
        var videoIDs: [UUID] = []
        var isEmpty: Bool { stillIDs.isEmpty && videoIDs.isEmpty }
    }

    /// Ids whose cached roster-version stamp no longer matches the live roster (or whose stamp is
    /// missing). Skips `.rendering` videos (already in flight). Uncertain roster ⇒ empty plan
    /// (fail-closed: develop stays blocked; we do not invent a re-render against unknown consent).
    func itemsNeedingRosterRerender() -> RosterRerenderPlan {
        let live = liveRosterProvider()
        guard live.known else { return RosterRerenderPlan() }
        var plan = RosterRerenderPlan()
        for frame in frames where !pendingShred.contains(frame.id) {
            if frame.state == .rendering { continue }
            let stamp = RosterVersionStamp.make(roster: live.roster, clickRefs: frame.contributingClickIDs)
            guard !RosterVersionStamp.matches(cached: frame.rosterVersionStamp, live: stamp) else { continue }
            if frame.isVideo {
                plan.videoIDs.append(frame.id)
            } else {
                plan.stillIDs.append(frame.id)
            }
        }
        return plan
    }

    /// Re-recognise + re-obscure ONE still against the live roster, persist the new pixels, stamp the
    /// new roster version, and raise `.consentChanged` so develop still needs tap→read→OK.
    /// Fail-closed: any decrypt / recognise / obscure / persist failure leaves the prior render and
    /// surfaces `lastError`. Returns true when pixels were rewritten.
    @discardableResult
    func rerenderStillForRosterChange(_ id: UUID) -> Bool {
        guard let frame = frames.first(where: { $0.id == id }), !frame.isVideo else { return false }
        guard let recognizer = stillRecognizer else {
            // Recogniser not wired — raise the badge only (prior stub behaviour) so develop stays gated.
            _ = try? evaluateConsentBeforeOK(id)
            return false
        }
        let live = liveRosterProvider()
        guard live.known else {
            lastError = "Couldn't confirm who's recognised right now — re-render is blocked until consent is re-checked."
            return false
        }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to refresh consent. Nothing was changed."
            print("[LightTable] roster re-render: decrypt failed for \(id): \(error)")
            return false
        }
        // Same fail-closed whole-frame obscure the Mode B path uses when recognition returns nil.
        let item = recognizer.process(original, roster: live.roster)
            ?? ReviewItem(id: UUID(), original: original,
                          faces: [ReviewFace(rect: CGRect(origin: .zero,
                                                          size: CGSize(width: original.width,
                                                                       height: original.height)),
                                             isMatch: false, isHidden: true)])
        // Preserve photographer-placed MANUAL masks (blur-only, never recognised) — roster re-match
        // only replaces the detected set. Manual masks can only ADD obscuring.
        let manualFaces = frame.faces.filter { $0.source == "manual" }.map(FaceBridge.face)
        var faces = item.faces
        faces.append(contentsOf: manualFaces)
        let hiddenRects = faces.filter(\.isHidden).map(\.rect)
        let style = effectiveStyle(for: id)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: style, quality: .develop) else {
            lastError = "Couldn't refresh that photo for the new consent. Nothing was changed."
            print("[LightTable] roster re-render: obscure failed for \(id) (fail-closed).")
            return false
        }
        let stamp = RosterVersionStamp.make(roster: live.roster, clickRefs: frame.contributingClickIDs)
        do {
            try applyFaceFix(id: id, render: render, faces: faces, styleToken: style.token)
            try store.markRerenderedForConsentChange(id, stamp: stamp)
            // Mirror the sidecar we just wrote so in-memory matches disk (badge + stamp + faces).
            if let i = frames.firstIndex(where: { $0.id == id }),
               let item = try store.loadAll().first(where: { $0.id == id }) {
                frames[i].rosterVersionStamp = item.rosterVersionStamp
                frames[i].attentionReasons = item.attentionReasons ?? [.awaitingReview, .consentChanged]
                frames[i].attentionAcknowledgedAt = item.attentionAcknowledgedAt
                frames[i].faces = item.faces
            }
            return true
        } catch {
            lastError = "Couldn't save the refreshed photo. Nothing was changed."
            print("[LightTable] roster re-render: persist failed for \(id): \(error)")
            return false
        }
    }

    /// Reset ONE rendered video to `.rendering` so the background worker re-runs against the live
    /// roster. Returns the id when reset (caller enqueues the worker); nil on failure / not a video.
    @discardableResult
    func resetVideoForRosterRerender(_ id: UUID) -> UUID? {
        guard let frame = frames.first(where: { $0.id == id }), frame.isVideo else { return nil }
        guard frame.state != .rendering else { return id }   // already in flight
        do {
            try store.markVideoNeedsRerender(id)
            let placeholder = Self.neutralVideoPlaceholder()
            if let i = frames.firstIndex(where: { $0.id == id }) {
                frames[i].state = .rendering
                frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: placeholder)
                frames[i].render = nil
                frames[i].faces = []
                frames[i].rosterVersionStamp = nil
                frames[i].attentionReasons = [.awaitingReview, .consentChanged]
                frames[i].attentionAcknowledgedAt = nil
            }
            clampIndex()
            return id
        } catch {
            lastError = "Couldn't refresh that video for the new consent. Nothing was changed."
            print("[LightTable] roster re-render: video reset failed for \(id): \(error)")
            return nil
        }
    }

    /// Scan the table and re-render every item whose roster stamp is stale. Stills re-obscure
    /// in-process; videos are reset to `.rendering` and returned for the caller to enqueue on the
    /// video worker. No-op when the roster is uncertain or every stamp still matches.
    @discardableResult
    func rerenderForRosterChange() -> [UUID] {
        let plan = itemsNeedingRosterRerender()
        guard !plan.isEmpty else { return [] }
        for id in plan.stillIDs {
            _ = rerenderStillForRosterChange(id)
        }
        var videoEnqueue: [UUID] = []
        for id in plan.videoIDs {
            if let reset = resetVideoForRosterRerender(id) {
                videoEnqueue.append(reset)
            }
        }
        return videoEnqueue
    }

    /// Content-free neutral grey tile for a video mid re-render (never a scene frame).
    private static func neutralVideoPlaceholder() -> CGImage {
        let side = 256
        if let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.setFillColor(gray: 0.16, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            if let image = ctx.makeImage() { return image }
        }
        // 1x1 fallback — unreachable on supported devices; never force-unwrap.
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.16, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return ctx.makeImage()!
    }

    /// Decrypt a video frame's OBSCURED render movie to a temp `.mov` for playback (in-loupe AVPlayer). NEVER the
    /// sealed original (privacy / fail-closed). The caller plays it and deletes the temp on dismiss. Throws loud
    /// if the frame is not a rendered video (no render movie yet) or the decrypt fails.
    func renderMovieTempFileURL(for id: UUID) throws -> URL {
        let data = try store.decryptRenderVideo(id)
        // Every player owns a distinct decrypted file. Reusing `play-<id>.mov` meant
        // replacement wrote the new file and then the old controller teardown deleted it,
        // leaving the replacement AVPlayerItem black.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("play-\(id.uuidString)-\(UUID().uuidString).mov")
        try data.write(to: url, options: .atomic)
        return url
    }

    // Mutators persist via the store, then patch the in-memory `frames` array in place rather than
    // calling `load()` — `load()` re-decrypts and re-decodes every frame on the main actor (O(table
    // size) per gesture). Patching keeps the visible state in sync without touching the disk-backed
    // frames that didn't change.

    func keep(_ id: UUID) throws {
        // Fail-closed: a `.rendering` video has no reviewable poster yet — never stamp / hang it.
        guard let frame = frames.first(where: { $0.id == id }), !frame.isRendering else { return }
        try store.stamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
        // The kept frame just left the negatives strip (it now hangs on the line), so the strip shrank —
        // re-clamp `currentIndex` against the smaller `negativeFrames`.
        clampIndex()
    }

    /// KEEP ALL: stamp every still-undecided negative onto the drying line in one pass — the bulk form of
    /// `keep(_:)`. No card action wires this any more (the bulk Keep all / Develop buttons were removed, #20 — a
    /// keep is the per-photo swipe-down and a publish is the per-print flick); it is retained as the subject of a
    /// no-leak REGRESSION TEST (`LightTableSessionTests`), which asserts that a bulk keep writes NOTHING to
    /// Photos. Like a single keep it does NOT develop: nothing leaves the device, the encrypted originals stay in
    /// the pocket, and the develop-to-Photos happens only via the deliberate per-print flick (`saveToMyPhotos`).
    /// Reversible per-print via the existing take-back. Enumerates reviewable undecided negatives only
    /// (`.rendering` placeholders stay on the strip until the worker finishes; mid-undo shreds and the
    /// drying line are untouched), so a kept print is never re-stamped and a pending shred is left to
    /// finish. Fail-loud: a `stamp` throw propagates (matching the per-frame `keep`); the next reload
    /// reconciles.
    func keepAll() throws {
        let ids = negativeFrames.filter { !$0.isRendering }.map(\.id)
        guard !ids.isEmpty else { return }
        for id in ids {
            try store.stamp(id)
            if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
        }
        // The whole strip emptied onto the line; re-clamp `currentIndex` against the now-smaller `negativeFrames`.
        clampIndex()
    }

    func unkeep(_ id: UUID) throws {
        try store.unstamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .undecided }
        // The taken-back frame re-entered the negatives strip, so it grew — re-clamp (the caller then
        // sets `currentIndex` to the returned frame's slot to fly it back to centre).
        clampIndex()
    }

    /// SPLICE-WHERE-YOU-ARE take-back (issue #153 item 1): bring the kept print back into the negatives strip
    /// at a CHOSEN strip position rather than its original capture slot. The returning frame is spliced between
    /// the two negatives whose strip-order keys straddle `order` — so it lands adjacent to wherever the user is
    /// viewing — and that new `displayOrder` is PERSISTED (in memory + on disk via the store) so the curated
    /// order survives a reopen. `order` is computed by the caller from the surrounding negatives' keys
    /// (`PocketOrder.spliceOrder`). Returns the index the spliced frame now occupies in `negativeFrames`, so
    /// the host can fly it to centre.
    @discardableResult
    func unkeepSplice(_ id: UUID, order: Double) throws -> Int? {
        try store.unstamp(id)
        try store.setOrder(id, order)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].state = .undecided
            frames[i].displayOrder = order
        }
        // Re-sort so the spliced frame sits at its new strip position; the negatives projection follows.
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
        return negativeFrames.firstIndex(where: { $0.id == id })
    }

    /// The strip-order keys of the two negatives that would straddle a splice at `targetIndex` in the CURRENT
    /// `negativeFrames` (before the returning print joins): the key just below and just above the slot. The
    /// take-back uses these to compute the spliced `displayOrder` (issue #153 item 1) so the returning print
    /// lands between them. `targetIndex` is clamped to `[0, count]` — `count` means "after the last negative".
    func spliceNeighbourOrders(at targetIndex: Int) -> (lower: Double?, upper: Double?) {
        let negs = negativeFrames
        let i = min(max(0, targetIndex), negs.count)
        let lower = i > 0 ? negs[i - 1].displayOrder : nil
        let upper = i < negs.count ? negs[i].displayOrder : nil
        return (lower, upper)
    }

    /// Start the undo window: the frame leaves the strip but is not yet shredded.
    func requestShred(_ id: UUID) {
        pendingShred.insert(id)
        objectWillChange.send()
        clampIndex()
    }

    /// Undo: bring the frame back; nothing was destroyed.
    func cancelShred(_ id: UUID) {
        pendingShred.remove(id)
        objectWillChange.send()
    }

    /// The window elapsed: make the crypto-shred permanent.
    func confirmShred(_ id: UUID) throws {
        pendingShred.remove(id)
        try store.shred(id)
        frames.removeAll { $0.id == id }
        clampIndex()
    }

    /// Develop: print the grease-penciled keepers to Apple Photos (the store's commit).
    /// Keepers leave the table (originals shredded); undecided frames stay.
    ///
    /// VIDEO / LIVE PHOTO (video/Live-Photo spine + #669): a stamped Live Photo develops via
    /// `livePhotoSaver` (obscured still + paired movie); a stamped plain video via `videoSaver`
    /// (obscured render movie only — never the sealed original). Savers default from the still saver
    /// when it conforms (`PhotoLibrarySaver` does both). Missing savers fail loud in the store.
    /// #668: hard roster re-check at develop — per-item stamp computed inside commit from each
    /// record's frozen clickRefs against the live roster (PROTOCOL §8.16).
    func develop(using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                 livePhotoSaver: LivePhotoSaving? = nil) async throws {
        let live = liveRosterProvider()
        try await store.commit(using: saver,
                               videoSaver: videoSaver ?? (saver as? VideoSaving),
                               livePhotoSaver: livePhotoSaver ?? (saver as? LivePhotoSaving),
                               liveRoster: live.known ? live.roster : nil,
                               rosterKnown: live.known)
        // Commit develops the stamped frames and shreds their originals; undecided frames stay — so
        // dropping the stamped frames from `frames` mirrors the store without a full reload.
        frames.removeAll { $0.state == .stamped }
        clampIndex()
    }

    /// §13 My Photos band — save ONE frame's obscured render to Apple Photos (the leak boundary; the rename
    /// of the old develop-to-Photos action). Unlike `develop`, the frame STAYS on the table (you may also
    /// Publish it into a Click). Returns true on a successful save, false on any failure (fail-loud via the
    /// returned bool; the caller surfaces the loud caption). The provenance stamp is written on-device.
    /// #668: blocked until tap→read→OK and the hard roster re-check passes (fail-closed).
    func saveToMyPhotos(_ id: UUID, using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                        livePhotoSaver: LivePhotoSaving? = nil) async -> Bool {
        let live = liveRosterProvider()
        do {
            try await store.saveOneToPhotos(
                id, using: saver,
                videoSaver: videoSaver ?? (saver as? VideoSaving),
                livePhotoSaver: livePhotoSaver ?? (saver as? LivePhotoSaving),
                liveRoster: live.known ? live.roster : nil,
                rosterKnown: live.known)
            return true
        } catch StoreError.developBlocked(_, let reason) {
            switch reason {
            case .attentionRequired:
                lastError = "Review this item and tap OK before developing to Photos."
            case .rosterUncertain, .rosterChanged:
                lastError = "Couldn't confirm who's recognised right now — develop is blocked until consent is re-checked."
            case .stillRendering:
                lastError = "That video is still finishing. Develop is available once the render is ready."
            }
            print("[LightTable] My Photos develop blocked for \(id): \(reason)")
            return false
        } catch {
            lastError = "Couldn't save that photo to My Photos. Nothing was written."
            print("[LightTable] My Photos save failed for \(id): \(error)")
            return false
        }
    }

    /// The small thumbnail for a frame (for the flowing-river glyph render — the obscured pixels, never the
    /// raw original). nil if the frame is gone.
    func thumbnail(of id: UUID) -> CGImage? { frames.first(where: { $0.id == id })?.thumbnail }

    /// The original, for entering inspect / face-fix on a persisted frame.
    func original(of id: UUID) throws -> CGImage { try store.decryptOriginal(id) }

    /// The FULL-RES obscured render for a persisted frame, decrypted on demand (wave-lazy-render). The loupe and
    /// the animation snapshots use this when a frame's full render is not already hydrated. Never the raw
    /// original (privacy / fail-closed).
    func render(of id: UUID) throws -> CGImage { try store.decryptRender(id) }

    /// Persist a manual face-fix (re-obscured render + corrected faces). The store re-writes BOTH the full render
    /// blob and the thumbnail blob; here we patch the in-memory frame to match — the new thumbnail always (so the
    /// strip plate reflects the fix even when dehydrated) and the hydrated full render only if the frame is
    /// currently in-window (wave-lazy-render). A face-fix is always performed on the inspected frame, which is
    /// in-window, so the full render is normally patched too.
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace], styleToken: String? = nil) throws {
        let records = faces.map(FaceBridge.record)
        try store.update(id, render: render, faces: records,
                         styleToken: styleToken ?? effectiveStyle(for: id).token)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: render)
            frames[i].faces = records
            // Keep the hydrated full render in sync only when the frame is in-window (it holds one). If it is
            // dehydrated, leave it nil — the persisted disk render is the new one, and a future hydrate brings it.
            if frames[i].render != nil { frames[i].render = render }
        }
    }

    // MARK: - Per-photo obscure style (Obscure Styles v2, spec section 5 layer 4)

    /// The style THIS photo renders in: its pinned per-photo style if set, else the app default.
    func effectiveStyle(for id: UUID) -> ObscureStyle {
        styleOverrides[id] ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
    }

    /// Set (or clear, with nil) the per-photo style: decrypt the original, re-obscure the SAME
    /// hidden-face set in the new style, persist render + token, and pin the map. Lossless up to the
    /// leak boundary: the encrypted original is untouched, so styles flip freely pre-develop.
    /// FAIL-CLOSED end to end: any failure changes + persists NOTHING (the previous render stands)
    /// and surfaces `lastError`. Returns true on a successful persist.
    @discardableResult
    func setStyleOverride(_ style: ObscureStyle?, for id: UUID) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        let effective = style ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: could not decrypt original for \(id): \(error). No restyle.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effective, quality: .develop) else {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: re-obscure failed for \(id). No restyle (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces, styleToken: effective.token)
            if let style {
                styleOverrides[id] = style
            } else {
                styleOverrides[id] = nil
            }
            return true
        } catch {
            lastError = "Couldn't save that style. Nothing was changed."
            print("[LightTable] style: persist failed for \(id): \(error). No restyle persisted.")
            return false
        }
    }

    /// Whether a frame can accept a strip-placed manual mask: a recognised id whose original is still decryptable.
    /// Pure read used by the view to gate the single-tap (so a tap on a frame we can't decrypt is a clean no-op,
    /// never a fake or a leak).
    func canPlaceManualMask(on id: UUID) -> Bool { frames.contains { $0.id == id } }

    /// STRIP single-tap manual-obscure placement (Fix 3 — Carl's locked "option B"). Drops a COARSE manual mask
    /// AT THE TAPPED POINT on the frame WITHOUT opening the loupe, reusing the EXACT model the loupe uses so the
    /// loupe (on a later double-tap) edits the SAME persisted region:
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. reverse-detect a hidden, blur-only manual `ReviewFace` at `imagePoint` (the tiered `ManualFaceCapture`
    ///      chain — a real face there is snapped to, else a default ellipse; always obscures),
    ///   3. re-obscure the original with the full hidden-face set, and
    ///   4. persist the re-obscured render + faces via `applyFaceFix` (rewrites the render + thumbnail blobs).
    ///
    /// FAIL-CLOSED, end to end: a decrypt failure or a re-obscure failure places NOTHING and persists NOTHING —
    /// the clear original is never surfaced and the frame keeps its previous obscured render. The new mask is
    /// `isHidden: true` from birth (blur-only, no embedding — manual masks hide, they never recognise), so the
    /// placement can only ADD obscuring, never reveal a face. `imagePoint` is in FULL-RES image pixels — the
    /// caller un-projects the strip tap through the SAME aspect-fill the marker layer uses (AH32), so the mask
    /// lands under the finger inside the visible cropped region; the user fine-tunes position in the loupe
    /// (double-tap), where the same persisted region is already shown. Returns the NEW mask's id on success
    /// (AH16: the caller opens the loupe with it selected, so the dashed outline + handles appear), or nil on any
    /// fail-closed bail (the caller surfaces nothing extra; `lastError` carries the reason on a real failure).
    @discardableResult
    func placeManualMask(atImagePoint imagePoint: CGPoint, on id: UUID) -> UUID? {
        guard frames.contains(where: { $0.id == id }) else { return nil }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to add a blur. Nothing was changed."
            print("[LightTable] strip place: could not decrypt original for \(id): \(error). No mask placed.")
            return nil
        }
        // Reverse-detect at the TAPPED point, reusing the loupe's tiered capture (snaps to a real face there if
        // present, else a default ellipse — always something obscured). The face is hidden + blur-only by
        // construction (`ManualFaceCapture` returns `.manual`, isHidden true), so this only ever adds obscuring.
        let newFace = manualCapture.face(atImagePoint: imagePoint, in: original)
        var faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        faces.append(newFace)
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effectiveStyle(for: id), quality: .develop) else {
            lastError = "Couldn't add the blur to that photo. Nothing was changed."
            print("[LightTable] strip place: re-obscure failed for \(id). No mask placed (fail-closed).")
            return nil
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
            return newFace.id
        } catch {
            lastError = "Couldn't save the blur to that photo. Nothing was changed."
            print("[LightTable] strip place: applyFaceFix failed for \(id): \(error). No mask persisted.")
            return nil
        }
    }

    /// Centre-placement fallback (AH32) — places the mask at the IMAGE CENTRE when no tap location is available
    /// (e.g. a non-spatial trigger). The strip tap path now passes the tapped image point to
    /// `placeManualMask(atImagePoint:on:)`; this preserves the prior centred behaviour for any caller without a
    /// location. Decrypts ONLY to read the image dimensions for the centre; a decrypt failure is the same
    /// fail-closed bail as the placement itself (nothing placed, `lastError` set).
    @discardableResult
    func placeManualMaskCentered(on id: UUID) -> UUID? {
        guard frames.contains(where: { $0.id == id }) else { return nil }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to add a blur. Nothing was changed."
            print("[LightTable] strip place: could not decrypt original for \(id): \(error). No mask placed.")
            return nil
        }
        let centre = CGPoint(x: CGFloat(original.width) / 2, y: CGFloat(original.height) / 2)
        return placeManualMask(atImagePoint: centre, on: id)
    }

    // MARK: - "Who is this?" correction on the live surface (item 52, PROTOCOL §4.7)

    /// The EXISTING roster members the inspect editor's "Who is this?" picker offers (id + name). Only ever
    /// existing people — there is NO "add a new person" entry — so a correction can only re-label among
    /// already-consented members and never mints a biometric for a non-consenting subject (§4.7 step 1).
    /// Empty when no correction collaborator is wired (the inspect editor then keeps the plain reveal toggle).
    func rosterMembers() -> [(id: UUID, name: String)] { rosterMembersProvider() }

    /// Identify a wrongly-obscured face as roster member `personID`, teaching that member's profile from the
    /// tapped face crop on the IN-MEMORY decrypted `original` (item 52, PROTOCOL §4.7). The exact ReviewQueue
    /// teach contract, run against the inspect editor's working copy: teach FIRST (its outcome gates the
    /// un-blur), then for every CONFIRMED-face outcome the caller un-blurs the face in this frame; the one
    /// exception is `.notConfirmed` (proximity guard, spec §14) where nothing is taught AND nothing is
    /// un-blurred. The un-blur lives in the editor (it owns `editFaces` / the re-obscure / the persist), so
    /// this returns only the outcome — the same enum `ReviewView` maps to its honest notes — and the editor
    /// drives the reveal + persist. A guarded no-op (`.noop`) when no correction collaborator is wired.
    func identify(faceRect: CGRect, in original: CGImage, asPersonID personID: UUID) -> ReviewQueue.IdentifyOutcome {
        guard let correction else { return .noop }
        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        // Teach against the in-memory original (Flow A — never written): crop -> confirm the tapped face ->
        // score -> align -> embed -> zero the crop -> fold into the member's set. The outcome decides whether
        // the editor un-blurs (every confirmed-face case) or leaves the blur in place (`.faceNotConfirmed`).
        switch correction.teach(personID: personID, faceRect: faceRect, in: original) {
        case .taught:           return .taughtAndUnblurred
        case .faceNotConfirmed: return .notConfirmed(name: name)
        case .storageFailed:    return .storageFailed(name: name)
        case .tooPoorToLearn, .unknownPerson:
            // `.unknownPerson` should never occur (the picker only offers existing members); reported the
            // same honest way rather than crashing (fail-loud, no silent swallow). Either way the profile was
            // not improved this time — but the face still un-blurs.
            return .unblurredOnly(name: name)
        }
    }

    // MARK: - "Who is this?" actions ORCHESTRATED on the STRIP (AH34a — manage faces in place, no zoom)

    /// STRIP "Blur / Unblur" on a DETECTED face (AH34a) — flip its obscure state and re-persist WITHOUT opening
    /// the loupe, reusing the EXACT fail-closed orchestration `placeManualMask` uses (decrypt the in-memory
    /// original — Flow A, never written; modify the face set; re-obscure via the obscurer; persist via
    /// `applyFaceFix`). The loupe's `toggleDetected` does the same against its own in-memory `editFaces`; this
    /// runs the same edit against the pocket frame so the strip menu can blur/unblur a face in place.
    ///
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. map the persisted faces to `ReviewFace`, find the DETECTED face whose rect == `faceRect`,
    ///   3. apply the AH33 rule via `ReviewFace.setHidden(hidden)` (blurring a matched face CLEARS name + isMatch;
    ///      revealing never touches identity),
    ///   4. re-obscure the original with the full hidden-face set, and
    ///   5. persist the re-obscured render + faces via `applyFaceFix`.
    ///
    /// FAIL-CLOSED, end to end: a decrypt failure or a re-obscure failure changes NOTHING and persists NOTHING —
    /// the clear original is never surfaced, the frame keeps its previous obscured render, and `lastError` carries
    /// the reason. Faces are matched by RECT (CGRect equality) so the strip menu need not thread a face id; returns
    /// true on a successful persist, false (fail-closed, or no detected face at that rect) otherwise.
    ///
    /// VIDEO (#669 / product call A): a video has no still original — strip Unblur / Blur must NOT attempt
    /// `decryptOriginal` (that was Carl's Z fail: "Couldn't open that photo to change the blur" on an
    /// obscured stranger on the poster). Route to `showAnywayTrack` — whole-clip editorial reveal / re-blur
    /// on the track whose poster face matches `faceRect`.
    @discardableResult
    func setDetectedFaceHidden(_ hidden: Bool, faceRect: CGRect, on id: UUID,
                               trackID: UUID? = nil) -> Bool {
        guard let frame = frames.first(where: { $0.id == id }) else { return false }
        // VIDEO: Show-anyway / Blur again on the track behind the poster face (no still decrypt).
        if frame.isVideo {
            guard frame.videoTracks != nil else {
                lastError = "That clip isn't ready to change yet. Nothing was changed."
                print("[LightTable] strip blur toggle: video \(id) has no track timeline. No change.")
                return false
            }
            guard let trackID = trackID ?? videoTrackID(matchingPosterFaceRect: faceRect, on: frame) else {
                lastError = "Couldn't find that face on the clip. Nothing was changed."
                print("[LightTable] strip blur toggle: no video track for faceRect on \(id). No change.")
                return false
            }
            // `hidden == false` → reveal (Show anyway); `hidden == true` → re-blur (Blur again).
            return showAnywayTrack(id: id, trackID: trackID, reveal: !hidden)
        }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to change the blur. Nothing was changed."
            print("[LightTable] strip blur toggle: could not decrypt original for \(id): \(error). No change.")
            return false
        }
        var faces = frame.faces.map(FaceBridge.face)
        // Match the DETECTED face under the marker by rect (CGRect equality), mirroring the strip hit-test that
        // opened this menu. A manual mask at the same rect is never the target — only a detected marker carries
        // the "Who is this?" menu.
        guard let i = faces.firstIndex(where: { $0.source == .detected && $0.rect == faceRect }) else {
            return false
        }
        // AH33 — `setHidden` carries the rule: BLURRING a recognised face clears its name + isMatch; revealing
        // never touches identity. So a blurred-then-unblurred face comes back as a visible unnamed face the user
        // can re-identify, never silently re-asserting an identity the user chose to obscure.
        faces[i].setHidden(hidden)
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effectiveStyle(for: id), quality: .develop) else {
            lastError = "Couldn't update the blur on that photo. Nothing was changed."
            print("[LightTable] strip blur toggle: re-obscure failed for \(id). No change (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
            return true
        } catch {
            lastError = "Couldn't save the change to that photo. Nothing was changed."
            print("[LightTable] strip blur toggle: applyFaceFix failed for \(id): \(error). No change persisted.")
            return false
        }
    }

    /// Resolve the Pass-1 track id for a strip/loupe poster face rect. Poster faces use `track.id` as
    /// `FaceRecord.id` (`VideoTrackTimeline.posterFaces` / `showAnywayTrack` rebuild). Prefer id match;
    /// fall back to rect equality against the frame's detected faces or the timeline's first observation.
    private func videoTrackID(matchingPosterFaceRect faceRect: CGRect, on frame: LightTableFrame) -> UUID? {
        if let face = frame.faces.first(where: { $0.source == "detected" && $0.rect == faceRect }),
           let id = face.id,
           frame.videoTracks?.tracks.contains(where: { $0.id == id }) == true {
            return id
        }
        if let timeline = frame.videoTracks {
            for track in timeline.tracks {
                if let first = track.observations.min(by: { $0.frameIndex < $1.frameIndex }),
                   first.rect == faceRect {
                    return track.id
                }
            }
        }
        return frame.faces.first(where: { $0.source == "detected" && $0.rect == faceRect })?.id
    }

    /// STRIP "Who is this?" identify on a DETECTED face (AH34a) — teach the member's profile and un-blur the face
    /// IN PLACE, without opening the loupe. The SAME teach contract the loupe runs (`identify(faceRect:in:…)`),
    /// then — for every CONFIRMED outcome — the un-blur + re-obscure + persist the loupe defers to its editor,
    /// run here against the pocket frame so the strip menu can identify in place:
    ///
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. run the shared `identify(faceRect:in:asPersonID:)` teach (it crops -> confirms -> scores -> embeds ->
    ///      zeroes the crop -> folds into the member's set, returning the outcome),
    ///   3. for every CONFIRMED-face outcome (`.notConfirmed` is the sole exception — proximity guard, spec §14)
    ///      set that detected face un-hidden + matched + named, re-obscure, and persist via `applyFaceFix`.
    ///
    /// `.notConfirmed` changes + persists NOTHING (the face stays blurred, the explicit reveal is the Unblur
    /// action). On a decrypt failure, a no-correction-wired `.noop`, a re-obscure failure, or a persist failure
    /// NOTHING is changed and the clear original is never surfaced (fail-closed; `lastError` set on a real
    /// failure). Returns the outcome so the strip surfaces the SAME honest note the loupe does. Faces are matched
    /// by RECT (CGRect equality) — robust and matching the shared `identify` signature; the face id is not relied on.
    @discardableResult
    func identifyDetectedFace(faceRect: CGRect, on id: UUID, asPersonID personID: UUID) -> ReviewQueue.IdentifyOutcome {
        guard let frame = frames.first(where: { $0.id == id }) else { return .noop }
        // VIDEO: teach still needs a still crop. Until a movie-frame crop path lands, identify on video
        // surfaces honestly and leaves Show-anyway as the explicit whole-clip reveal (loupe parity).
        if frame.isVideo {
            lastError = "Naming someone in a clip isn't ready yet — use Show anyway / Unblur to keep them clear when you develop to Photos. Streams still need consent."
            print("[LightTable] strip identify: video \(id) has no still original for teach. No change.")
            return .noop
        }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to identify that face. Nothing was changed."
            print("[LightTable] strip identify: could not decrypt original for \(id): \(error). No change.")
            return .noop
        }
        // TEACH FIRST against the in-memory original (Flow A — never written). Its outcome gates the un-blur:
        // `.notConfirmed` leaves the face blurred and persists nothing; every other outcome un-blurs.
        let outcome = identify(faceRect: faceRect, in: original, asPersonID: personID)
        switch outcome {
        case .noop, .notConfirmed:
            // No collaborator wired, or the proximity guard refused — change + persist NOTHING (the face stays
            // blurred; the strip surfaces the honest note for `.notConfirmed`).
            return outcome
        case .taughtAndUnblurred, .unblurredOnly, .storageFailed:
            break   // un-blur this face below for every confirmed-face outcome
        }
        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        var faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        guard let i = faces.firstIndex(where: { $0.source == .detected && $0.rect == faceRect }) else {
            // The teach already ran (and any profile write already landed); we simply have no detected face at
            // that rect to reveal, so nothing more to persist. Surface the teach outcome unchanged.
            return outcome
        }
        // Re-label the obscured face as the named recognised member and reveal it — mirroring the loupe's `unblur`.
        faces[i].isMatch = true
        faces[i].isHidden = false
        faces[i].name = name
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effectiveStyle(for: id), quality: .develop) else {
            lastError = "Couldn't reveal that face. Nothing was changed."
            print("[LightTable] strip identify: re-obscure failed for \(id). Face not revealed (fail-closed).")
            return outcome
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
        } catch {
            lastError = "Couldn't save the change to that photo. Nothing was changed."
            print("[LightTable] strip identify: applyFaceFix failed for \(id): \(error). Reveal not persisted.")
        }
        return outcome
    }

    /// `currentIndex` pages the NEGATIVES strip, so it is clamped against `negativeFrames` (not the whole
    /// `visibleFrames` table). Called after every load / keep / unkeep / shred / develop so the centred
    /// negative is always a valid undecided frame.
    ///
    /// NOTE: this is called after EVERY membership change (load / keep / unkeep / shred / develop / append), so
    /// it always re-reconciles the hydration window (wave-lazy-render): a keep/shred shifts which frames sit
    /// inside `currentIndex ± radius` even when the index value itself doesn't move. If the clamp DOES move the
    /// index, the `didSet` reconcile and this one coincide — both idempotent, so the double call is harmless.
    private func clampIndex() {
        if currentIndex >= negativeFrames.count { currentIndex = max(0, negativeFrames.count - 1) }
        reconcileHydrationWindow()
        // Membership changes (render finished, keep/shred) can put a newly-badged frame under the
        // existing centre without moving `currentIndex` — restart dwell for that case.
        scheduleAttentionDwellAck()
    }

    // MARK: - hydration window (wave-lazy-render — the rapid-fire-burst memory fix)

    /// THE PURE WINDOW FUNCTION (wave-lazy-render). Given a strip `count`, the centred `index`, and the window
    /// `radius`, return the set of strip positions whose full render should be HYDRATED: `index ± radius`,
    /// clamped to `[0, count)`. Pure + deterministic so the window policy is unit-testable with no store, no
    /// images, no async — the session below maps these positions to frame ids and drives the load/drop. An empty
    /// strip (`count == 0`) or a negative index yields the empty set.
    static func hydrationWindow(count: Int, index: Int, radius: Int) -> Set<Int> {
        guard count > 0 else { return [] }
        let lo = max(0, index - radius)
        let hi = min(count - 1, index + radius)
        guard lo <= hi else { return [] }
        return Set(lo...hi)
    }

    /// Reconcile the in-memory hydration window to the current index (wave-lazy-render). HYDRATE frames newly
    /// inside `currentIndex ± hydrationWindowRadius` of the NEGATIVES strip (kick off an async render load),
    /// DEHYDRATE frames now outside it (drop their in-memory full render — the disk pocket still holds it, so this
    /// writes nothing). A no-op while the surface is inactive (the burst case): captured frames stay
    /// thumbnail-only and burst memory stays flat. The window indexes the `negativeFrames` strip (the same strip
    /// `currentIndex` pages); kept (drying-line) frames are dehydrated — the take-back snapshot loads their render
    /// on demand. Idempotent: re-running with the same index hydrates/dehydrates nothing new.
    private func reconcileHydrationWindow() {
        guard surfaceActive else { return }
        let negatives = negativeFrames
        let windowPositions = Self.hydrationWindow(count: negatives.count, index: currentIndex,
                                                   radius: Self.hydrationWindowRadius)
        let windowIDs = Set(windowPositions.map { negatives[$0].id })

        // DEHYDRATE: any frame holding a full render that is no longer in the window (negatives outside it, and
        // every kept frame) drops it. The pocket on disk is untouched.
        for i in frames.indices where frames[i].render != nil && !windowIDs.contains(frames[i].id) {
            frames[i].render = nil
        }
        // HYDRATE: in-window negatives that are not yet hydrated (and not already loading) kick off an async load.
        for id in windowIDs {
            guard let i = frames.firstIndex(where: { $0.id == id }),
                  frames[i].render == nil, !hydrating.contains(id) else { continue }
            hydrate(id)
        }
    }

    /// Load one frame's full render from the pocket asynchronously and patch it into the in-memory frame — but
    /// only if the frame is STILL in the window when the load completes (wave-lazy-render). The decrypt runs off
    /// the main actor (it is AES-decrypt + JPEG-decode of a 12-megapixel image); the patch hops back to the main
    /// actor. On a load failure (e.g. the frame raced a shred) the frame simply stays on its thumbnail placeholder
    /// — never the raw original (privacy / fail-closed).
    private func hydrate(_ id: UUID) {
        hydrating.insert(id)
        let store = self.store
        Task.detached(priority: .userInitiated) {
            let render = try? store.decryptRender(id)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.hydrating.remove(id)
                guard let render else { return }   // load failed / shredded — keep the thumbnail placeholder
                // Only adopt the render if the frame is STILL in the window (the index may have moved past it
                // while the load ran). Re-derive the window rather than trusting a stale set.
                guard self.surfaceActive else { return }
                let negatives = self.negativeFrames
                let windowPositions = Self.hydrationWindow(count: negatives.count, index: self.currentIndex,
                                                           radius: Self.hydrationWindowRadius)
                let stillInWindow = windowPositions.contains { negatives[$0].id == id }
                guard stillInWindow, let i = self.frames.firstIndex(where: { $0.id == id }) else { return }
                self.frames[i].render = render
            }
        }
    }

    /// Drop EVERY in-memory full render (wave-lazy-render) — the surface powered down, so the window is empty.
    /// The disk pocket is untouched; reopening re-hydrates the window.
    private func dehydrateAll() {
        for i in frames.indices where frames[i].render != nil { frames[i].render = nil }
    }
}
