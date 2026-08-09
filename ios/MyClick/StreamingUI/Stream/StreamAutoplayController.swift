import SwiftUI
import AVFoundation
import UIKit
import os

// MARK: - StreamAutoplayController — the grid's ≤2 muted-looping players, driven by StreamAutoplayPolicy
//
// The Stream grid autoplays its motion media (Live Photos + videos) muted + looping IN PLACE. This controller
// owns the live `AVPlayer`s — at most `StreamAutoplayPolicy.maxConcurrent` (2) of them — and reconciles them to
// the slot assignment the PURE `StreamAutoplayPolicy` computes from per-cell visibility. It is owned by the grid
// `Coordinator` (which outlives cell reuse), so players never leak on scroll: they live HERE keyed by blob id,
// not in a recycled cell's `@State`.
//
// PLAYBACK IS FRAMEWORK-FIRST: an `AVQueuePlayer` + `AVPlayerLooper` gives seamless, gap-free looping with no
// hand-rolled seek-to-zero (the idiom Apple ships for exactly this). Every grid player is MUTED — audio only ever
// plays on an explicit one-up tap (`StreamProtectedVideoSurface`), never in the grid.
//
// DEVICE LIMITS (the brief's two dials):
//   • DecryptLimiter — we NEVER fetch/decrypt bytes ourselves; a slot that needs a stream calls the model's
//     `ensureDecryptedForDisplay`, which is already bounded by `DecryptLimiter.maxConcurrent`. So the decrypt
//     fan-out stays capped by the SAME gate the scroll/prefetch path uses; we only ever consume the URL it
//     produces. The hard cap of 2 PLAYERS is what bounds the concurrent-DECODER ceiling.
//   • Memory — a fail-closed floor (`os_proc_available_memory()`, the same primitive the DEBUG `MemoryWatchdog`
//     samples) refuses to attach another decoder when allocatable memory is low, and a memory-warning observer
//     tears every player down immediately. A refused/pending slot shows its STATIC thumbnail — never a broken or
//     black video cell.
//
// PRIVACY: a pure on-device playback surface over the model's in-memory decrypt supply. No protocol, no server
// field, no EXIF/XMP — it only presses local `AVPlayer`s over already-obscured, recipient-masked movies.
@MainActor
final class StreamAutoplayController: ObservableObject {

    /// The model that owns the decrypt supply. WEAK — the model (or the grid Coordinator that owns this) owns the
    /// controller's lifetime; the controller never owns the model back.
    weak var model: StreamViewModel?

    /// The ids whose players are ATTACHED and playing right now. `@Published` so the hosted grid cells re-render
    /// and pick up (or drop) their motion layer the instant a slot starts / stops. Fail-closed: an id is only
    /// here when it has a LIVE stream — a targeted-but-still-decrypting slot is NOT "playing" (its cell shows the
    /// static thumbnail), so a broken decode can never surface as a black video cell.
    @Published private(set) var playing: Set<BlobID> = []

    /// The INTENDED slot assignment (≤ maxConcurrent) from the last policy resolve — the source of truth the
    /// reconcile drives toward. Separate from `playing` (which is the ATTACHED subset) so a slot whose URL is
    /// still decrypting stays targeted and attaches the instant its stream lands, without re-running the policy.
    private(set) var currentTarget: Set<BlobID> = []

    /// The live players, keyed by blob id. An entry is either TARGETED (its id is in `currentTarget`) or GRACE-KEPT
    /// (its id just left the target and is being held warm in `pendingTeardown` for the grace window). A reconcile
    /// reuses targeted players, grace-parks de-targeted ones, and evicts a grace player before creating a new one at
    /// the cap — so there are at most `maxConcurrent` entries (targeted + grace-kept combined), preserving the hard
    /// decoder ceiling.
    private var players: [BlobID: LoopingMoviePlayer] = [:]

    /// The last candidate set (on-screen media cells + visibility) the Coordinator published — cached so a
    /// tap-driven `requestPlay` can resolve the eviction against the current visibility without a fresh walk.
    private var lastCandidates: [StreamAutoplayPolicy.Candidate<BlobID>] = []

    /// Whether the grid currently owns playback — false while a 1-up peek / Focus overlay is up (that surface runs its
    /// OWN autoplaying looping player: `StreamProtectedVideoSurface.autoplays`). Set by the Coordinator.
    ///
    /// When false the controller does NOT pause: it schedules a DEBOUNCED TEARDOWN (`scheduleZoneInactiveTeardown` →
    /// `setTarget([])` → per-id grace → `teardown()`), so a zone that stays inactive RELEASES its decoders outright
    /// and a returning zone rebuilds them from scratch. Nothing is ever handed between the two surfaces — they are
    /// independent players, and only one is alive at a time.
    ///
    /// NOT a zoom-rung question: autoplay runs at every grid level, and `StreamAutoplayPolicy.maxConcurrent` bounds
    /// the decoders.
    private var zoneActive = false

    /// R3b — a pending DEBOUNCED teardown, scheduled when the zone reports INACTIVE. A transient inactive must NOT
    /// tear the players down: it schedules this instead, and a zone-active resolve arriving first cancels it. Only
    /// a zone that STAYS inactive past the debounce actually clears the slots.
    /// This covers the zone-went-inactive→EMPTY path; per-id transient target loss (a cols 1↔2 flap or candidate
    /// churn that drops then re-adds one id) is covered by the parallel per-id GRACE map below.
    private var zoneInactiveTeardown: Task<Void, Never>?

    /// R4 — per-id GRACE-PERIOD teardowns. A video needs ~1–2 s to buffer to `.playing`, but the cols count and the
    /// candidate visibility flap sub-second (cols 1↔2 resizes cells → different visibility bands → a different
    /// resolve → the id drops out of `currentTarget` then returns a beat later). Tearing its player down the instant
    /// it leaves the target — then recreating from scratch when it returns — resets the readiness clock every time,
    /// so the player almost never survives long enough to reach `.playing` (the "7 creates for 3 ids, only 2 ever
    /// played" trace). Instead, an id that leaves the target is parked here for a grace window with its LIVE player
    /// (its `isReady` + buffered track) kept warm; a return inside the window CANCELS the task and REUSES the player
    /// (instant reveal), and only a window that elapses with the id still gone actually tears it down + releases it.
    /// A grace-kept player still counts against the `maxConcurrent` decoder cap — `evictGraceIfAtCap()` releases the
    /// oldest warm one before a genuinely-new decoder is created, so the hard ceiling is never exceeded.
    private var pendingTeardown: [BlobID: Task<Void, Never>] = [:]

    /// The per-id grace window: long enough to outlast a sub-second cols/candidate flap AND a ~1–2 s video buffer,
    /// short enough that a genuinely-gone id is released promptly.
    private static let graceTeardownNanos: UInt64 = 1_500_000_000

    /// A cell the user TAPPED to play whose stream is still decrypting — kept pinned across the decrypt latency so
    /// the tap "sticks" and the cell plays the moment its URL lands (cleared once attached or scrolled off).
    private var pendingForced: BlobID?

    /// Allocatable-memory floor (binary MB) below which the controller refuses to attach another decoder. Generous
    /// headroom above the decode working set so autoplay yields the device before it flirts with a jetsam kill.
    private static let memoryFloorMB = 120

    private static let log = Logger(subsystem: "app.myclick", category: "stream.autoplay")
    /// The memory-warning observer token. `nonisolated(unsafe)` because it is ONLY assigned in `init` and read in
    /// `deinit` (never concurrently), so it needs no actor isolation — which lets the `nonisolated init` register
    /// it without a Swift 6 isolation error.
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    /// `nonisolated` so the grid `Coordinator` can hold it as a plain stored property (its init runs in a
    /// non-isolated context). All real work happens on the main actor via the isolated methods below.
    nonisolated init() {
        // Tear every player down on a memory warning — immediate relief; the cells fall back to their static
        // thumbnails and autoplay re-resolves (memory permitting) on the next scroll/zoom settle.
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.teardownForMemoryWarning() }
        }
    }

    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
    }

    // MARK: Reads for the cell

    /// The player for a cell, or nil when the cell is not holding a live slot (its body then shows the static
    /// thumbnail + a tappable play affordance).
    func player(for id: BlobID) -> AVPlayer? {
        let p = players[id]?.player
        #if DEBUG || MYCLICK_DEVELOPER
        // DIAG (reveal+render trace): the movie layer is asking us for a player. `ap_playerfor hasPlayer=false` on
        // a cell the controller believes is a slot is a smoking gun (the VIEW requests, we have nothing). Deduped
        // to a per-id TRANSITION so a per-cell-body re-eval doesn't spam.
        diagNotePlayerFor(id, hasPlayer: p != nil)
        #endif
        return p
    }

    // MARK: Drive from the Coordinator

    /// Publish the current on-screen media candidates (+ whether this zoom rung autoplays). Runs the policy and
    /// reconciles the players. Called on a scroll/zoom SETTLE (not per gesture tick) so the slot set doesn't
    /// thrash mid-scroll.
    func updateCandidates(_ candidates: [StreamAutoplayPolicy.Candidate<BlobID>], zoneActive: Bool) {
        lastCandidates = candidates
        self.zoneActive = zoneActive
        // R3b — DON'T tear the players down the instant the zone reports inactive. An immediate `setTarget([])`
        // here would reconcile → tear down every player, then re-attach a beat later — an autoplay restart stutter
        // on any transient. Debounce it: a zone-active resolve arriving first cancels the pending teardown, so a
        // flap never churns a player; only a zone that stays inactive past the debounce clears the slots.
        guard zoneActive else { scheduleZoneInactiveTeardown(); return }
        // Zone active — cancel any pending zone-inactive teardown; we're keeping (and re-resolving) the players.
        cancelZoneInactiveTeardown()
        // A pinned tap that has scrolled off-screen is no longer forceable — drop it.
        if let f = pendingForced, !candidates.contains(where: { $0.id == f }) { pendingForced = nil }
        // AUTOPLAY GATE — fold BOTH suppression triggers into one flag the PURE policy consumes: the user's Settings
        // preference (AF72, `model.autoplayEnabled`) AND system Reduce Motion (accessibility). Either off ⇒ no
        // visibility-driven autoplay; an explicit tap (`pendingForced`) still forces exactly its cell. This replaces
        // the old Reduce-Motion branch that lived OUTSIDE the policy — the whole gate is now inside the tested type.
        let autoplayEnabled = !UIAccessibility.isReduceMotionEnabled && (model?.autoplayEnabled ?? true)
        let target = StreamAutoplayPolicy.resolve(candidates: candidates,
                                                  currentlyPlaying: currentTarget,
                                                  forced: pendingForced,
                                                  autoplayEnabled: autoplayEnabled)
        setTarget(target)
    }

    /// A tap on a cell's play affordance — play THIS media in place (Carl's tap model). Forces the cell into a
    /// slot, evicting the least-visible current player if the cap is full. Honoured even under Reduce Motion (an
    /// explicit user action). A no-op outside an autoplay zone (the affordance isn't shown there).
    func requestPlay(_ id: BlobID) {
        guard zoneActive else { return }
        // The tap came from an on-screen cell; make sure it's a candidate even if it arrived after the last walk.
        if !lastCandidates.contains(where: { $0.id == id }) {
            // A2 — carry the media kind for the policy's video bias (a tapped id is pinned regardless, but keep the
            // candidate honest for the eviction ranking of the OTHER slot).
            lastCandidates.append(.init(id: id, visibility: 1, isVideo: model?.isLivePhotoBlob(id) == false))
        }
        pendingForced = id
        // Carry the SAME autoplay gate `updateCandidates` computes: with autoplay off, a forced tap must play ONLY
        // the tapped cell — without this the policy defaults `autoplayEnabled: true` and its idle-slot-fill clause
        // adds a neighbour video (S1). The tapped id is honoured regardless of the gate (an explicit user action).
        let autoplayEnabled = !UIAccessibility.isReduceMotionEnabled && (model?.autoplayEnabled ?? true)
        let target = StreamAutoplayPolicy.resolve(candidates: lastCandidates,
                                                  currentlyPlaying: currentTarget,
                                                  forced: id,
                                                  autoplayEnabled: autoplayEnabled)
        setTarget(target)
    }

    /// A cell scrolled off-screen (the collection view stopped displaying it). Drop it from the target — the
    /// reconcile then grace-parks its player ("pause anything scrolled off-screen", now with a short grace window so
    /// a scroll-back-in inside ~1.5 s reuses the warm player instantly; a cell that stays gone is released when the
    /// window elapses, and the decoder cap still evicts it early if a new slot needs the room).
    func cellWentOffScreen(_ id: BlobID) {
        guard currentTarget.contains(id) else { return }
        if pendingForced == id { pendingForced = nil }
        setTarget(currentTarget.subtracting([id]))
    }

    /// Re-attach any targeted-but-pending slot whose decrypted stream just landed — cheap (no candidate walk, no
    /// policy). Driven from the grid's `updateUIView` on the model's `@Published` decrypt churn so a tapped /
    /// autoplaying cell starts the instant its URL is ready.
    func reconcileAttachments() { reconcile() }

    /// Tear everything down (grid dismantled / surface left). Idempotent.
    func teardown() {
        cancelZoneInactiveTeardown()
        cancelAllGraceTeardowns()
        pendingForced = nil
        currentTarget = []
        for (_, lp) in players { lp.teardown() }
        players.removeAll()
        if !playing.isEmpty { playing = [] }
    }

    // MARK: Internals

    /// Schedule the debounced zone-inactive teardown (R3b): ~0.6 s out, then `setTarget([])` if still inactive.
    /// Idempotent — an already-counting-down teardown is left to run; a no-op when nothing is attached. A
    /// `cancelZoneInactiveTeardown()` (zone active again) before it fires stops the players ever being torn down.
    private func scheduleZoneInactiveTeardown() {
        guard zoneInactiveTeardown == nil else { return }                  // already counting down
        guard !currentTarget.isEmpty || !players.isEmpty else { return }   // nothing playing → nothing to tear down
        zoneInactiveTeardown = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            self.zoneInactiveTeardown = nil
            // Still inactive at fire time (a zone-active resolve would have cancelled us) — clear the slots now.
            self.setTarget([])
        }
    }

    /// Cancel any pending zone-inactive teardown — the zone became active again before the debounce fired, so the
    /// live players are kept (and re-resolved by the caller) with no churn.
    private func cancelZoneInactiveTeardown() {
        zoneInactiveTeardown?.cancel()
        zoneInactiveTeardown = nil
    }

    /// R4 — park `id`'s live player for the grace window instead of tearing it down the instant it left the target.
    /// Idempotent: an id already counting down keeps its ORIGINAL deadline (a busy reconcile loop must not extend a
    /// warm player's life indefinitely). When the window elapses with the id STILL gone the warm player is released;
    /// a `cancelGraceTeardown` (the id returned, or an evict/full teardown) stops it first.
    private func scheduleGraceTeardown(_ id: BlobID) {
        guard pendingTeardown[id] == nil else { return }   // already counting down — keep its original deadline
        guard players[id] != nil else { return }           // no warm player to keep → nothing to grace
        #if DEBUG || MYCLICK_DEVELOPER
        StreamAutoplayDiagnostic.event("ap_grace",
                                       ["id=\(Self.diagPfx(id))", "kind=\(diagKind(id))", "action=park"])
        #endif
        pendingTeardown[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.graceTeardownNanos)
            guard let self, !Task.isCancelled else { return }
            self.pendingTeardown[id] = nil
            // Defensive: never release a player that got re-targeted without going through cancel (should not
            // happen — a re-target always cancels us first — but the cap invariant must not tear a live target down).
            guard !self.currentTarget.contains(id) else { return }
            if let lp = self.players[id] {
                lp.teardown()
                self.players[id] = nil
                #if DEBUG || MYCLICK_DEVELOPER
                StreamAutoplayDiagnostic.event("ap_gracefire",
                                               ["id=\(Self.diagPfx(id))", "kind=\(self.diagKind(id))", "action=release"])
                #endif
                self.publishPlaying()
            }
        }
    }

    /// R4 — cancel `id`'s pending grace teardown. `reused: true` means the id came BACK into the target and its warm
    /// player is being kept (the reveal-instantly path — logged as such); `false` means the player is being released
    /// by another path (evict-at-cap / full teardown) so no reuse event is emitted.
    private func cancelGraceTeardown(_ id: BlobID, reused: Bool) {
        guard let task = pendingTeardown[id] else { return }
        task.cancel()
        pendingTeardown[id] = nil
        #if DEBUG || MYCLICK_DEVELOPER
        if reused {
            StreamAutoplayDiagnostic.event("ap_reuse",
                                           ["id=\(Self.diagPfx(id))", "kind=\(diagKind(id))", "action=cancel-grace"])
        }
        #endif
    }

    /// R4 — cancel every pending grace teardown (a full teardown / memory-warning purge is releasing all players, so
    /// the grace tasks must not fire against a now-empty `players`).
    private func cancelAllGraceTeardowns() {
        for (_, task) in pendingTeardown { task.cancel() }
        pendingTeardown.removeAll()
    }

    /// R4 — preserve the hard `maxConcurrent` decoder cap when a genuinely-new player must be created while the
    /// controller is at the ceiling: release a warm grace player first (it is by definition non-targeted, so tearing
    /// it down can never drop a live target). Loops defensively but in practice evicts exactly one.
    private func evictGraceIfAtCap() {
        while players.count >= StreamAutoplayPolicy.maxConcurrent, let victim = pendingTeardown.keys.first {
            cancelGraceTeardown(victim, reused: false)
            players[victim]?.teardown()
            players[victim] = nil
            #if DEBUG || MYCLICK_DEVELOPER
            StreamAutoplayDiagnostic.event("ap_evict",
                                           ["id=\(Self.diagPfx(victim))", "kind=\(diagKind(victim))", "action=cap"])
            #endif
        }
    }

    private func setTarget(_ target: Set<BlobID>) {
        // Cap defensively — the policy already bounds it, but the reconcile must never exceed the decoder cap.
        currentTarget = target.count > StreamAutoplayPolicy.maxConcurrent
            ? Set(target.prefix(StreamAutoplayPolicy.maxConcurrent))
            : target
        reconcile()
    }

    /// Drive the live players toward `currentTarget`: REUSE what stays, GRACE-PARK what left (keep it warm for the
    /// window so a flap re-adds it instantly), attach what genuinely joined (when it has a stream + memory allows),
    /// and republish `playing` = the READY subset.
    private func reconcile() {
        guard let model else { teardown(); return }
        // R4 REUSE — an id that is (back) in the target cancels any pending grace teardown and KEEPS its live
        // player as-is (no teardown, no recreate). This is what stops the "7 creates for 3 ids" thrash: a cols /
        // candidate flap that dropped then re-added the id here just cancels its in-flight grace and reveals it
        // instantly, instead of resetting its readiness clock with a fresh player.
        for id in currentTarget where pendingTeardown[id] != nil {
            cancelGraceTeardown(id, reused: true)
        }
        // R4 GRACE — an id that LEFT the target is NOT torn down now. It enters a grace window with its player kept
        // warm (its `isReady` + buffered track intact). Snapshot the keys first — never mutate `players` while
        // iterating it. `scheduleGraceTeardown` is idempotent (an already-counting-down id is left on its original
        // deadline, so a busy reconcile loop can't extend a warm player's life forever).
        for id in Array(players.keys) where !currentTarget.contains(id) {
            scheduleGraceTeardown(id)
        }
        // Attach targeted ids that don't yet have a player. (A still-targeted id that already has one is REUSED —
        // this loop only fires for genuinely-new targets.)
        for id in currentTarget where players[id] == nil {
            // Fail-closed memory guard — refuse another decoder when allocatable memory is low; the cell keeps
            // its static thumbnail.
            guard !Self.memoryTooLowForAnotherPlayer() else { continue }
            guard let url = model.decryptedVideoURL(id) else {
                // Not decrypted yet — kick the DecryptLimiter-bounded display decrypt; the slot stays a poster
                // until the URL lands, then a later reconcile attaches it. No bytes are fetched here.
                model.ensureDecryptedForDisplay(id)
                continue
            }
            // A grace-kept warm player still occupies a decoder slot, so preserve the hard `maxConcurrent` ceiling:
            // release the oldest warm grace player BEFORE creating this genuinely-new decoder. There is always one
            // to evict here when at the cap (currentTarget ≤ maxConcurrent, so if `players` is full and this
            // targeted id has no player yet, a NON-targeted grace player must be present).
            evictGraceIfAtCap()
            // A2 — kick a real POSTER FRAME the moment a video is TARGETED (not only via the non-playing poster's
            // `.onAppear`), so a real frame sits beneath the movie layer instead of `Color.black` while the player
            // prepares. Idempotent + de-duped in the model; a no-op for a Live (its still already IS its poster).
            model.ensureVideoPosterFrame(id)
            let lp = LoopingMoviePlayer(url: url)
            #if DEBUG || MYCLICK_DEVELOPER
            // DIAG: a player was just created for this slot (creation is gated on a decrypted URL above, so hasURL
            // is true by construction). Push the id + kind onto the player so its own item.status / timeControlStatus
            // logs correlate to this photo.
            lp.diagIDPrefix = Self.diagPfx(id)
            lp.diagKind = diagKind(id)
            StreamAutoplayDiagnostic.event("ap_create",
                                           ["id=\(Self.diagPfx(id))", "kind=\(diagKind(id))", "hasURL=true"])
            #endif
            // A2 READINESS GATE — reveal this slot (admit it into `playing`) only ONCE its looping item is ready, so
            // a plain video behaves like a Live (poster → seamless loop) instead of flashing black while preparing.
            lp.onReady = { [weak self] in self?.publishPlaying() }
            players[id] = lp
            lp.play()
        }
        // A pinned tap that actually attached (or left the target) is no longer pending.
        if let f = pendingForced, players[f] != nil || !currentTarget.contains(f) { pendingForced = nil }
        publishPlaying()
    }

    /// Republish `playing` = the READY attached subset (A2 readiness gate). A player attaches immediately but only
    /// enters `playing` — where the cell reveals its motion layer at opacity 1 — once its playback actually advances
    /// (`timeControlStatus == .playing`, fired via `LoopingMoviePlayer.onReady`); until then the cell shows its
    /// poster. This is what makes a plain video behave like a Live (never a black reveal): a targeted-but-still-
    /// preparing player is deliberately absent from `playing`. Fail-closed by construction.
    ///
    /// R4 — this reads ALL `players`, which during a grace window includes an id that just left `currentTarget` but
    /// is being kept warm. That is DELIBERATE: a flapped-out cell that is still on screen stays revealed (no blink),
    /// and if the id returns inside the window it was never dropped from `playing` at all. A grace player that is NOT
    /// re-targeted is released when its window elapses, and drops out of `playing` then.
    private func publishPlaying() {
        var ready: Set<BlobID> = []
        for (id, lp) in players where lp.isReady { ready.insert(id) }
        if ready != playing { playing = ready }
        #if DEBUG || MYCLICK_DEVELOPER
        // DIAG: the controller's SIDE of the reveal — what it just published as `playing` (the set the grid cells
        // read via `playing.contains(id)`). Pair against `ap_cell` (the view actually receiving it) and `ap_layer`
        // (a frame actually on screen). `attached` is the raw player count; `ready` the readiness-gated subset.
        let readyList = ready.map { Self.diagPfx($0) }.sorted().joined(separator: ",")
        StreamAutoplayDiagnostic.event("ap_publish",
                                       ["playing=[\(readyList)]", "ready=\(ready.count)", "attached=\(players.count)"])
        #endif
    }

    private func teardownForMemoryWarning() {
        guard !players.isEmpty else { return }
        Self.log.notice("stream autoplay: memory warning — tearing down \(self.players.count, privacy: .public) player(s)")
        // Cancel every pending grace teardown too — its warm player is being purged now, so the task must not fire
        // later against an already-empty `players` (and its deadline is moot once memory forced the teardown).
        cancelAllGraceTeardowns()
        for (_, lp) in players { lp.teardown() }
        players.removeAll()
        // Keep `currentTarget` (the intent) so autoplay resumes on the next settle if memory recovers, but drop
        // the published attached set now so the cells fall back to their static thumbnails immediately.
        if !playing.isEmpty { playing = [] }
    }

    /// Whether allocatable memory is below the autoplay floor. Uses `os_proc_available_memory()` — the OS's own
    /// pre-jetsam headroom estimate, the same primitive the DEBUG `MemoryWatchdog` samples — so the runtime gate
    /// tracks the metric that actually gets the app killed. 0 (unavailable) is treated as "fine" (never block on
    /// a bad reading).
    private static func memoryTooLowForAnotherPlayer() -> Bool {
        let bytes = os_proc_available_memory()
        guard bytes > 0 else { return false }
        return Int(bytes / (1024 * 1024)) < memoryFloorMB
    }

    // MARK: Diagnostics (reveal+render chain — pure logging, no behavior change)

    #if DEBUG || MYCLICK_DEVELOPER
    /// First-8 of a blob id — the SAME correlation key the resolve log's `cand=[prefix:mode:…]` field uses.
    static func diagPfx(_ id: BlobID) -> String { String(id.uuidString.prefix(8)) }

    /// Media kind for the trace, from the SAME `isLivePhotoBlob` signal the candidate walk's `isVideo` bias and the
    /// resolve log read. "?" only if the model was released.
    func diagKind(_ id: BlobID) -> String {
        guard let model else { return "?" }
        return model.isLivePhotoBlob(id) ? "live" : "video"
    }

    /// Last `hasPlayer` logged per id, so `player(for:)` (called on every motion-cell body eval) emits only on a
    /// TRANSITION (first attach / detach), never per re-render. Non-`@Published` — mutating it drives no SwiftUI churn.
    private var diagPlayerForState: [BlobID: Bool] = [:]
    func diagNotePlayerFor(_ id: BlobID, hasPlayer: Bool) {
        if diagPlayerForState[id] == hasPlayer { return }
        diagPlayerForState[id] = hasPlayer
        StreamAutoplayDiagnostic.event("ap_playerfor",
                                       ["id=\(Self.diagPfx(id))", "kind=\(diagKind(id))", "hasPlayer=\(hasPlayer)"])
    }

    /// Last `isPlaying` logged per id for the grid cell reveal, so `StreamGridAutoplayMedia`'s body emits only on a
    /// TRANSITION (or the first true), never per re-render. This is the VIEW's side of the reveal (does the cell
    /// actually receive `playing.contains(id)`), paired against `ap_publish` (the controller's side).
    private var diagCellRevealState: [BlobID: Bool] = [:]
    func diagNoteCellReveal(_ id: BlobID, isPlaying: Bool) {
        if diagCellRevealState[id] == isPlaying { return }
        diagCellRevealState[id] = isPlaying
        StreamAutoplayDiagnostic.event("ap_cell",
                                       ["id=\(Self.diagPfx(id))", "kind=\(diagKind(id))", "isPlaying=\(isPlaying)"])
    }
    #endif
}

// MARK: - LoopingMoviePlayer — one muted, gap-free looping AVPlayer (framework-first)

/// A single seamless-looping movie player, muted at init. `AVQueuePlayer` + `AVPlayerLooper` is Apple's own gap-free
/// loop primitive (no hand-rolled `AVPlayerItemDidPlayToEndTime` seek). The looper MUST be retained or looping stops,
/// so it is held here alongside the queue player.
///
/// Shared by BOTH playback surfaces — the grid's autoplay slots (via `StreamAutoplayController`) and the one-up
/// (`StreamProtectedVideoSurface`). The one-up adopted it for the loop AND for what a looper rules out: a plain
/// `AVPlayer` sitting at its item end swallows the next `play()`, which is how the one-up's transport control used to
/// go dead. Reach for this before hand-rolling a second end-observer.
///
/// A2 READINESS GATE — the controller must NOT reveal this player's layer (flip the cell to opacity 1) until the
/// looping item can actually render a frame. A Live Photo's tiny paired movie is ready almost instantly, but a
/// plain video is still preparing for a beat after `play()`; revealing it transparent for that beat — over a cell
/// with NO still poster (`.video` stores no `decryptedImages` entry) — is what flashed BLACK. `isReady` flips the
/// first time playback actually ADVANCES (`timeControlStatus == .playing`, so a real frame is on screen) and fires
/// `onReady`, so the controller reveals the layer exactly like a Live: poster → seamless loop, never a black frame.
@MainActor
final class LoopingMoviePlayer {
    let player: AVQueuePlayer
    private let looper: AVPlayerLooper
    private var statusObservation: NSKeyValueObservation?

    /// Whether playback has actually ADVANCED at least once (`timeControlStatus == .playing`) — the gate the
    /// controller reads to admit this slot into `playing` (→ reveal the layer). False until the first frame plays.
    private(set) var isReady = false
    /// Fired ONCE on the main actor the first time playback actually advances. The controller sets it to republish
    /// its `playing` set (revealing this cell's motion layer). `nil` before the controller wires it.
    var onReady: (() -> Void)?

    #if DEBUG || MYCLICK_DEVELOPER
    /// DIAG-ONLY correlation fields, set by the controller right after creation. The KVO closures read them at FIRE
    /// time (not init time), so post-init assignment is fine. Absent from a release build.
    var diagIDPrefix = "-"
    var diagKind = "?"
    /// DIAG-ONLY observation of the concrete TEMPLATE item's `status` (added in `init` purely to log readiness —
    /// it does not feed the reveal gate). Retained so it delivers; invalidated in `teardown`.
    private var diagItemStatusObservation: NSKeyValueObservation?
    #endif

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer()
        queue.isMuted = true                 // ALWAYS muted in the grid — audio only on an explicit one-up play
        queue.allowsExternalPlayback = false
        queue.actionAtItemEnd = .advance
        looper = AVPlayerLooper(player: queue, templateItem: item)
        player = queue
        // Reveal the slot the moment playback actually ADVANCES (timeControlStatus == .playing): a real frame is on
        // screen, so revealing here can never flash black. Observed on the QUEUE PLAYER itself — NOT the looper-swapped
        // `currentItem` — so AVPlayerLooper's item churn can't swallow the notification (the old `\.currentItem?.status`
        // KVO never fired, so autoplay never revealed — build 1817 bug).
        statusObservation = queue.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            #if DEBUG || MYCLICK_DEVELOPER
            // DIAG: log EVERY timeControlStatus change (paused / waiting / playing) + the wait reason — the round-3
            // signal. A slot the controller "revealed" that never reaches `.playing` (stuck `waiting`, or `paused`
            // with a stall reason) is exactly the no-frame-on-screen case. Values are captured here (off the KVO
            // thread) and logged on the main actor so the id/kind reads are actor-safe. This block does NOT change
            // the reveal gate below (which is byte-identical to the pre-diag code once the `#if`s are stripped).
            let tcsForLog = p.timeControlStatus
            let reasonForLog = p.reasonForWaitingToPlay?.rawValue
            Task { @MainActor [weak self] in
                guard let self else { return }
                let s: String
                switch tcsForLog {
                case .paused: s = "paused"
                case .waitingToPlayAtSpecifiedRate: s = "waiting"
                case .playing: s = "playing"
                @unknown default: s = "unknown"
                }
                StreamAutoplayDiagnostic.event("ap_timecontrol",
                    ["id=\(self.diagIDPrefix)", "kind=\(self.diagKind)", "status=\(s)",
                     "reason=\(reasonForLog ?? "-")"])
            }
            #endif
            guard p.timeControlStatus == .playing else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.isReady else { return }
                self.isReady = true
                #if DEBUG || MYCLICK_DEVELOPER
                StreamAutoplayDiagnostic.event("ap_ready", ["id=\(self.diagIDPrefix)", "kind=\(self.diagKind)"])
                #endif
                self.onReady?()
            }
        }
        #if DEBUG || MYCLICK_DEVELOPER
        // DIAG: the concrete TEMPLATE item's readiness. AVPlayerLooper loads this template to seed its looping
        // replicas, so its status transition (unknown → readyToPlay / failed, with the error on failure) tells us
        // whether the decrypted asset is even openable — a level the reveal gate above (which watches only the
        // queue player's timeControlStatus) cannot see. `.new` only; read off-thread, logged on the main actor.
        diagItemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            let st = it.status
            let errText = it.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                let s: String
                switch st {
                case .unknown: s = "unknown"
                case .readyToPlay: s = "readyToPlay"
                case .failed: s = "failed"
                @unknown default: s = "unknown"
                }
                let err = (errText ?? "-")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                StreamAutoplayDiagnostic.event("ap_itemstatus",
                    ["id=\(self.diagIDPrefix)", "kind=\(self.diagKind)", "status=\(s)", "err=\(err)"])
            }
        }
        #endif
    }

    /// Whether this player is SILENT. Muted at init, and THE GRID NEVER UNMUTES — a feed that scrolls stays
    /// silent whatever the viewer last chose, which is what keeps the app-wide sound preference (A79) off the
    /// surface where other people's photos arrive unbidden.
    ///
    /// The one-up is where that preference lands instead. Its player is built muted here too, and
    /// `StreamProtectedVideoSurface.applyRememberedSound` then flips this if the viewer has sound on and the
    /// clip carries audio. So a clip you deliberately open full-screen honours the last answer you gave the
    /// sound control on EITHER surface (this is the AN4 decision 5 reversal); a clip merely scrolling past you
    /// never does.
    var isMuted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }

    func play() { player.play() }
    func pause() { player.pause() }

    func teardown() {
        statusObservation?.invalidate()
        statusObservation = nil
        #if DEBUG || MYCLICK_DEVELOPER
        diagItemStatusObservation?.invalidate()
        diagItemStatusObservation = nil
        #endif
        onReady = nil
        player.pause()
        looper.disableLooping()
        player.removeAllItems()
    }
}

// MARK: - StreamGridAutoplayMedia — a grid cell's motion-media surface (poster + slot player + tap-to-play)

/// The grid cell body for a VIDEO or LIVE blob. Renders the static thumbnail (fail-closed) with the muted looping
/// player layered over it WHEN this cell holds an autoplay slot; otherwise a tappable play affordance that plays
/// the media IN PLACE (Carl's tap model). Photos never route here — they keep `StreamProtectedMediaContent`.
struct StreamGridAutoplayMedia: View {
    @ObservedObject var model: StreamViewModel
    @ObservedObject var autoplay: StreamAutoplayController
    let id: BlobID
    let isFeed: Bool

    var body: some View {
        // FIX 2 — `playing` gates VISIBILITY, never MOUNTING. The motion layer stays PERMANENTLY mounted with an
        // OPTIONAL player, and the play glyph stays mounted too; both toggle by OPACITY. So no UIViewRepresentable
        // ever appears via a late `if` branch on device (the #591/#592 non-realizing-representable class that left
        // the video blank even though the controller had ALREADY attached a player — the on-device diagnostic
        // showed players=1/2 attached, yet nothing rendered). Nothing re-runs the grid representable on player
        // attach (`StreamGridView` observes only `model`), so a late-appearing layer was never rescued; keeping it
        // mounted from cell config and only opacity-swapping it is the fix.
        let isPlaying = autoplay.playing.contains(id)
        #if DEBUG || MYCLICK_DEVELOPER
        // DIAG: the VIEW's side of the reveal — did this motion cell actually receive `playing.contains(id)` true.
        // `StreamGridAutoplayMedia` is only ever mounted for motion (video / Live) cells, so this is inherently
        // scoped to them. Deduped to a per-id transition in the controller (never spams, never misses a true).
        autoplay.diagNoteCellReveal(id, isPlaying: isPlaying)
        #endif
        return ZStack {
            posterLayer
            // The slot's muted loop, over the poster — PERMANENTLY MOUNTED with an OPTIONAL player: nil when this
            // cell holds no slot (a nil-player `AVPlayerLayer` draws nothing, so the poster shows through), the live
            // player once the slot attaches (`updateUIView` swaps it in and the opacity reveals it). Covers BOTH
            // videos and Live Photos (the same slot path). Non-interactive so it never eats the cell tap (FIX 1's
            // tap-consume path is undisturbed). Kept muted by the controller's `LoopingMoviePlayer`.
            EmbeddedRenderMovieLayer(player: autoplay.player(for: id), videoGravity: .resizeAspectFill,
                                     diagBlobID: id,
                                     diagKind: model.isLivePhotoBlob(id) ? "live" : "video")
                .allowsHitTesting(false)
                .opacity(isPlaying ? 1 : 0)
            if !model.selectMode {
                // A UIControl-backed play affordance, shown only while this cell is IDLE. The grid's single-tap
                // recognizer YIELDS to any `UIControl` under the touch (the same arbitration the heart / eye use),
                // so tapping this plays in place and CONSUMES the tap; a tap OUTSIDE it opens one-up. Hidden in
                // select mode (a tap there selects). Driven by OPACITY + hit-testing (not an `if`) so the
                // playing⇄idle flip never leaves / re-mounts a stale hosted control.
                StreamAutoplayPlayGlyph(isLive: model.isLivePhotoBlob(id), isFeed: isFeed) {
                    autoplay.requestPlay(id)
                }
                .opacity(isPlaying ? 0 : 1)
                .allowsHitTesting(!isPlaying)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isPlaying)
    }

    @ViewBuilder private var posterLayer: some View {
        if let still = model.decryptedImage(id) {
            // A Live Photo's still is its poster; any decrypted still shows through under the motion layer.
            Image(uiImage: still).resizable().scaledToFill()
        } else if let poster = model.videoPosterFrame(id) {
            // FIX 5 — a plain video has no stored still, so show a real early FRAME extracted from the decrypted
            // movie (`AVAssetImageGenerator`, cached per id) instead of a black plate.
            Image(uiImage: poster).resizable().scaledToFill()
        } else if model.decryptedVideoURL(id) != nil {
            // Movie decrypted but its poster frame is still being extracted (or extraction failed) — the neutral
            // plate is the fail-closed static thumbnail (never a broken video surface). Kick the one-shot,
            // de-duped extraction; the cell swaps to the frame reactively when it lands.
            Color.black.onAppear { model.ensureVideoPosterFrame(id) }
        } else if model.bytesEncrypted {
            EncryptedScenePlaceholder(big: isFeed,
                                      loading: model.displayDecrypting.contains(id),
                                      failed: model.displayDecryptDidFail(id),
                                      retiredWorld: model.displayIsRetiredWorld(id),
                                      onRetry: { model.retryDisplayDecrypt(id) })
        }
    }
}

// MARK: - StreamAutoplayPlayGlyph — the cell's tap-to-play affordance (a UIControl)

/// The centre play affordance for a non-playing motion cell. A SwiftUI `Button` (so it surfaces as a `UIControl`
/// the grid's tap arbitration yields to). Live shows the concentric Live rings (`ShutterModeIcon(mode:.live)`);
/// video shows a play triangle. Monochrome, house style.
struct StreamAutoplayPlayGlyph: View {
    let isLive: Bool
    let isFeed: Bool
    let onPlay: () -> Void

    private var diameter: CGFloat { isFeed ? 60 : 38 }

    var body: some View {
        // FIX 1: the tap is owned by a real `UIControl` (`streamTapZone`) rather than a SwiftUI `Button`, so the
        // grid's single-tap arbitration YIELDS to it (a SwiftUI Button never surfaces as a `UIControl`, so the
        // grid used to steal the play tap into 1-up). A tap plays THIS media in place; a tap OUTSIDE the glyph
        // still opens 1-up.
        ZStack {
            Circle().fill(.black.opacity(0.45))
            if isLive {
                ShutterModeIcon(mode: .live, size: diameter * 0.58)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: diameter * 0.40, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: diameter * 0.03)   // optically centre the triangle in the circle
            }
        }
        .frame(width: diameter, height: diameter)
        // FIX 3 — tap zone never below 44pt (the win on a zoomed-out thumb, where the play circle is only ~38pt),
        // kept at the circle size otherwise so a central ring around it still opens 1-up rather than playing.
        .streamTapZone(diameter: max(44, diameter),
                       accessibilityLabel: isLive ? "Play Live Photo" : "Play video",
                       onTap: onPlay)
        .accessibilityIdentifier("stream-autoplay-play")
    }
}
